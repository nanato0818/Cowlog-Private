#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include "wifi_local.h"
#include <time.h>
#include <atomic>
#define OTA_ROLE "gateway"
#ifndef COWLOG_BUILD
#define COWLOG_BUILD 10
#endif
#include "../../ota_update.h"
#include "cloud_upload.h"
static std::atomic<bool> otaReady{false};
static void otaWorker(void*) {
  while(true) {
    if (!otaReady && WiFi.status()==WL_CONNECTED && time(nullptr)>=1704067200 && CowlogOta::stage()) otaReady=true;
    vTaskDelay(pdMS_TO_TICKS(60000));
  }
}
#include "interval_cache.h"
#include "../../boot_guard.h"
#include <ArduinoJson.h>
#include "lora_config.h"
#include "../../bounded_radio.h"
#include "../../telemetry_link.h"

CowlogRadio radio = new Module(CowlogLoRa::CS_PIN, CowlogLoRa::DIO1_PIN,
                          CowlogLoRa::RESET_PIN, CowlogLoRa::BUSY_PIN);
volatile bool rxFlag = false;

bool ready = false;
uint32_t rxCount = 0, crcCount = 0, ackCount = 0, ackErrors = 0;
uint32_t lastRx = 0, lastInit = 0, lastStatus = 0;
String command;

void IRAM_ATTR onReceive() { rxFlag = true; }

void listen() {
  rxFlag = false;
  int rc = radio.startReceive();
  ready = rc == RADIOLIB_ERR_NONE;
  if (!ready) { lastInit = millis(); Serial.printf("RX_START_ERROR=%d\n", rc); }
}

void initialize() {
  lastInit = millis();
  int rc = CowlogLoRa::begin(radio);
  if (rc == RADIOLIB_ERR_NONE) rc = radio.setRxBoostedGainMode(true, true);
  ready = rc == RADIOLIB_ERR_NONE;
  Serial.printf("RADIO_INIT=%d\n", rc);
  if (ready) { radio.setPacketReceivedAction(onReceive); CowlogLoRa::printSettings(); listen(); }
}

void status() {
  Serial.printf("SPOOL remaining=%u\n",pendingUploads.load());
  Serial.printf("WIFI connected=%d channel=%d\n", WiFi.status()==WL_CONNECTED && (uint32_t)WiFi.localIP()!=0, WiFi.channel());
  Serial.printf("COWLOG_PARENT ready=%d rx=%lu crc=%lu ack_sent=%lu ack_error=%lu last_rx_age_ms=%ld\n",
    ready, (unsigned long)rxCount, (unsigned long)crcCount,
    (unsigned long)ackCount, (unsigned long)ackErrors,
    rxCount ? (long)(millis() - lastRx) : -1L);
}

void showTelemetry(JsonDocument &p) {
  if (!p["node"].is<const char *>()) return;
  Serial.printf("子機: %s / ID: %lu\n", p["node"].as<const char *>(),
    (unsigned long)p["id"].as<uint32_t>());
  if (p["bat_v"].is<float>())
    Serial.printf("電池電圧: %.3f V（子機ADCの未校正値）\n", p["bat_v"].as<float>());
  else Serial.println("電池電圧: データなし");
  bool fix = p["fix"].is<bool>() && p["fix"].as<bool>();
  Serial.printf("GPS: %s / 使用衛星: %u\n", fix ? "子機報告で新しい測位あり" : "未測位または古い位置",
    p["sat"].as<unsigned>());
  if (fix && p["lat"].is<double>() && p["lon"].is<double>()) {
    double lat = p["lat"].as<double>(), lon = p["lon"].as<double>();
    Serial.printf("緯度: %.6f / 経度: %.6f\n", lat, lon);
    Serial.printf("地図: https://maps.google.com/?q=%.6f,%.6f\n", lat, lon);
  }
}

void setup() {
  Serial.begin(115200); Serial.setTxTimeoutMs(20);
  BootGuard::begin();
  delay(1200);
  WiFi.persistent(false);
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.begin(COWLOG_SSID,COWLOG_PASSWORD);
  configTime(0,0,"time.aws.com","pool.ntp.org");
  Serial.println("COWLOG_GATEWAY_V1");
  Serial.println("GPS・電池電圧・電波状態を受信表示。Wi-Fiへ自動接続。");
  Serial.println("Commands: STATUS, SETTINGS");
  BootGuard::mark(BootGuard::Storage);
  gatewayBoot=esp_random();
  startUploads();
  if (xTaskCreate(IntervalCache::task, "interval_sync", 12288, nullptr, 1, nullptr) != pdPASS)
    Serial.println("Interval sync unavailable");
  BootGuard::mark(BootGuard::Radio);
  initialize();
  CowlogOta::confirm(ready && storageReady);
  BootGuard::mark(BootGuard::Running);
  xTaskCreate(otaWorker,"ota",16384,nullptr,1,nullptr);
}

void loop() {
  static uint32_t lastStorageRetry=0;
  if (!storageReady && millis()-lastStorageRetry>=60000) {
    lastStorageRetry=millis();
    startUploads();
  }
  static bool stable=false;
  if (!stable && ready && storageReady && millis()>60000) { BootGuard::healthy(); stable=true; }
  if (otaReady && !rxFlag) ESP.restart();
  static uint32_t lastAttempt=0;
  if(WiFi.status()!=WL_CONNECTED && millis()-lastAttempt>=30000){
    lastAttempt=millis();
    WiFi.reconnect();
  }
  for (unsigned n=0;n<64 && Serial.available();++n) {
    char c = Serial.read();
    if (c == '\n') {
      command.trim(); command.toUpperCase();
      if (command == "STATUS") status();
      else if (command == "SETTINGS") CowlogLoRa::printSettings();
      command = "";
    } else if (c != '\r' && command.length() < 64) command += c;
  }
  if (millis() - lastStatus >= 5000) { lastStatus = millis(); status(); }
  static uint32_t busySince=0;
  if (ready && digitalRead(CowlogLoRa::BUSY_PIN)==HIGH) {
    if (!busySince) busySince=millis();
    else if (millis()-busySince>=2000) {
      Serial.println("RADIO_BUSY_STUCK");
      ready=false; lastInit=millis(); busySince=0;
    }
  } else busySince=0;
  if (!ready) {
    if (millis() - lastInit >= 10000) initialize();
    delay(1); return;
  }
  if (!rxFlag) { delay(1); return; }
  uint32_t at = millis();
  rxFlag = false;
  uint8_t bytes[256]{};
  const size_t length = radio.getPacketLength();
  if (!length || length > 255) { listen(); return; }
  int rc = radio.readData(bytes, length);
  if (rc != RADIOLIB_ERR_NONE) {
    if (rc == RADIOLIB_ERR_CRC_MISMATCH) ++crcCount;
    Serial.printf("RX_ERROR=%d\n", rc); listen(); return;
  }
  float rssi = radio.getRSSI(), snr = radio.getSNR();
  ++rxCount; lastRx = millis();
  bool probe=bytes[0]==CowlogDebug::Probe || bytes[0]==CowlogLink::QUALITY_PROBE;
  bool extended = length==sizeof(CowlogLink::DiagnosticReport) && (probe || bytes[0]==CowlogLink::STORED_SAMPLE || bytes[0]==CowlogLink::QUALITY_SAMPLE);
  bool stored = (extended || length==sizeof(CowlogLink::StoredReport)) && (probe || bytes[0]==CowlogLink::STORED_SAMPLE || bytes[0]==CowlogLink::QUALITY_SAMPLE);
  bool otaCapable = stored || length==sizeof(CowlogLink::OtaReport) && bytes[0]==CowlogLink::OTA_SAMPLE;
  bool configurable = otaCapable || length == sizeof(CowlogLink::Report) && bytes[0] == CowlogLink::CONFIG_SAMPLE;
  if (!configurable && (length != sizeof(CowlogLink::Sample) || bytes[0] != CowlogLink::TELEMETRY)) {
    listen();
    return;
  }
  CowlogLink::Sample sample;
  memcpy(&sample, bytes, sizeof(sample));
  if (!sample.intervalSeconds || sample.intervalSeconds > 3600) { listen(); return; }
  uint64_t mac = 0;
  memcpy(&mac, sample.mac, sizeof(sample.mac));
  char node[24];
  snprintf(node, sizeof(node), "collar-%012llX", (unsigned long long)mac);

  GatewayRecord record{};
  memcpy(&record.frame,bytes,std::min(length,sizeof(record.frame)));
  record.ageSeconds=0;
  if (stored) memcpy(&record.ageSeconds,bytes+sizeof(record.frame),sizeof(record.ageSeconds));
  record.rssi=rssi; record.snr=snr; record.gatewayBoot=gatewayBoot;
  record.arrivalTick=esp_timer_get_time()/1000000;
  time_t arrival=time(nullptr);
  if(arrival>=1704067200) record.receivedUtc=arrival;
  if (extended && arrival>=1704067200) {
    CowlogLink::PreviousTx previous;
    memcpy(&previous,bytes+sizeof(CowlogLink::StoredReport),sizeof(previous));
    if (previous.ack==1 || previous.ack==2) LinkMonitor::observe(mac,previous,arrival);
  }
  if (probe && stored && CowlogLink::buildOf(record.frame)>=9) {
    // Never put diagnostic probes into the livestock history or flash FIFO.
    Serial.printf("DEBUG rx seq=%lu\n",(unsigned long)sample.sequence);
  } else if(probe || !enqueueUpload(record)) {
    Serial.printf("SPOOL unavailable: no ACK seq=%lu\n",(unsigned long)sample.sequence);
    listen(); return;
  }

  CowlogLink::ConfigReply reply{};
  reply.ack = {stored ? CowlogLink::STORED_REPLY : configurable ? CowlogLink::CONFIG_REPLY : CowlogLink::ACK, sample.boot, sample.sequence};
  if (configurable) {
    reply.setting = IntervalCache::lookup(mac);
    if (stored && CowlogLink::buildOf(record.frame)>=9 && record.ageSeconds<=6 && !IntervalCache::reserved(mac)) {
      auto lease=IntervalCache::debugFor(mac);
      if (lease.revision && sample.batteryMv>CowlogDebug::LowMv && sample.batteryMv<=4500 &&
          (!probe || record.frame.report.revision==lease.revision))
        reply.setting=lease;
      if (lease.revision && arrival>=1704067200)
        LinkMonitor::debug(mac,lease.revision,sample,arrival,rssi,snr,probe,CowlogLink::hdopOf(record.frame));
    }
    if (stored && CowlogLink::buildOf(record.frame)>=6) reply.setting.seconds |= CowlogLink::LINK_DIAGNOSTICS;
    if (otaCapable && IntervalCache::reserved(mac)) reply.setting.seconds |= CowlogLink::OTA_PENDING;
    if (!CowlogLink::signReply(sample.mac, reply, reply.tag)) { listen(); return; }
  }
  uint32_t elapsed = millis() - at;
  if (elapsed < 120) delay(120 - elapsed);
  int ackRc = RADIOLIB_LORA_DETECTED;
  if (CowlogLink::channelClear(radio)) {
    ackRc = radio.transmit(reinterpret_cast<uint8_t*>(&reply), configurable ? sizeof(reply) : sizeof(reply.ack));
  }
  if (ackRc == RADIOLIB_ERR_NONE) ++ackCount; else ++ackErrors;
  listen();

  JsonDocument p;
  if (otaCapable) {
    CowlogLink::OtaReport frame;
    memcpy(&frame,bytes,sizeof(frame)); p["fw"]=CowlogLink::buildOf(frame);
  }
  p["node"] = node;
  p["id"] = sample.sequence;
  p["boot"] = sample.boot;
  p["period"] = sample.intervalSeconds;
  if (configurable) {
    CowlogLink::Report report;
    memcpy(&report, bytes, sizeof(report));
    p["interval_revision"] = uint32_t(report.revision);
  }
  p["sat"] = sample.satellites;
  bool fix = sample.lat != INT32_MIN && sample.lon != INT32_MIN;
  p["fix"] = fix;
  if (fix) { p["lat"] = sample.lat / 1e6; p["lon"] = sample.lon / 1e6; }
  if (sample.batteryMv != UINT16_MAX) p["bat_v"] = sample.batteryMv / 1000.0;
  if (sample.utc) {
    time_t t = sample.utc;
    struct tm utc;
    gmtime_r(&t, &utc);
    char stamp[24];
    strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%SZ", &utc);
    p["utc"] = stamp;
  }
  p["lora_rssi_dbm"] = rssi;
  p["lora_snr_db"] = snr;
  time_t now = time(nullptr);
  if (now > 1704067200) {
    struct tm utc;
    gmtime_r(&now, &utc);
    char stamp[24];
    strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%SZ", &utc);
    p["received_at"] = stamp;
  }

  Serial.printf("RX seq=%lu RSSI=%.1f dBm SNR=%.2f dB ACK=%d\n",
    (unsigned long)sample.sequence, rssi, snr, ackRc);
  showTelemetry(p);
}
