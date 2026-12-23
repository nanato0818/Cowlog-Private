#pragma once
#include "../../telemetry_link.h"

// Latest diagnostic per collar, independent of the durable measurement FIFO.
namespace LinkMonitor {
struct Observation {
  uint64_t mac;
  CowlogLink::PreviousTx tx;
  uint32_t at;
  bool dirty;
};
static Observation slots[100];
static unsigned cursor;
static portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;
static void observe(uint64_t mac, const CowlogLink::PreviousTx &tx, uint32_t at) {
  portENTER_CRITICAL(&mux);
  for (auto &slot : slots) {
    if (!slot.mac || slot.mac == mac) {
      slot = {mac,tx,at,true};
      break;
    }
  }
  portEXIT_CRITICAL(&mux);
}
struct Probe {
  uint64_t mac;
  uint32_t id, at, seq;
  int16_t rssi, snr100;
  uint16_t mv, hdop100;
  uint8_t satellites;
  bool fix, active, dirty;
};
static Probe probes[100];
static unsigned probeCursor;
static void debug(uint64_t mac,uint32_t id,const CowlogLink::Sample &s,uint32_t at,float rssi,float snr,bool active,uint16_t hdop100) {
  portENTER_CRITICAL(&mux);
  for(auto &p:probes) if(!p.mac || p.mac==mac){
    p={mac,id,at,s.sequence,int16_t(roundf(rssi)),int16_t(roundf(snr*100)),s.batteryMv,hdop100,
       s.satellites,s.lat!=INT32_MIN && s.lon!=INT32_MIN,active,true};
    break;
  }
  portEXIT_CRITICAL(&mux);
}
static String report(Observation (&batch)[8], unsigned &count) {
  JsonDocument doc;
  char id[28];
  snprintf(id,sizeof(id),"gateway-%012llX",(unsigned long long)ESP.getEfuseMac());
  doc["gateway"]=id;
  doc["water_key_ready"]=WaterSwitch::registered.load();
  doc["water_enabled"]=waterEnabled();
  doc["water_revision"]=WaterSwitch::revision.load();
  int rssi=WiFi.RSSI();
  if (rssi<0 && rssi>=-127) doc["wifi_rssi_dbm"]=rssi;
  if (storageReady.load()) doc["pending_uploads"]=pendingUploads.load();
  JsonArray rows=doc["collars"].to<JsonArray>();
  count=0;
  portENTER_CRITICAL(&mux);
  for(unsigned i=0;i<100 && count<8;++i) {
    auto &slot=slots[cursor];
    cursor=(cursor+1)%100;
    if(slot.dirty) batch[count++]=slot;
  }
  portEXIT_CRITICAL(&mux);
  for(unsigned i=0;i<count;i++) {
    auto &s=batch[i];
    snprintf(id,sizeof(id),"collar-%012llX",(unsigned long long)s.mac);
    auto row=rows.add<JsonObject>();
    row["id"]=id; row["at"]=s.at; row["ack"]=s.tx.ack==2;
    row["boot"]=uint32_t(s.tx.boot); row["seq"]=uint32_t(s.tx.sequence); row["retries"]=uint32_t(s.tx.retries);
  }
  // Latest-only debug snapshots; a missed POST is replaced by the next probe.
  Probe snap[8];
  unsigned n=0;
  portENTER_CRITICAL(&mux);
  for(unsigned i=0;i<100 && n<8;i++){
    auto &p=probes[probeCursor];
    probeCursor=(probeCursor+1)%100;
    if(p.dirty){ snap[n++]=p; p.dirty=false; }
  }
  portEXIT_CRITICAL(&mux);
  for(unsigned i=0;i<n;i++){
    auto &p=snap[i];
    snprintf(id,sizeof(id),"collar-%012llX",(unsigned long long)p.mac);
    auto row=doc["debug"][id].to<JsonObject>();
    row["session"]=p.id; row["at"]=p.at; row["seq"]=p.seq;
    row["rssi"]=p.rssi; row["snr100"]=p.snr100; row["mv"]=p.mv;
    row["sat"]=p.satellites; if(p.hdop100) row["hdop100"]=p.hdop100;
    row["fix"]=p.fix; row["active"]=p.active;
  }
  String text; serializeJson(doc,text); return text;
}
static void delivered(const Observation *batch,unsigned count) {
  portENTER_CRITICAL(&mux);
  for(unsigned i=0;i<count;i++) for(auto &s:slots) {
    const auto &sent=batch[i];
    if(s.mac==sent.mac && s.at==sent.at && memcmp(&s.tx,&sent.tx,sizeof(s.tx))==0) {s.dirty=false;break;}
  }
  portEXIT_CRITICAL(&mux);
}
}
