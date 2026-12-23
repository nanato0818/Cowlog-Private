#include <Arduino.h>
#include <ArduinoJson.h>
#include <esp_sleep.h>
#include <esp_system.h>
#include <esp_timer.h>
#include <WiFi.h>
#include "distance_reader.h"
#include "field_debug.h"
#include "diagnostic_protocol.h"
#include "lora_config.h"
#include "water_protocol.h"
#include "boot_journal.h"
#include <Preferences.h>
#include "runtime_config.h"
#include "runtime_auth.h"
#include "runtime_keys.h"
#ifndef WATER_NODE
#error WATER_NODE must be 1 or 2
#endif
#ifndef WATER_PERIOD_MS
#define WATER_PERIOD_MS 600000
#endif
static_assert(WATER_NODE==1 || WATER_NODE==2,"unknown node");
// PCB J3 TX -> D6 (GPIO43), J4 TX -> D7 (GPIO44). RX pins of A02YYUW float.
constexpr char CHILD_VERSION[]="2.7.3";
constexpr int SENSOR_PINS[]={D6,D7};
static_assert(D6!=D7 && D6!=CowlogLoRa::CS_PIN && D7!=CowlogLoRa::CS_PIN,"pin collision");
HardwareSerial sensorPort1(1),sensorPort2(2);
HardwareSerial *ports[]={&sensorPort1,&sensorPort2};
DistanceReader readers[2];
#include "../cow/bounded_radio.h"
CowlogRadio radio=new Module(CowlogLoRa::CS_PIN,CowlogLoRa::DIO1_PIN,CowlogLoRa::RESET_PIN,CowlogLoRa::BUSY_PIN);
RTC_DATA_ATTR uint32_t rtcMagic=0,bootId=0,sequence=0,wakeCount=0;
RTC_DATA_ATTR int previousAck=-1;
RTC_DATA_ATTR unsigned previousAttempts=0;
RTC_DATA_ATTR uint32_t txAttempts=0,ackCycles=0,txCycles=0;
RTC_DATA_ATTR uint64_t lastRawDiagnosticMs=0;
RTC_DATA_ATTR uint32_t rawDiagnosticSequence=0;
BootJournal boots;
RTC_DATA_ATTR uint64_t coldElapsedMs=0;
uint64_t childClockMs(){return coldElapsedMs+uint64_t(esp_timer_get_time()/1000);}
bool radioReady=false;
uint32_t lastCycle=0,lastRadioRetry=0,lastDiagnostic=0,cycleStarted=0;
Water::RuntimeConfig runtimeConfig;
bool runtimeChanged=false;
RTC_DATA_ATTR int8_t activePower=Unified::MaxPower;
RTC_DATA_ATTR bool powerFallback=false;
RTC_DATA_ATTR uint32_t fallbackRevision=0;
RTC_DATA_ATTR uint64_t debugUntilMs=0;
bool debugging(){return childClockMs()<debugUntilMs;}
Preferences runtimeStore;
uint32_t debugSession=0;
bool reportDebugStop=false;
bool wasDebug=false;
bool setPower(int power){
  if(radio.setOutputPower(power)!=RADIOLIB_ERR_NONE)return false;
  activePower=power;return true;
}
bool acceptMaintenance(const String &reply,const String &expected){
  const String prefix=expected+"|M:";
  if(!reply.startsWith(prefix))return false;
  const int end=reply.lastIndexOf('|');
  String body=reply.substring(0,end), mac=reply.substring(end+1);
  if(mac.length()!=32 || !runtimeVerified(RUNTIME_KEYS[WATER_NODE-1],body.c_str(),mac.c_str()))return false;
  unsigned power=0,seconds=0;unsigned long session=0;int consumed=0;
  String args=body.substring(prefix.length());
  if(sscanf(args.c_str(),"%u:%lu:%u%n",&power,&session,&seconds,&consumed)!=3 ||
     consumed!=int(args.length()) || power>Unified::MaxPower || seconds>900)return false;
  if(powerFallback && fallbackRevision!=runtimeConfig.revision)powerFallback=false;
  if(!setPower(powerFallback?Unified::MaxPower:power))return false;
  const uint64_t now=childClockMs();
  auto action=Water::debugAction(debugSession,debugUntilMs,now,session,seconds);
  if(action==Water::DebugAction::Start || action==Water::DebugAction::CancelPending){
    if(runtimeStore.putUInt("debugSeen",session)!=sizeof(uint32_t))return false;
    debugSession=session;
  }
  if(action==Water::DebugAction::Start){
    debugUntilMs=now+uint64_t(seconds)*1000;
    wasDebug=true;
  }else if(action==Water::DebugAction::Stop || action==Water::DebugAction::CancelPending){
    debugUntilMs=0;reportDebugStop=true;
  }
  return true;
}
void loadRuntime(){
#ifdef WATER_NO_DEEP_SLEEP
  runtimeConfig.sleep=false;
#else
  runtimeConfig.sleep=true;
#endif
  runtimeConfig.periodSec=WATER_PERIOD_MS/1000;
  runtimeStore.begin("water-runtime",false);
  debugSession=runtimeStore.getUInt("debugSeen",0);
  Water::RuntimeConfig saved;
  if(runtimeStore.getBytesLength("active")==sizeof(saved) && runtimeStore.getBytes("active",&saved,sizeof(saved))==sizeof(saved) && saved.valid())runtimeConfig=saved;
}
bool acceptRuntime(const String &reply){
  Water::RuntimeConfig next;char body[160]{},mac[33]{};
  if(!Water::configBody(reply.c_str(),WATER_NODE,bootId,sequence,next,body,sizeof(body),mac) || !runtimeVerified(RUNTIME_KEYS[WATER_NODE-1],body,mac))return false;
  if(!Water::newerConfig(next,runtimeConfig))return true;
  if(runtimeStore.putBytes("active",&next,sizeof(next))==sizeof(next)){runtimeConfig=next;runtimeChanged=true;Serial.printf("CONFIG_APPLIED revision=%lu period=%lu sleep=%d awake=%lu\n",(unsigned long)next.revision,(unsigned long)next.periodSec,next.sleep,(unsigned long)next.awakeSec);}
  return true;
}
void pauseCollect(uint32_t ms);
void maybeSleep(){
  if(debugging() || !runtimeConfig.sleep)return;
  const uint32_t elapsed=uint32_t(millis()-cycleStarted);
  if(!debugging() && elapsed<runtimeConfig.awakeSec*1000)pauseCollect(runtimeConfig.awakeSec*1000-elapsed);
  if(radioReady)radio.sleep();
  for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i)ports[i]->end();
  const auto &effective=runtimeConfig;
  const uint32_t sleepMs=Water::sleepMillis(effective,uint32_t(millis()-cycleStarted),esp_random()%2000);
  Serial.printf("SLEEP %lu ms; sensor supply stays ON with current PCB\n",(unsigned long)sleepMs);Serial.flush();
  coldElapsedMs+=uint64_t(esp_timer_get_time()/1000)+sleepMs;
  esp_sleep_enable_timer_wakeup(uint64_t(sleepMs)*1000);esp_deep_sleep_start();
}
void collect() {
  for (unsigned i=0;i<Water::sensorCount(WATER_NODE);++i)
    while(ports[i]->available()) readers[i].feed(uint8_t(ports[i]->read()),millis());
}
void pauseCollect(uint32_t ms) {
  const uint32_t start=millis();
  while(uint32_t(millis()-start)<ms){collect();delay(2);}
}
void printSensors(){
  for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i){
    const auto r=readers[i].reading(millis());
    Serial.printf("SENSOR node=%u sensor=%u tank=%u pin=%d ok=%d distance_mm=%u samples=%u spread_mm=%u checksum_errors=%lu\n",
      WATER_NODE,i+1,Water::tankFor(WATER_NODE,i+1),SENSOR_PINS[i],r.valid,r.median,r.samples,r.spread,(unsigned long)readers[i].checksumErrors);
    const auto d=readers[i].diagnostic(millis());
    Serial.printf("SENSOR_RAW sensor=%u state=%u has_raw=%d raw_mm=%u raw_age_ms=%lu valid_age_ms=%lu range_errors=%lu\n",i+1,d.state,d.hasRaw,d.raw,(unsigned long)d.rawAge,(unsigned long)d.validAge,(unsigned long)readers[i].rangeErrors);
  }
}
void sendBootJournal(){
  if(!radioReady)return;
  JsonDocument packet;packet["v"]=Water::VERSION;packet["t"]="boot";packet["n"]=WATER_NODE;
  packet["b"]=bootId;packet["q"]=sequence;packet["u"]=coldElapsedMs+uint64_t(esp_timer_get_time()/1000);
  packet["p"]=boots.ok;
  boots.encode(packet["j"].to<JsonArray>());
  String body;serializeJson(packet,body);
  if(body.length()>Water::MAX_PACKET){Serial.println("BOOT_JOURNAL_TOO_LARGE");return;}
  if(radio.transmit(body)==RADIOLIB_ERR_NONE){String ack;radio.receive(ack,0,1800);}
}
void sendRawDiagnostics(){
 if(!radioReady)return;
 const uint64_t now=childClockMs();if(lastRawDiagnosticMs && now-lastRawDiagnosticMs<120000)return;
 lastRawDiagnosticMs=now;
 for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i){
  pauseCollect(400+WATER_NODE*200+esp_random()%700);
  const auto d=readers[i].diagnostic(millis());
  JsonDocument p;p["v"]=Water::VERSION;p["t"]="diag";p["n"]=WATER_NODE;p["b"]=bootId;
  if(++rawDiagnosticSequence==0)++rawDiagnosticSequence;p["q"]=rawDiagnosticSequence;
  auto z=p["z"].to<JsonArray>();z.add(i+1);z.add(d.state);
  if(d.hasRaw){z.add(d.raw);z.add(d.rawAge);}else{z.add(nullptr);z.add(nullptr);}
  if(d.hasValid)z.add(d.validAge);else z.add(nullptr);
  if(d.hasBytes)z.add(d.byteAge);else z.add(nullptr);
  z.add(readers[i].checksumErrors);z.add(readers[i].rangeErrors);z.add(readers[i].validFrames);z.add(sequence);
  auto c=p["c"].to<JsonArray>();c.add(txAttempts);c.add(ackCycles);c.add(txCycles);
  String data;serializeJson(p,data);
  if(data.length()<=Water::MAX_PACKET&&Water::validSensorDiagnostic(p.as<JsonVariantConst>())){
   const int result=radio.transmit(data);Serial.printf("RAW_DIAGNOSTIC sensor=%u state=%u raw=%u has_raw=%d frame_age=%lu range_errors=%lu radio=%d\n",i+1,d.state,d.raw,d.hasRaw,(unsigned long)d.rawAge,(unsigned long)readers[i].rangeErrors,result);
  }else Serial.println("RAW_DIAGNOSTIC_SKIPPED_SIZE_OR_FORMAT");
 }
}
void sendCycle(){
  runtimeChanged=false;
  if(++sequence==0){bootId=esp_random();sequence=1;}
  if(!debugging() && !reportDebugStop)sendBootJournal();
  collect();printSensors();
  DistanceReader::Reading samples[2];const uint32_t captured=millis();
  DistanceReader::Diagnostic diagnostics[2];
  for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i){
    samples[i]=readers[i].reading(captured);diagnostics[i]=readers[i].diagnostic(captured);
  }
  const uint64_t stamp=childClockMs();
  const uint32_t remaining=debugUntilMs>stamp?(debugUntilMs-stamp+999)/1000:0;
  bool acknowledged=false;unsigned attempts=0;
  const uint32_t upSec=uint32_t(esp_timer_get_time()/1000000);
  char expected[64];Water::makeAck(expected,sizeof(expected),WATER_NODE,bootId,sequence);
  for(unsigned attempt=0;radioReady && attempt<3 && !acknowledged;++attempt){
    // All retries carry the same identity AND frozen measurement, only its age changes.
    if(attempt && remaining && !debugging())break;
    JsonDocument packet;packet["v"]=Water::VERSION;packet["n"]=WATER_NODE;packet["b"]=bootId;packet["q"]=sequence;
    packet["p"]=activePower;if(activePower<=10)packet["h"]=1;packet["m"]=remaining>0;packet["j"]=debugSession;packet["l"]=remaining;packet["f"]=CHILD_VERSION;packet["c"]=runtimeConfig.revision;packet["w"]=runtimeConfig.awakeSec;
    JsonArray x=packet["x"].to<JsonArray>();x.add(upSec);x.add(wakeCount);x.add(runtimeConfig.periodSec);x.add(runtimeConfig.sleep?0:1);
    x.add(previousAck);x.add(previousAttempts);
    JsonArray errors=packet["e"].to<JsonArray>();
    for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i)errors.add(readers[i].checksumErrors);
    JsonArray sensors=packet["s"].to<JsonArray>();
    for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i){
      JsonObject s=sensors.add<JsonObject>();const auto &x=samples[i];
      s["i"]=i+1;s["ok"]=x.valid;
      const auto &d=diagnostics[i];s["t"]=d.state;
      if(d.hasRaw && d.rawAge<=DistanceReader::freshMs)s["u"]=d.raw;
      if(x.valid){s["d"]=x.median;s["a"]=x.age+uint32_t(millis()-captured);s["k"]=x.samples;s["r"]=x.spread;}
      else{s["d"]=nullptr;}
    }
    String data;serializeJson(packet,data);
    if(data.length()>Water::MAX_PACKET){packet.remove("e");serializeJson(packet,data="");}
    if(data.length()>Water::MAX_PACKET){packet.remove("f");serializeJson(packet,data="");}
    if(data.length()>Water::MAX_PACKET){packet.remove("x");serializeJson(packet,data="");}
    if(data.length()>Water::MAX_PACKET){packet.remove("w");packet.remove("m");serializeJson(packet,data="");}
    if(data.length()>Water::MAX_PACKET){
      for(JsonObject sensor:sensors)if(sensor["ok"]==true)sensor.remove("u");
      serializeJson(packet,data="");
    }
    if(data.length()>Water::MAX_PACKET || packet.overflowed() || measureJson(packet)!=data.length() || !Water::validPacket(packet.as<JsonVariantConst>())){Serial.println("PACKET_INVALID_OR_EXPIRED");break;}
    attempts=attempt+1;++txAttempts;
    const int sent=radio.transmit(data);
    if(sent==RADIOLIB_ERR_NONE){
      String ack;const int result=radio.receive(ack,0,1800);
      acknowledged=result==RADIOLIB_ERR_NONE && (ack==expected || (ack.startsWith(String(expected)+"|C:") && acceptRuntime(ack)) || acceptMaintenance(ack,String(expected)));
    }
    Serial.printf("TX attempt=%u parent_durable_ack=%s\n",attempt+1,acknowledged?"yes":"no");
    if(!acknowledged && activePower!=Unified::MaxPower && setPower(Unified::MaxPower)){
      powerFallback=true;fallbackRevision=runtimeConfig.revision;
    }
    if(!acknowledged && attempt<2)pauseCollect(350+WATER_NODE*150+esp_random()%900);
  }
  ++txCycles;if(acknowledged)++ackCycles;
  previousAck=acknowledged?1:0;previousAttempts=attempts;
  lastCycle=millis();
}
void sendAndConfirm(){sendCycle();if(runtimeChanged){pauseCollect(150);sendCycle();}if(reportDebugStop && !wasDebug){reportDebugStop=false;sendCycle();}
  if(!debugging())sendRawDiagnostics();}
void setup() {
  Serial.begin(115200);
  Serial.setTxTimeoutMs(20);
  loadRuntime();cycleStarted=millis();
  const bool cold=esp_sleep_get_wakeup_cause()!=ESP_SLEEP_WAKEUP_TIMER;
  const bool interruptWatchdog=esp_reset_reason()==ESP_RST_INT_WDT;
  const bool newSession=interruptWatchdog || cold || rtcMagic!=0x57415432;
  if(newSession){rtcMagic=0x57415432;bootId=esp_random();sequence=0;wakeCount=0;previousAck=-1;previousAttempts=0;}
  boots.begin("water-boots");
  if(newSession){coldElapsedMs=0;lastRawDiagnosticMs=0;rawDiagnosticSequence=0;txAttempts=0;ackCycles=0;txCycles=0;boots.start(bootId);}
  if(newSession){activePower=Unified::MaxPower;debugUntilMs=0;powerFallback=false;}
  if(interruptWatchdog){
    // Save the boot reason above, then defer all peripheral setup until the timer wake.
    const uint32_t waitMs=runtimeConfig.periodSec*1000U;
    if(esp_sleep_enable_timer_wakeup(uint64_t(waitMs)*1000)==ESP_OK){
      coldElapsedMs=uint64_t(esp_timer_get_time()/1000)+waitMs;
      esp_deep_sleep_start();
    }
    // Even if the wake timer cannot be armed, rate-limit this startup.
    delay(waitMs);
  }
  WiFi.mode(WIFI_OFF);
  ++wakeCount;
  Serial.printf("Mizulog child %s node=water-%02u boot=%lu seq=%lu\n",CHILD_VERSION,WATER_NODE,(unsigned long)bootId,(unsigned long)sequence);
  for(unsigned i=0;i<Water::sensorCount(WATER_NODE);++i){
    ports[i]->setRxBufferSize(512);
    ports[i]->begin(9600,SERIAL_8N1,SENSOR_PINS[i],-1);
  }
  radioReady=CowlogLoRa::begin(radio)==RADIOLIB_ERR_NONE;
  if(radioReady && !setPower(Unified::restoredPower(activePower)))
    radioReady=setPower(Unified::MaxPower);
  lastRadioRetry=millis();
  // Independent readers; a missing sensor cannot block the other sensor.
  pauseCollect(2200);
  if(cold && WATER_NODE==2)pauseCollect(3000); // stagger the very first transmission too
  pauseCollect(esp_random()%1000);
  sendAndConfirm();
  maybeSleep();
  Serial.printf("RUNTIME period=%lu sleep=%d revision=%lu\n",(unsigned long)runtimeConfig.periodSec,runtimeConfig.sleep,(unsigned long)runtimeConfig.revision);
}
void loop(){
  collect();
  const uint32_t now=millis();
  if(uint32_t(now-lastDiagnostic)>=2000){
    lastDiagnostic=now;printSensors();
    Serial.printf("CHILD_STATUS node=%u deep_sleep=disabled radio=%d seq=%lu\n",WATER_NODE,radioReady,(unsigned long)sequence);
  }
  if(!radioReady && uint32_t(now-lastRadioRetry)>=10000){
    lastRadioRetry=now;radioReady=CowlogLoRa::begin(radio)==RADIOLIB_ERR_NONE && setPower(Unified::restoredPower(activePower));
  }
  if(wasDebug && !debugging()){
    wasDebug=false;debugUntilMs=0;reportDebugStop=true;
    cycleStarted=millis();sendCycle();reportDebugStop=false;maybeSleep();
  }else if(debugging()){
    // Allow fresh UART samples and give the other child a contention window.
    // Periodically leave enough silence for an entire normal uplink and ACK.
    const uint32_t delayMs=previousAck==0 || sequence%8==0?3200:350;
    if(uint32_t(now-lastCycle)>=delayMs){pauseCollect(esp_random()%250);sendCycle();}
  }else if(uint32_t(now-lastCycle)>=runtimeConfig.periodSec*1000){
    cycleStarted=millis();sendAndConfirm();maybeSleep();
  }
  delay(2);
}
