#pragma once
#include "../../telemetry_link.h"
#include "cloud_local.h"
#include "aws_ca.h"
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>

#include "link_monitor.h"

namespace IntervalCache {
struct Entry {
  uint64_t mac;
  CowlogLink::Setting setting;
};
static Entry snapshots[2][100];
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static unsigned current, count;
static uint64_t otaTargets[2][100];
static unsigned otaCount;
struct Lease { uint64_t mac; uint32_t id, expiry; };
static Lease leases[2][100];
static unsigned leaseCount;
static int64_t fetchedAt;
static CowlogLink::Setting debugFor(uint64_t mac) {
  CowlogLink::Setting result{};
  const int64_t now=time(nullptr);
  const int64_t tick=esp_timer_get_time();
  portENTER_CRITICAL(&lock);
  if (now>=1704067200 && tick-fetchedAt<30000000) {
    for(unsigned i=0;i<leaseCount;i++){
      auto &l=leases[current][i];
      // Leave room for radio delivery and an in-flight ACK timeout.
      int64_t left=int64_t(l.expiry)-now-4;
      if(l.mac==mac && left>0 && left<=CowlogDebug::MaxSeconds){
        result={l.id,uint16_t(CowlogDebug::Flag|left)};
        break;
      }
    }
  }
  portEXIT_CRITICAL(&lock);
  return result;
}
static bool reserved(uint64_t mac) {
  bool found=false;
  portENTER_CRITICAL(&lock);
  for(unsigned i=0;i<otaCount;i++) if(otaTargets[current][i]==mac) {found=true;break;}
  portEXIT_CRITICAL(&lock);
  return found;
}

static CowlogLink::Setting lookup(uint64_t mac) {
  CowlogLink::Setting result{};
  portENTER_CRITICAL(&lock);
  for (unsigned i = 0; i < count; ++i) {
    if (snapshots[current][i].mac == mac) {
      result = snapshots[current][i].setting;
      break;
    }
  }
  portEXIT_CRITICAL(&lock);
  return result;
}

static void refresh(const String &url) {
  Unified::Network guard;
  WiFiClientSecure client;
  client.setCACert(CLOUD_CA);
  client.setHandshakeTimeout(8);
  HTTPClient http;
  http.setTimeout(6000);
  http.setConnectTimeout(6000);
  if (!http.begin(client, url)) return;
  http.addHeader("Authorization", CLOUD_AUTH);
  LinkMonitor::Observation batch[8];
  unsigned batchCount;
  String report=LinkMonitor::report(batch,batchCount);
  http.addHeader("Content-Type","application/json");
  int code=http.POST(report);
  if(code==200) LinkMonitor::delivered(batch,batchCount);
  else if(http.GET()!=200) return; // Keep fetching settings if diagnostics are unavailable.
  JsonDocument payload;
  if (deserializeJson(payload, http.getString())) return;
  // GET fallback is for collars only. A grant must target this device.
  auto water=payload["water"].as<JsonObjectConst>();
  char id[28];
  snprintf(id,sizeof(id),"gateway-%012llX",(unsigned long long)ESP.getEfuseMac());
  if(code==200 && water["gateway"]==id && water["enabled"].is<bool>() && water["revision"].is<uint32_t>())
    WaterSwitch::apply(water["enabled"],water["revision"],esp_timer_get_time());
  else WaterSwitch::validUntil.store(0);
  auto rows = payload["settings"].as<JsonArray>();
  if (rows.isNull() || rows.size() > 100) return;
  unsigned next = 1 - current, used = 0;
  for (JsonArray row : rows) {
    const char *id = row[0] | "";
    if (strlen(id) != 19 || strncmp(id, "collar-", 7) != 0 ||
        strspn(id + 7, "0123456789abcdefABCDEF") != 12) continue;
    if (!row[1].is<uint32_t>() || !row[2].is<uint16_t>()) return;
    CowlogLink::Setting setting{row[1].as<uint32_t>(), row[2].as<uint16_t>()};
    if (!setting.revision || !CowlogLink::validPeriod(setting.seconds)) return;
    snapshots[next][used++] = {strtoull(id + 7, nullptr, 16), setting};
  }
  unsigned active=0;
  for(JsonArray row:payload["debug"].as<JsonArray>()){
    const char *id=row[0] | "";
    if(active>=100 || strlen(id)!=19 || strncmp(id,"collar-",7) ||
       strspn(id+7,"0123456789abcdefABCDEF")!=12 ||
       !row[1].is<uint32_t>() || !row[2].is<uint32_t>()) continue;
    leases[next][active++]={strtoull(id+7,nullptr,16),row[1].as<uint32_t>(),row[2].as<uint32_t>()};
  }
  unsigned targets=0;
  for(const char *id : payload["ota"].as<JsonArray>()) {
    if (!id || strncmp(id,"collar-",7) || strlen(id)!=19 || targets>=100) continue;
    otaTargets[next][targets++]=strtoull(id+7,nullptr,16);
  }
  portENTER_CRITICAL(&lock);
  leaseCount=active;
  fetchedAt=esp_timer_get_time();
  otaCount=targets;
  current = next;
  count = used;
  portEXIT_CRITICAL(&lock);
}

static void task(void*) {
  String url(CLOUD_URL);
  const String suffix = "/v1/measurements";
  if (!url.endsWith(suffix)) { vTaskDelete(nullptr); return; }
  url.remove(url.length() - suffix.length());
  url += "/v1/gateway/intervals";
  while (true) {
    if (WiFi.status() == WL_CONNECTED && time(nullptr) >= 1704067200) {
      refresh(url);
      vTaskDelay(pdMS_TO_TICKS(leaseCount ? 2000 : 15000));
    } else vTaskDelay(pdMS_TO_TICKS(1000));
  }
}
}
