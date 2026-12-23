#pragma once
#include "cloud_upload.h"
#include "interval_cache.h"
static_assert(sizeof(CowlogLink::DiagnosticReport)==57 && sizeof(CowlogLink::StoredReport)==44);
static_assert(CowlogLink::STORED_SAMPLE==0xd6 && CowlogDebug::Probe==0xd8);
static unsigned collarReceived=0,collarAcks=0,collarErrors=0;
static void handleCollar(const uint8_t* bytes,size_t length,uint32_t at,float rssi,float snr){
  ++collarReceived;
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
  if(!mac || mac==0xffffffffffffULL) { listen(); return; }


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
      if(!lease.revision)debugLease.allow(mac,0,millis());
      if (lease.revision && sample.batteryMv>CowlogDebug::LowMv && sample.batteryMv<=4500 &&
          (!probe || record.frame.report.revision==lease.revision) &&
          debugLease.allow(mac,lease.seconds & ~CowlogDebug::Flag,millis()))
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
  if (ackRc == RADIOLIB_ERR_NONE) ++collarAcks; else ++collarErrors;
  listen();

}
