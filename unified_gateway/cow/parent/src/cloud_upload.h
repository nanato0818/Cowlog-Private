#pragma once
#include <ArduinoJson.h>
#include <HTTPClient.h>
#include <WiFiClientSecure.h>
#include <esp_timer.h>
#include "aws_ca.h"
#include "cloud_local.h"

#include "../../flash_fifo.h"
#include "reading_limits.h"
#include "../../telemetry_link.h"

struct GatewayRecord {
  CowlogLink::OtaReport frame;
  uint32_t receivedUtc, arrivalTick, gatewayBoot, ageSeconds;
  float rssi,snr;
};
static FlashFifo<GatewayRecord,128,0x4701> uploads;
static SemaphoreHandle_t uploadLock;
static std::atomic<bool> storageReady{false};
static uint32_t gatewayBoot;
static std::atomic<unsigned> pendingUploads{0};

static LatestFirst<100> priority;

// UTC from the collar wins. Otherwise only reconstruct timestamps when
// both clocks are traceable. A reboot without either clock is not "now".
static void indexUpload(const GatewayRecord &r, DeliveryId id) {
  auto &p=r.frame.report.sample;
  uint64_t mac=0;
  memcpy(&mac,p.mac,6);
  int64_t stamp=0;
  if (p.utc>=1704067200 && (!r.receivedUtc || p.utc<=r.receivedUtc+300ULL))
    stamp=p.utc;
  else if (r.ageSeconds!=UINT32_MAX) {
    if (r.receivedUtc) stamp=int64_t(r.receivedUtc)-r.ageSeconds;
    else if (r.gatewayBoot==gatewayBoot)
      stamp=int64_t(r.arrivalTick)-r.ageSeconds-10000000000LL;
  }
  priority.observe(mac,stamp,id);
}

static bool enqueueUpload(const GatewayRecord &sample) {
  if(!storageReady || xSemaphoreTake(uploadLock,pdMS_TO_TICKS(200))!=pdTRUE) return false;
  DeliveryId id;
  bool ok=uploads.push(sample,&id);
  if (ok) indexUpload(sample,id);
  pendingUploads=uploads.count();
  xSemaphoreGive(uploadLock);
  return ok;
}

static String utcStamp(time_t epoch) {
  struct tm utc;
  gmtime_r(&epoch,&utc);
  char stamp[24];
  strftime(stamp,sizeof(stamp),"%Y-%m-%dT%H:%M:%SZ",&utc);
  return stamp;
}

static void uploadLoop(void*) {
  unsigned backoff=2;
  while (true) {
    vTaskDelay(pdMS_TO_TICKS(100));
    if (!pendingUploads || WiFi.status()!=WL_CONNECTED || time(nullptr)<1704067200) {
      vTaskDelay(pdMS_TO_TICKS(500)); continue;
    }
    GatewayRecord sample;
    if(xSemaphoreTake(uploadLock,pdMS_TO_TICKS(200))!=pdTRUE) continue;
    DeliveryId id;
    bool available=false;
    if (priority.select(id)) {
      available=uploads.lookup(id,sample);
      if (!available) priority.complete(id);
    }
    if (!available) available=uploads.peek(sample,&id);
    pendingUploads=uploads.count();
    xSemaphoreGive(uploadLock);
    if(!available) continue;
    auto &packet=sample.frame.report.sample;
    uint64_t mac=0;
    memcpy(&mac,packet.mac,6);
    char device[24];
    snprintf(device,sizeof(device),"collar-%012llX",(unsigned long long)mac);
    time_t received=sample.receivedUtc;
    if (!received) {
      received=time(nullptr);
      if(sample.gatewayBoot==gatewayBoot) received-=uint32_t(uint32_t(esp_timer_get_time()/1000000)-sample.arrivalTick);
    }
    time_t measured=ReadingLimits::measured(packet.utc,received,sample.ageSeconds);
    JsonDocument body;
    JsonObject row=body["records"].to<JsonArray>().add<JsonObject>();
    row["received_at"]=utcStamp(received);
    row["measured_at"]=utcStamp(measured);
    if (packet.utc<1704067200 || packet.utc>received+300) {
      bool known=(sample.receivedUtc || sample.gatewayBoot==gatewayBoot)
        && sample.ageSeconds!=UINT32_MAX && received-int64_t(sample.ageSeconds)>=1704067200;
      row["time_source"]=known ? "elapsed" : "unknown";
    }
    row["device_id"]=device;
    row["stream_id"]=uint32_t(packet.boot);
    row["seq"]=uint32_t(packet.sequence);
    row["interval_seconds"]=uint16_t(packet.intervalSeconds);
    if(packet.kind!=CowlogLink::TELEMETRY) row["interval_revision"]=uint32_t(sample.frame.report.revision);
    const uint32_t build=CowlogLink::buildOf(sample.frame);
    if(build && build<=INT32_MAX) row["firmware_build"]=build;
    row["activity_seconds"]=0;
    row["coverage_seconds"]=0;
    if(ReadingLimits::satellites(packet.satellites)) row["satellites"]=packet.satellites;
    if(ReadingLimits::position(packet.lat,packet.lon)){
      if (auto h=CowlogLink::hdopOf(sample.frame)) row["hdop"]=h/100.0;
      row["latitude"]=packet.lat/1e6;row["longitude"]=packet.lon/1e6;
    }
    if(ReadingLimits::voltage(packet.batteryMv)) row["battery_voltage_v"]=packet.batteryMv/1000.;
    if(ReadingLimits::rssi(sample.rssi)) row["lora_rssi_dbm"]=sample.rssi;
    if(ReadingLimits::snr(sample.snr)) row["lora_snr_db"]=sample.snr;
    String payload;serializeJson(body,payload);
    if(body.overflowed() || payload.length()!=measureJson(body)) continue;
    int code=-1;bool saved=false,rejected=false;
    {
      Unified::Network guard;
      WiFiClientSecure client;client.setCACert(CLOUD_CA);client.setHandshakeTimeout(8);
      HTTPClient http;http.setTimeout(6000);http.setConnectTimeout(6000);
      
      if(http.begin(client,CLOUD_URL)){
        http.addHeader("Authorization",CLOUD_AUTH);
        http.addHeader("Content-Type","application/json");
        code=http.POST(payload);
        if(code==200){
          JsonDocument reply;
          saved=!deserializeJson(reply,http.getString()) &&
            ((reply["accepted"]==1)||(reply["duplicates"]==1));
        }
        if (code==400 || code==404 || code==409) {
          JsonDocument reply;
          if (!deserializeJson(reply,http.getString())) {
            String why=reply["error"] | "";
            rejected=(code==400 && (why.startsWith("invalid ") || why=="measurement is in the future")) ||
              (code==404 && why=="register collar before ingesting") ||
              (code==409 && why=="measurement identity reused with different content");
          }
        }
        http.end();
      }
    }
    Serial.printf("AWS seq=%lu http=%d stored=%d\n",(unsigned long)packet.sequence,code,saved);
    if(saved || rejected) {
      // Permanently invalid input cannot be retried into validity.
      if (!saved) Serial.printf("SPOOL rejected boot=%lu seq=%lu http=%d\n",
        (unsigned long)packet.boot,(unsigned long)packet.sequence,code);
      if(xSemaphoreTake(uploadLock,pdMS_TO_TICKS(200))==pdTRUE) {
        if (uploads.retire(id)) priority.complete(id);
        pendingUploads=uploads.count();
        xSemaphoreGive(uploadLock);
      }
      backoff=2;
    } else {
      vTaskDelay(pdMS_TO_TICKS(backoff*1000));
      backoff=min(60u,backoff*2);
    }
  }
}
static void startUploads(){
  if(!uploadLock) uploadLock=xSemaphoreCreateMutex();
  storageReady=uploadLock && uploads.begin(indexUpload);
  pendingUploads=uploads.count();
  if(storageReady) storageReady=xTaskCreate(uploadLoop,"cowlog_https",12288,nullptr,1,nullptr)==pdPASS;
}
