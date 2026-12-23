#include <Arduino.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include <LittleFS.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <esp_timer.h>
#include <esp_system.h>
#include <time.h>
#include "lora_config.h"
#include "amazon_root_ca.h"
#include "water_protocol.h"
#include "boot_journal.h"
#include "upload_schedule.h"
#include "runtime_config.h"
#include "runtime_auth.h"
#include "runtime_keys.h"
#include "level_policy.h"
#include "queue_policy.h"
#include "shared.h"
#include "wifi_local.h"
#include "../cow/bounded_radio.h"
#include "../cow/boot_guard.h"
#define OTA_ROLE "gateway"
#define COWLOG_BUILD 13
#include "water_switch.h"
static bool waterEnabled(){return WaterSwitch::activeAt(esp_timer_get_time());}
#include "../cow/ota_update.h"
#include "diagnostic_protocol.h"
#include "radio_health.h"

constexpr char API_BASE[]="https://yo4kxl32lb.execute-api.ap-northeast-1.amazonaws.com";
CowlogRadio radio=new Module(CowlogLoRa::CS_PIN,CowlogLoRa::DIO1_PIN,CowlogLoRa::RESET_PIN,CowlogLoRa::BUSY_PIN);
Preferences settings;
BootJournal boots;
JsonDocument childBoots[2];
SemaphoreHandle_t lock;
bool fsReady=false;
std::atomic<bool> radioReady{false};
volatile bool receivedFlag=false;
volatile uint32_t receivedAt=0;
void IRAM_ATTR onReceive(){receivedAt=millis();receivedFlag=true;}
struct RadioDiagnostic {
 uint32_t rx=0,crc=0,readErrors=0,invalid=0,ackSent=0,ackErrors=0,ackMaxMs=0,lateAcks=0,recoveries=0,initErrors=0,receiveErrors=0,busyFaults=0;
 int lastError=0;bool boosted=false;
};
portMUX_TYPE radioMux=portMUX_INITIALIZER_UNLOCKED;
RadioDiagnostic radioDiagnostic;
Water::RadioFaultPolicy radioFault;
template<class F> void radioStats(F update){portENTER_CRITICAL(&radioMux);update(radioDiagnostic);portEXIT_CRITICAL(&radioMux);}
void listen(){
 radioFault.busyStuck(false,millis());receivedFlag=false;
 const int result=radio.startReceive();radioReady=result==RADIOLIB_ERR_NONE;
 if(!radioReady)radioStats([&](RadioDiagnostic &d){++d.receiveErrors;d.lastError=result;});
}
#include "lease.h"
static Unified::DebugLease debugLease;
#include "../cow/parent/src/collar.h"
static_assert(Water::MAX_PACKET==240 && CowlogLoRa::TX_POWER_DBM==Unified::MaxPower);
static std::atomic<bool> otaReady{false};
static void otaWorker(void*) {
  for(;;) {
    vTaskDelay(pdMS_TO_TICKS(60000));
    if (!otaReady && storageReady && radioReady && WiFi.status()==WL_CONNECTED && time(nullptr)>=1704067200) {
      Unified::Network guard;
      if(CowlogOta::stage()) otaReady=true;
    }
  }
}
void beginRadio(bool recovery){
 radioReady=false;radioFault.clear();
 int result=CowlogLoRa::begin(radio);
 if(result==RADIOLIB_ERR_NONE)result=radio.setRxBoostedGainMode(true,true);
 radioStats([&](RadioDiagnostic &d){d.boosted=result==RADIOLIB_ERR_NONE;if(recovery)++d.recoveries;if(result!=RADIOLIB_ERR_NONE){++d.initErrors;d.lastError=result;}});
 if(result==RADIOLIB_ERR_NONE){radio.setPacketReceivedAction(onReceive);listen();}
 Serial.printf("RADIO_INIT boosted=%d result=%d recovery=%d\n",result==RADIOLIB_ERR_NONE,result,recovery);
}
void sendAck(String response,uint32_t at){
 if(!waterEnabled())return;
 const uint32_t wait=Water::ackTurnaroundWait(at,millis());if(wait)delay(wait);
 const uint32_t latency=millis()-at;
 const int result=CowlogLink::channelClear(radio) ? radio.transmit(response) : RADIOLIB_LORA_DETECTED;
 radioStats([&](RadioDiagnostic &d){if(result==RADIOLIB_ERR_NONE)++d.ackSent;else{++d.ackErrors;d.lastError=result;}if(latency>d.ackMaxMs)d.ackMaxMs=latency;if(latency>=1000)++d.lateAcks;});
 Serial.printf("PARENT_ACK radio=%d latency_ms=%lu (durable locally, not AWS confirmation)\n",result,(unsigned long)latency);
}
#include "maintenance.h"
uint32_t parentBoot=0;
Maintenance::Command pending;
uint32_t consumed=0;
bool radioResetOk=false;
// The spare slot tracks a committed replacement across a failed eviction or reset.
String paths[Water::MAX_QUEUE+1];
uint32_t deferredUntil[Water::MAX_QUEUE+1]{};
Water::LatestUploads<String> latestUploads;
Water::RuntimeConfig desiredRuntime[2];
uint8_t desiredPower[2]={Unified::MaxPower,Unified::MaxPower};
int64_t debugDeadline[2]={};
uint32_t debugIds[2]={},debugSeconds[2]={};
uint16_t minimumMm[3]={30,30,30};
bool estimateFull[2]={false,false};
unsigned pathCount=0;
String processingPath;
uint32_t queueEvicted=0,retiredUncalibrated=0;
bool statusApiReady=false;
Water::Calibration calibration[3];
struct RemoteCalibration { uint32_t magic=0x43414c31; Water::Calibration value; char revision[33]{}; };
char calibrationRevision[3][33]{};
char deviceKey[97]{};

String lastDone[2];
char wifiSsid[33]{},wifiPassword[65]{};
uint32_t wifiRevision=0;
volatile int lastHttp=0,lastTelemetryHttp=0;
uint32_t diagnosticSequence=0,bootCount=0,lastTelemetryOkAt=0;
struct ChildDiagnostic {String packet;int64_t receivedMs=0;float rssi=0,snr=0;};
ChildDiagnostic childDiagnostics[2];
struct RawDiagnostic {String packet;int64_t receivedMs=0;};
RawDiagnostic rawDiagnostics[2][2];
uint32_t queueRemoved=0,queueInserted=0,uploadFailures=0;

String usbLine;
bool usbOverflow=false;
class Guard {public:Guard(){xSemaphoreTake(lock,portMAX_DELAY);}~Guard(){xSemaphoreGive(lock);}};

void cacheRawDiagnostic(JsonDocument &packet){
 if(!Water::validSensorDiagnostic(packet.as<JsonVariantConst>()))return;
 Guard g;const unsigned n=packet["n"],sensor=packet["z"][0];auto &cache=rawDiagnostics[n-1][sensor-1];
 if(!cache.packet.isEmpty()){
  JsonDocument old;if(!deserializeJson(old,cache.packet)&&old["b"]==packet["b"]&&old["q"].as<uint32_t>()>=packet["q"].as<uint32_t>())return;
 }
 serializeJson(packet,cache.packet="");cache.receivedMs=esp_timer_get_time()/1000;
}

String identity(JsonVariantConst p){
  char key[64];snprintf(key,sizeof(key),"%u-%08lx-%08lx",p["n"].as<unsigned>(),(unsigned long)p["b"].as<uint32_t>(),(unsigned long)p["q"].as<uint32_t>());return key;
}
// Caller holds lock. rename commits complete records; never delete an old record before replacing it.
bool commit(const String &path,JsonDocument &doc){
  if(doc.overflowed())return false;
  String tmp=path+".tmp";File f=LittleFS.open(tmp,"w");if(!f)return false;
  size_t expected=measureJson(doc),written=serializeJson(doc,f);f.flush();f.close();
  if(written!=expected){LittleFS.remove(tmp);return false;}
  if(!LittleFS.rename(tmp,path)){LittleFS.remove(tmp);return false;}return true;
}
bool load(const String &path,JsonDocument &doc){
  File f=LittleFS.open(path,"r");if(!f)return false;
  bool ok=!deserializeJson(doc,f);f.close();return ok;
}
void removePath(unsigned index){
  if(!LittleFS.remove(paths[index])){Serial.println("QUEUE_DELETE_FAILED");return;}
  ++queueRemoved;
  for(unsigned i=index+1;i<pathCount;++i){paths[i-1]=paths[i];deferredUntil[i-1]=deferredUntil[i];}
  paths[--pathCount]="";
  deferredUntil[pathCount]=0;
}
void scanStorage(){
  pathCount=0;File root=LittleFS.open("/");File f=root.openNextFile();
  while(f){String path=f.path();f.close();
    if(path.endsWith(".tmp"))LittleFS.remove(path);
    else if(path.startsWith("/q-") && path.endsWith(".json") && pathCount<=Water::MAX_QUEUE)paths[pathCount++]=path;
    f=root.openNextFile();
  }
  root.close();
}
bool acceptPacket(JsonDocument &packet,float rssi,float snr){
  Guard g;
  String key=identity(packet.as<JsonVariantConst>());unsigned node=packet["n"];
  auto &diagnostic=childDiagnostics[node-1];
  JsonDocument before;bool same=!diagnostic.packet.isEmpty() && !deserializeJson(before,diagnostic.packet) && identity(before.as<JsonVariantConst>())==key;
  if(!same){serializeJson(packet,diagnostic.packet="");diagnostic.receivedMs=esp_timer_get_time()/1000;diagnostic.rssi=rssi;diagnostic.snr=snr;}
  if(!fsReady)return false;
  // Do not acknowledge a value we cannot convert on a newly provisioned gateway.
  for(JsonObjectConst sensor:packet["s"].as<JsonArrayConst>()){
    unsigned tank=Water::tankFor(node,sensor["i"]);
    if(sensor["ok"]==true && (!tank || !calibration[tank-1].valid())){
      Serial.printf("WATER_CALIBRATION_PENDING tank=%u\n",tank);
      return false;
    }
  }
  static uint32_t lastSavedDebug[2]{},savedSession[2]{};
  const bool debug=packet["j"].as<uint32_t>() && packet["l"].as<unsigned>()>0;
  const unsigned slot=node-1;
  // Debug ACKs confirm live reception. Keep the normal archive cadence even
  // during a Wi-Fi outage, so a debug burst cannot evict normal measurements.
  uint32_t archivePeriod=packet["x"][2]|desiredRuntime[slot].periodSec;
  if(debug && savedSession[slot]==packet["j"].as<uint32_t>() &&
     millis()-lastSavedDebug[slot]<archivePeriod*1000u)return true;
  const String path="/q-"+key+".json";
  if(lastDone[node-1]==key)return true;
  if(LittleFS.exists(path)){
    JsonDocument existing;return load(path,existing) && identity(existing["p"])==key;
  }
  // Bound retained history rather than stopping all new measurements. Never evict
  // the record currently being uploaded or an acknowledged latest retry slot.
  if(pathCount>Water::MAX_QUEUE)return false;
  unsigned victim=pathCount;
  if(pathCount==Water::MAX_QUEUE){
    victim=Water::evictionCandidate(paths,pathCount,processingPath,[](const String& key){return latestUploads.contains(key);});
    if(victim==pathCount)return false;
  }
  JsonDocument record;record["p"]=packet.as<JsonVariantConst>();
  int64_t now=time(nullptr);record["at"]=now>=Water::MIN_EPOCH?now:0;
  record["mono"]=int64_t(esp_timer_get_time()/1000);record["host"]=parentBoot;record["done"]=0;
  record["rssi"]=rssi;record["snr"]=snr;
  // Freeze calibration at receive time; a later edit cannot reinterpret queued readings.
  auto snapshot=record["cal"].to<JsonArray>();
  for(unsigned k=0;k<Water::sensorCount(node);++k){auto item=snapshot.add<JsonObject>();const unsigned t=Water::tankFor(node,k+1)-1;item["minimumMm"]=minimumMm[t];item["revision"]=calibrationRevision[t];auto pts=item["points"].to<JsonArray>();if(calibration[t].valid())for(unsigned j=0;j<calibration[t].count;++j){auto v=pts.add<JsonObject>();v["mm"]=calibration[t].points[j].mm;v["percent"]=calibration[t].points[j].percent;}}

  // Only an explicit sensor failure in this packet can create estimated full.
  // Freeze the receive time and deadline: radio silence cannot extend either.
  record["failurePolicy"]=2;
  auto inferred=record["inferred"].to<JsonArray>();
  auto inferredUntil=record["inferredUntil"].to<JsonArray>();
  const uint32_t period=packet["x"][2].is<uint32_t>()?packet["x"][2].as<uint32_t>():30;
  for(JsonObjectConst raw:packet["s"].as<JsonArrayConst>()){
    unsigned t=Water::tankFor(node,raw["i"])-1;
    unsigned slot=raw["i"].as<unsigned>()-1;
    int64_t until=estimateFull[node-1]?Water::failureFullUntil(raw["ok"].as<bool>(),calibration[t],record["at"],period):0;
    inferred[slot]=until>0;
    inferredUntil[slot]=until;
  }
  if(!commit(path,record)){Serial.println("QUEUE_WRITE_FAILED: packet NOT acknowledged");return false;}
  if(debug){savedSession[slot]=packet["j"];lastSavedDebug[slot]=millis();}
  const bool replace=victim<pathCount;
  paths[pathCount++]=path;++queueInserted;
  if(replace){
    unsigned before=pathCount;
    removePath(victim);
    if(pathCount<before)++queueEvicted;
  }
  latestUploads.received(node,path,millis());
  for(JsonObjectConst s:packet["s"].as<JsonArrayConst>()){
    Serial.printf("SAMPLE tank=%u ok=%d distance_mm=%u spread_mm=%u age_ms=%u\n",Water::tankFor(node,s["i"]),s["ok"].as<bool>(),s["d"].as<unsigned>(),s["r"].as<unsigned>(),s["a"].as<unsigned>());
  }
  Serial.printf("RECEIVED_DURABLE %s queued=%u RSSI=%.1f SNR=%.1f\n",key.c_str(),pathCount,rssi,snr);
  return true;
}
int upload(JsonDocument &body,const char *endpoint="/measurements"){
  Unified::Network net;
  if(!waterEnabled())return -1003;
  WiFiClientSecure tls;tls.setCACert(AMAZON_ROOT_CA);tls.setHandshakeTimeout(12);
  HTTPClient http;http.setConnectTimeout(10000);http.setTimeout(12000);
  if(!http.begin(tls,String(API_BASE)+endpoint))return -1000;
  if(body["kind"]=="debugSample"){
    char key[97]{};{Guard g;strlcpy(key,deviceKey,sizeof(key));}
    http.addHeader("authorization",String("Bearer ")+key);memset(key,0,sizeof(key));
  }
  http.addHeader("Content-Type","application/json");String data;serializeJson(body,data);
  if(body.overflowed() || data.length()!=measureJson(body))return -1002;
  int code=http.POST(data);
  // A generic 2xx is not enough: verify that this API explicitly accepted it.
  if(code>=200 && code<300){
    String response=http.getString();
    if(!Water::acceptedResponse(code,response.c_str(),response.length()))code=-1001;
  }
  if(code<200||code>=300)++uploadFailures;
  http.end();return code;
}
// Returns true on failure; live and historical work have independent backoffs.
bool processPath(const String &path){
  JsonDocument record;
  {
    Guard g;if(!fsReady || !pathCount)return false;
    unsigned index=0;while(index<pathCount&&paths[index]!=path)++index;
    if(index==pathCount)return false;
    if(!waterEnabled())return true;
    if(!load(path,record)){
      // A transient read or allocation failure must not delete a committed record.
      deferredUntil[index]=millis()+60000;
      Serial.println("QUEUE_READ_DEFERRED");return true;
    }
    if(!Water::validPacket(record["p"])){
      Serial.printf("QUEUE_CORRUPT removed=%s\n",path.c_str());removePath(index);return false;
    }
  }
  const int64_t now=time(nullptr);if(now<Water::MIN_EPOCH)return false;
  int64_t at=record["at"] | int64_t(0);
  if(!at){
    // A receive time can only be reconstructed while the same parent boot is alive.
    if(!Water::resolveReceiveEpoch(at,record["host"],parentBoot,record["mono"],esp_timer_get_time()/1000,now,at)){
      Guard g;for(unsigned i=0;i<pathCount;++i)if(paths[i]==path){Serial.println("DROP_UNKNOWN_TIME_AFTER_RESTART");removePath(i);break;}return false;
    }
    record["at"]=at;
    Guard g;if(!commit(path,record))return true;
  }
  if(!Water::acceptableTime(at,now)){
    Guard g;for(unsigned i=0;i<pathCount;++i)if(paths[i]==path){Serial.println("DROP_EXPIRED_OR_FUTURE_TIME");removePath(i);break;}return false;
  }
  unsigned mask=record["done"] | 0u;
  const unsigned node=record["p"]["n"];
  for(JsonObjectConst s:record["p"]["s"].as<JsonArrayConst>()){
    unsigned index=s["i"],bit=1u<<(index-1),tank=Water::tankFor(node,index);
    if(mask&bit)continue;
    bool inferred=(record["inferred"][index-1] | false) &&
      Water::failureFullActive(at,record["inferredUntil"][index-1].as<int64_t>(),now);
    if(!s["ok"].as<bool>() && !(inferred&&statusApiReady)){
      Serial.printf("SENSOR_FAULT node=%u sensor=%u tank=%u; no zero percent uploaded\n",node,index,tank);mask|=bit;
    }else{
      Water::Calibration cal;
      if(record["cal"].is<JsonArray>()){
        auto pts=record["cal"][index-1]["points"].as<JsonArrayConst>();cal.count=pts.size();
        if(pts.size()>8)cal.count=0;else for(unsigned j=0;j<pts.size();++j){cal.points[j].mm=pts[j]["mm"];cal.points[j].percent=pts[j]["percent"];}
      }else{Guard g;cal=calibration[tank-1];}
      auto level=inferred&&!s["ok"].as<bool>()?Water::LevelResult{Water::LevelKind::EstimatedFull,100}:Water::convertBounded(cal,s["d"].as<float>(),record["cal"][index-1]["minimumMm"] | 30u);
      if(!level.known()){
        // Raw sensor diagnostics still flow independently. Do not retain a poison
        // packet indefinitely when its frozen calibration cannot convert it.
        ++retiredUncalibrated;mask|=bit;record["done"]=mask;
        {Guard g;if(!commit(path,record))return true;}
        continue;
      }
      float percent=level.percent;
      const int64_t measured=at-(s["a"].as<uint32_t>()+999)/1000;
      if(!Water::acceptableTime(measured,now)){mask|=bit;Serial.println("DROP_EXPIRED_SAMPLE");}
      else {
        JsonDocument body;body["tankId"]="tank-"+String(tank);body["percent"]=percent;
        body["measuredAt"]=measured;body["source"]="sensor";
        body["measurementStatus"]=Water::levelName(level.kind);
        if(s["ok"].as<bool>())body["distanceMm"]=s["d"];
        if(level.kind==Water::LevelKind::EstimatedFull)body["inferredUntil"]=record["inferredUntil"][index-1];
        lastHttp=upload(body);
        Serial.printf("AWS_SAVE tank=%u HTTP=%d measuredAt=%lld\n",tank,lastHttp,(long long)measured);
        if(lastHttp<200 || lastHttp>=300)return true;
        mask|=bit;
      }
    }
    record["done"]=mask;
    {Guard g;if(!commit(path,record)){Serial.println("QUEUE_PROGRESS_WRITE_FAILED");return true;}}
  }
  const unsigned all=(1u<<Water::sensorCount(node))-1;
  if(mask==all){
    Guard g;String key=identity(record["p"]);String setting="done"+String(node);
    if(settings.putString(setting.c_str(),key)!=key.length())return true;
    lastDone[node-1]=key;
    for(unsigned i=0;i<pathCount;++i)if(paths[i]==path){removePath(i);break;}
  }else{
    // Keep the original raw record and its calibration snapshot. No repeated TLS
    // or tight scanning of uncalibrated/out-of-range historical measurements.
    Guard g;for(unsigned i=0;i<pathCount;++i)if(paths[i]==path){deferredUntil[i]=millis()+60000;break;}
  }
  return false;
}
String backgroundPath(unsigned &cursor,uint32_t now){
  Guard g;
  for(unsigned n=0;n<pathCount;++n){unsigned i=cursor++%pathCount;if(!latestUploads.contains(paths[i])&&int32_t(now-deferredUntil[i])>=0)return paths[i];}
  return "";
}
// Boot frames never enter the measurement queue or change child last-seen time.
bool acceptBootJournal(JsonDocument &packet){
  if(!packet["n"].is<unsigned>()||!Water::sensorCount(packet["n"])||!packet["j"].is<JsonArray>()||packet["j"].size()>4)return false;
  for(JsonArrayConst r:packet["j"].as<JsonArrayConst>())if(r.size()!=4||!r[0].is<uint32_t>()||!r[1].is<uint32_t>()||!r[2].is<unsigned>()||r[2].as<unsigned>()>20||!r[3].is<int64_t>())return false;
  unsigned node=packet["n"];Guard g;
  auto &doc=childBoots[node-1];
  // Ignore delayed reports from a previous boot counter.
  auto incoming=packet["j"].as<JsonArrayConst>();
  if(!incoming.size()||!packet["b"].is<uint32_t>()||!packet["q"].is<uint32_t>()||!packet["u"].is<uint64_t>()||packet["u"].as<uint64_t>()>9007199254740991ULL||!packet["p"].is<bool>())return false;
  if(incoming[incoming.size()-1][0].as<uint32_t>()!=packet["b"].as<uint32_t>())return false;
  uint32_t prior=0;for(JsonArrayConst row:incoming){if(row[1].as<uint32_t>()<=prior||row[3].as<int64_t>()<0)return false;prior=row[1];}
  uint32_t count=incoming[incoming.size()-1][1];
  if(doc["total"].is<uint32_t>()&&doc["total"].as<uint32_t>()>count)return false;
  JsonDocument next;next["total"]=count;next["persistent"]=packet["p"].as<bool>();
  auto out=next["entries"].to<JsonArray>();int64_t now=time(nullptr);
  for(JsonArrayConst row:incoming){auto e=out.add<JsonObject>();e["bootId"]=row[0];e["count"]=row[1];e["reason"]=row[2];
    int64_t at=row[3];
    // Retain a previously estimated timestamp rather than moving it on every heartbeat.
    if(!at)for(JsonObjectConst old:doc["entries"].as<JsonArrayConst>())if(old["bootId"].as<uint32_t>()==row[0].as<uint32_t>())at=old["at"]|int64_t(0);
    if(!at&&row[0].as<uint32_t>()==packet["b"].as<uint32_t>()&&now>=Water::MIN_EPOCH)at=now-int64_t(packet["u"].as<uint64_t>()/1000);
    e["at"]=at;e["timeQuality"]=at?"estimated":"unknown";
  }
  String value,old;serializeJson(next,value);serializeJson(doc,old);
  if(value!=old){String key="boots"+String(node);if(settings.putString(key.c_str(),value)!=value.length())return false;doc=next;}
  return true;
}
// Raw distances and diagnostics are uploaded independently of water calibration.
void uploadDiagnostics(){
  JsonDocument body;const int64_t nowMs=esp_timer_get_time()/1000;
  boots.resolve(parentBoot,time(nullptr),nowMs);
  body["bootJournalPersistent"]=boots.ok;
  auto bootEvents=body["bootEvents"].to<JsonArray>();
  for(unsigned i=0;i<boots.state.size;++i){const auto &b=boots.state.entries[i];auto x=bootEvents.add<JsonObject>();x["bootId"]=b.id;x["count"]=b.count;x["reason"]=b.reason;x["at"]=b.at;x["timeQuality"]=b.at?"estimated":"unknown";}
  body["gatewayId"]="gateway-01";body["bootId"]=parentBoot;body["seq"]=++diagnosticSequence;
  body["uptimeMs"]=nowMs;body["firmware"]="2.7.3-unified";body["wifiRssi"]=WiFi.RSSI();
  body["ntpSynced"]=time(nullptr)>=Water::MIN_EPOCH;body["freeHeap"]=ESP.getFreeHeap();
  body["minFreeHeap"]=ESP.getMinFreeHeap();body["lastHttp"]=lastHttp;
  body["telemetryHttp"]=lastTelemetryHttp;body["bootCount"]=bootCount;
  body["otaStatus"]="unified";body["otaBuild"]=COWLOG_BUILD;
  body["queueRemoved"]=queueRemoved;body["queueInserted"]=queueInserted;body["uploadFailures"]=uploadFailures;
  body["networkStackFreeBytes"]=uxTaskGetStackHighWaterMark(nullptr);body["resetReason"]=uint32_t(esp_reset_reason());
  body["queueEvicted"]=queueEvicted;body["retiredUncalibrated"]=retiredUncalibrated;
  {
    Guard g;body["maintDone"]=consumed;body["radioResetOk"]=radioResetOk;body["radioOk"]=radioReady.load();body["storageOk"]=fsReady;
    body["queueDepth"]=pathCount;body["queueCapacity"]=Water::MAX_QUEUE;
    JsonArray cal=body["calibration"].to<JsonArray>();
    for(unsigned i=0;i<3;++i){auto c=cal.add<JsonObject>();c["tankId"]="tank-"+String(i+1);c["ready"]=calibration[i].valid();c["revision"]=calibrationRevision[i];
      auto points=c["points"].to<JsonArray>();
      if(calibration[i].valid())for(unsigned j=0;j<calibration[i].count;++j){auto pt=points.add<JsonObject>();pt["mm"]=calibration[i].points[j].mm;pt["percent"]=calibration[i].points[j].percent;}
    }
    JsonArray children=body["children"].to<JsonArray>();
    for(unsigned i=0;i<2;++i){const auto &cache=childDiagnostics[i];if(cache.packet.isEmpty() || nowMs-cache.receivedMs>14LL*86400*1000)continue;
      JsonDocument packet;if(deserializeJson(packet,cache.packet))continue;
      auto c=children.add<JsonObject>();c["deviceId"]="water-0"+String(i+1);
      if(packet["c"].is<uint32_t>())c["configRevision"]=packet["c"];
      if(packet["w"].is<uint32_t>())c["awakeSec"]=packet["w"];
      if(packet["p"].is<unsigned>()){c["fastDebug"]=packet["j"].is<uint32_t>();c["estimateFull"]=estimateFull[i];c["txPowerDbm"]=packet["p"];c["maxPowerDbm"]=(packet["p"].as<int>()>10 || packet["h"]==1)?22:10;c["debugActive"]=packet["m"];}
      auto limits=c["minimumMm"].to<JsonArray>();
      for(unsigned k=1;k<=Water::sensorCount(i+1);++k)limits.add(minimumMm[Water::tankFor(i+1,k)-1]);
      c["bootId"]=packet["b"];c["seq"]=packet["q"];
      c["bootCount"]=childBoots[i]["total"];c["bootJournalPersistent"]=childBoots[i]["persistent"];c["bootEvents"]=childBoots[i]["entries"];
      c["seenAgeMs"]=nowMs-cache.receivedMs;c["rssi"]=cache.rssi;c["snr"]=cache.snr;
      JsonArrayConst x=packet["x"].as<JsonArrayConst>();
      if(x.size()==6 && x[0].is<uint32_t>() && x[1].is<uint32_t>() && x[2].is<unsigned>() && x[2].as<unsigned>()>=1 && x[2].as<unsigned>()<=86400 && x[3].is<int>() && (x[3]==0 || x[3]==1) && x[4].is<int>() && x[4].as<int>()>=-1 && x[4].as<int>()<=1 && x[5].is<unsigned>() && x[5].as<unsigned>()<=3){
        c["uptimeMs"]=uint64_t(x[0].as<uint32_t>())*1000;c["wakeCount"]=x[1];c["periodSec"]=x[2];
        c["sleepEnabled"]=x[3].as<int>()==0;
        if(x[4].as<int>()<0)c["lastAck"]=nullptr;else c["lastAck"]=x[4].as<int>()==1;
        c["retryCount"]=x[5];
        if(packet["f"].is<const char*>() && strlen(packet["f"])<=24)c["firmware"]=packet["f"];
      }
      auto sensors=c["sensors"].to<JsonArray>();
      for(JsonObjectConst raw:packet["s"].as<JsonArrayConst>()){
        auto sn=sensors.add<JsonObject>();unsigned sensor=raw["i"];
        sn["tankId"]="tank-"+String(Water::tankFor(i+1,sensor));sn["valid"]=raw["ok"];
        sn["distanceMm"]=raw["d"];
        if(raw["ok"].as<bool>()){sn["samples"]=raw["k"];sn["spreadMm"]=raw["r"];sn["ageMs"]=raw["a"];}
        if(packet["e"][sensor-1].is<uint32_t>())sn["checksumErrors"]=packet["e"][sensor-1];
        const auto &diag=rawDiagnostics[i][sensor-1];
        if(!diag.packet.isEmpty()&&nowMs>=diag.receivedMs&&nowMs-diag.receivedMs<=300000){
          JsonDocument dp;
          if(!deserializeJson(dp,diag.packet)&&dp["b"]==packet["b"]&&Water::validSensorDiagnostic(dp.as<JsonVariantConst>())){
            auto a=dp["z"].as<JsonArrayConst>();sn["sensorStatus"]=Water::diagnosticState(a[1]);
            sn["rawDistanceMm"]=a[2];sn["rawFrameAgeMs"]=a[3];sn["lastValidAgeMs"]=a[4];sn["serialByteAgeMs"]=a[5];
            sn["checksumErrors"]=a[6];sn["rangeErrors"]=a[7];sn["validFrames"]=a[8];sn["diagnosticMeasurementSeq"]=a[9];
            sn["diagnosticAgeMs"]=uint32_t(nowMs-diag.receivedMs);
            c["txAttempts"]=dp["c"][0];c["ackCycles"]=dp["c"][1];c["txCycles"]=dp["c"][2];
          }
        }
        if(raw["t"].is<unsigned>() && raw["t"].as<unsigned>()<=5){
          sn["sensorStatus"]=Water::diagnosticState(raw["t"]);
          sn["rawDistanceMm"]=raw["u"];sn["diagnosticMeasurementSeq"]=packet["q"];
          sn.remove("rawFrameAgeMs");
        }
        if(raw["ok"]==true && raw["d"].as<unsigned>()<minimumMm[Water::tankFor(i+1,sensor)-1]){
          sn["valid"]=false;sn["distanceMm"]=nullptr;sn["sensorStatus"]="below_range";
          if(sn["rawDistanceMm"].isNull())sn["rawDistanceMm"]=raw["d"];
        }
      }
    }
  }
  RadioDiagnostic rd;portENTER_CRITICAL(&radioMux);rd=radioDiagnostic;portEXIT_CRITICAL(&radioMux);
  body["radioBoosted"]=rd.boosted;body["radioLastError"]=rd.lastError;
  body["radioRxPackets"]=rd.rx;body["radioCrcErrors"]=rd.crc;body["radioReadErrors"]=rd.readErrors;body["radioInvalidPackets"]=rd.invalid;
  body["radioAckSent"]=rd.ackSent;body["radioAckErrors"]=rd.ackErrors;body["radioAckMaxMs"]=rd.ackMaxMs;body["radioLateAcks"]=rd.lateAcks;
  body["radioRecoveries"]=rd.recoveries;body["radioInitErrors"]=rd.initErrors;body["radioReceiveErrors"]=rd.receiveErrors;body["radioBusyFaults"]=rd.busyFaults;
  lastTelemetryHttp=upload(body,"/telemetry");
  if(lastTelemetryHttp==201)lastTelemetryOkAt=millis();
  Serial.printf("AWS_DIAGNOSTICS HTTP=%d seq=%lu\n",lastTelemetryHttp,(unsigned long)diagnosticSequence);
}
void pollCalibration(){
  char key[97]{};{Guard g;strlcpy(key,deviceKey,sizeof(key));}
  if(!key[0])return;
  Unified::Network net;
  if(!waterEnabled())return;
  WiFiClientSecure tls;tls.setCACert(AMAZON_ROOT_CA);tls.setHandshakeTimeout(12);
  HTTPClient http;http.setConnectTimeout(10000);http.setTimeout(12000);
  if(!http.begin(tls,String(API_BASE)+"/device/calibration"))return;
  http.addHeader("authorization",String("Bearer ")+key);
  int code=http.GET();String text=code==200?http.getString():"";http.end();
  if(code!=200){Serial.printf("CAL_FETCH HTTP=%d\n",code);memset(key,0,sizeof(key));return;}
  JsonDocument response;
  if(text.length()>8192||deserializeJson(response,text)||!response["calibrations"].is<JsonArray>()){memset(key,0,sizeof(key));return;}
  statusApiReady=response["capabilities"]["measurementStatusV1"] | false;
  for(JsonObjectConst item:response["calibrations"].as<JsonArrayConst>()){
    const char *id=item["tankId"]|"",*rev=item["revision"]|"";
    if(strlen(id)!=6||strncmp(id,"tank-",5)||id[5]<'1'||id[5]>'3'||strlen(rev)!=32)continue;
    unsigned i=id[5]-'1';RemoteCalibration next;strlcpy(next.revision,rev,sizeof(next.revision));
    auto pts=item["points"].as<JsonArrayConst>();if(pts.size()<2||pts.size()>8)continue;next.value.count=pts.size();
    for(unsigned j=0;j<pts.size();++j){next.value.points[j].mm=pts[j]["mm"].as<float>();next.value.points[j].percent=pts[j]["percent"].as<float>();}
    if(!next.value.valid())continue;
    bool stored=false;
    {Guard g;
      if(!strcmp(calibrationRevision[i],rev))stored=true;
      else{String name="rcal"+String(i+1);
        if(settings.putBytes(name.c_str(),&next,sizeof(next))==sizeof(next)){
          calibration[i]=next.value;strlcpy(calibrationRevision[i],rev,sizeof(calibrationRevision[i]));stored=true;
          Serial.printf("CAL_APPLIED tank=%u revision=%s\n",i+1,rev);
        }
      }
    }
    if(!stored||item["status"]=="applied")continue;
    WiFiClientSecure ackTls;ackTls.setCACert(AMAZON_ROOT_CA);ackTls.setHandshakeTimeout(12);
    HTTPClient ack;ack.setConnectTimeout(10000);ack.setTimeout(12000);
    if(ack.begin(ackTls,String(API_BASE)+"/device/calibration")){
      ack.addHeader("authorization",String("Bearer ")+key);ack.addHeader("Content-Type","application/json");
      JsonDocument body;body["tankId"]=id;body["revision"]=rev;String encoded;serializeJson(body,encoded);
      if(!waterEnabled())return;
      int result=ack.POST(encoded);Serial.printf("CAL_ACK tank=%u HTTP=%d\n",i+1,result);
      if(result>=400){Serial.printf("CAL_ACK_REQUEST %s\n",encoded.c_str());Serial.printf("CAL_ACK_REPLY %s\n",ack.getString().c_str());}
      ack.end();
    }
  }
  memset(key,0,sizeof(key));
}
void pollRuntime(){
  char key[97]{};{Guard g;strlcpy(key,deviceKey,sizeof(key));}if(!key[0])return;
  Unified::Network net;
  if(!waterEnabled())return;
  WiFiClientSecure tls;tls.setCACert(AMAZON_ROOT_CA);tls.setHandshakeTimeout(12);
  HTTPClient http;http.setConnectTimeout(10000);http.setTimeout(12000);
  if(!http.begin(tls,String(API_BASE)+"/device/runtime"))return;
  http.addHeader("authorization",String("Bearer ")+key);memset(key,0,sizeof(key));
  int result=http.GET();String raw=result==200?http.getString():"";http.end();
  JsonDocument response;if(result!=200 || raw.length()>4096 || deserializeJson(response,raw) || !response["settings"].is<JsonArray>())return;
  JsonObjectConst op=response["maintenance"].as<JsonObjectConst>();
  if(op["issued"].is<uint32_t>() && op["boot"].is<uint32_t>() &&
     (op["action"]=="reboot" || op["action"]=="radio")){
    Maintenance::Command cmd{op["issued"].as<uint32_t>(),op["boot"].as<uint32_t>(),op["action"]=="reboot"};
    Guard g;
    if(cmd.allowed(parentBoot,consumed,time(nullptr)))pending=cmd;
  }
  for(JsonObjectConst row:response["settings"].as<JsonArrayConst>()){
    const char *id=row["deviceId"]|"";unsigned n=!strcmp(id,"water-01")?1:!strcmp(id,"water-02")?2:0;
    if(!n || !row["revision"].is<uint32_t>() || !row["periodSec"].is<uint32_t>() || !row["awakeSec"].is<uint32_t>() || !row["sleepEnabled"].is<bool>())continue;
    Water::RuntimeConfig next;next.revision=row["revision"];next.periodSec=row["periodSec"];next.awakeSec=row["awakeSec"];next.sleep=row["sleepEnabled"];
    Guard g;
    if(!next.valid() || next.revision<desiredRuntime[n-1].revision)continue;
    for(unsigned i=0;i<Water::sensorCount(n);++i){
      unsigned t=Water::tankFor(n,i+1)-1;
      unsigned value=row["minimumMm"][i] | 30u;
      if(value>=1 && value<=4500 && value!=minimumMm[t]){
        String key="minMm"+String(t+1);
        if(settings.putUShort(key.c_str(),value)==sizeof(uint16_t))minimumMm[t]=value;
      }
    }
    if(!row["txPowerDbm"].isNull() && !row["txPowerDbm"].is<int>())continue;
    int power=row["txPowerDbm"]|int(Unified::MaxPower);
    if(!Unified::validPower(power))continue;
    bool full=row["estimateFull"]|false;
    if(full!=estimateFull[n-1]){
      String name="full"+String(n);
      if(settings.putBool(name.c_str(),full))estimateFull[n-1]=full;
    }
    if(power!=desiredPower[n-1]){
      String name="power"+String(n);
      if(settings.putUChar(name.c_str(),power))desiredPower[n-1]=power;
    }
    debugDeadline[n-1]=row["debugWaitUntil"]|int64_t(0);
    debugIds[n-1]=row["debugId"]|0u;debugSeconds[n-1]=row["debugSeconds"]|0u;
    if(Water::newerConfig(next,desiredRuntime[n-1])){String name="runtime"+String(n);if(settings.putBytes(name.c_str(),&next,sizeof(next))==sizeof(next))desiredRuntime[n-1]=next;}
  }
}
String runtimeAck(unsigned n,uint32_t boot,uint32_t seq,bool maintenance,uint32_t applied,JsonVariantConst packet){
  char plain[64];Water::makeAck(plain,sizeof(plain),n,boot,seq);
  Water::RuntimeConfig c;unsigned power,duration;uint32_t id;int64_t until;
  {Guard g;c=desiredRuntime[n-1];power=desiredPower[n-1];until=debugDeadline[n-1];id=debugIds[n-1];duration=debugSeconds[n-1];}
  if(maintenance && applied==c.revision){
    // Old 2.7.2 nodes reject the entire maintenance ACK above 10 dBm.
    power=Unified::commandPower(power,packet["p"].as<int>(),packet["h"]==1);
    int64_t now=time(nullptr);
    char body[112],mac[33];
    if(packet["j"].is<uint32_t>()){
      bool pending=now>=Water::MIN_EPOCH && now<until;
      bool running=id && packet["j"]==id && packet["m"]==true;
      unsigned seconds=(pending || running) && duration<=900?duration:0;
      const auto requested=running?std::min(seconds,packet["l"].as<unsigned>()):seconds;
      if(!debugLease.allow((1ULL<<48)+n,requested,millis()) && seconds) return plain;
      snprintf(body,sizeof(body),"%s|M:%u:%lu:%u",plain,power,(unsigned long)id,seconds);
    }else snprintf(body,sizeof(body),"%s|M:%u:0",plain,power);
    runtimeMac(RUNTIME_KEYS[n-1],body,mac);return String(body)+"|"+mac;
  }
  if(!c.revision || !c.valid())return plain;
  char body[160],mac[33];snprintf(body,sizeof(body),"%s|C:%lu:%lu:%u:%lu",plain,(unsigned long)c.revision,(unsigned long)c.periodSec,c.sleep?1:0,(unsigned long)c.awakeSec);
  runtimeMac(RUNTIME_KEYS[n-1],body,mac);return String(body)+"|"+mac;
}
// Coalesce short-lived live samples instead of queuing stale debug frames.
void publishDebug(){
  static uint32_t boot[2]{},seq[2]{},lastSession[2]{};
  static bool active[2]{};
  for(unsigned i=0;i<2;++i){
    String text;int64_t received;
    {Guard g;text=childDiagnostics[i].packet;received=childDiagnostics[i].receivedMs;}
    JsonDocument p;if(text.isEmpty() || deserializeJson(p,text) || !p["j"].is<uint32_t>())continue;
    uint32_t session=p["j"],b=p["b"],q=p["q"];
    if(!session || (b==boot[i] && q==seq[i]))continue;
    bool running=p["m"]==true;
    if(!running && !active[i] && session==lastSession[i])continue;
    int64_t age=(esp_timer_get_time()/1000-received)/1000;
    if(age<0 || age>60)continue;
    JsonDocument body;body["kind"]="debugSample";body["node"]=i+1;body["session"]=session;
    body["at"]=time(nullptr)-age;body["boot"]=b;body["seq"]=q;body["left"]=p["l"];body["s"]=p["s"];
    for(JsonObject sensor:body["s"].as<JsonArray>()){
      const unsigned tank=Water::tankFor(i+1,sensor["i"]);
      if(tank && sensor["ok"]==true){
        Guard g;auto value=Water::convertBounded(calibration[tank-1],sensor["d"].as<float>(),minimumMm[tank-1]);
        if(value.known())sensor["pct"]=value.percent;
        else if(sensor["d"].as<unsigned>()<minimumMm[tank-1])sensor["t"]=1;
      }
    }
    if(upload(body,"/telemetry")==201){boot[i]=b;seq[i]=q;active[i]=running;lastSession[i]=session;}
  }
}
void networkWorker(void*){
  uint32_t applied=UINT32_MAX,lastConnect=0,nextArchiveTry=0,lastDiagnosticAt=0,lastCalPoll=0;bool calPolled=false;bool diagnosticSent=false;unsigned failures=0,cursor=0;uint32_t lastDebug=0,lastRuntime=0;
  WiFi.persistent(false);WiFi.mode(WIFI_STA);WiFi.setAutoReconnect(true);
  configTime(0,0,"time.cloudflare.com","pool.ntp.org");
  for(;;){
    char ssid[33]{},password[65]{};uint32_t revision;
    {Guard g;revision=wifiRevision;strlcpy(ssid,wifiSsid,sizeof(ssid));strlcpy(password,wifiPassword,sizeof(password));}
    const uint32_t ms=millis();
    if(applied!=revision || (ssid[0] && WiFi.status()!=WL_CONNECTED && uint32_t(ms-lastConnect)>=30000)){
      if(applied!=revision)WiFi.disconnect(false,false);
      applied=revision;lastConnect=ms;
      if(ssid[0]){WiFi.begin(ssid,password);Serial.println("WIFI_CONNECTING (credentials hidden)");}
    }
    memset(password,0,sizeof(password));
    if(!waterEnabled()){vTaskDelay(pdMS_TO_TICKS(500));continue;}
    if(WiFi.status()==WL_CONNECTED && time(nullptr)>=Water::MIN_EPOCH){
      bool hasRequest=false;
      {Guard g;const int64_t now=time(nullptr);
        for(unsigned i=0;i<2;++i)if(debugSeconds[i] && now<debugDeadline[i]+900)hasRequest=true;
      }
      if(!lastRuntime || ms-lastRuntime>=(hasRequest?5000u:30000u)){lastRuntime=ms;pollRuntime();}
      if(ms-lastDebug>=1800){lastDebug=ms;publishDebug();}
      unsigned node=0;uint32_t generation=0;String path;
      bool live;{Guard g;live=latestUploads.next(millis(),node,path,generation);}
      if(live){
        {Guard g;processingPath=path;}
        bool failed=processPath(path);
        {Guard g;processingPath="";latestUploads.finished(node,generation,failed,millis());}
        vTaskDelay(pdMS_TO_TICKS(20));
      }
    }
    if(WiFi.status()==WL_CONNECTED && time(nullptr)>=Water::MIN_EPOCH && (!calPolled || uint32_t(ms-lastCalPoll)>=30000)){pollCalibration();lastCalPoll=millis();calPolled=true;}
    if(WiFi.status()==WL_CONNECTED && time(nullptr)>=Water::MIN_EPOCH && (!diagnosticSent || uint32_t(ms-lastDiagnosticAt)>=60000)){
      uploadDiagnostics();lastDiagnosticAt=millis();diagnosticSent=true;
    }
    if(WiFi.status()==WL_CONNECTED && time(nullptr)>=Water::MIN_EPOCH && int32_t(millis()-nextArchiveTry)>=0){
      String path=backgroundPath(cursor,millis());
      {Guard g;processingPath=path;}
      bool failed=path.length()&&processPath(path);
      {Guard g;processingPath="";}
      if(failed){nextArchiveTry=millis()+Water::retryDelay(failures++)+esp_random()%1000;}
      else{failures=0;nextArchiveTry=millis()+200;}
    }
    vTaskDelay(pdMS_TO_TICKS(100));
  }
}
void command(){
  if(usbOverflow){Serial.println("USB_LINE_TOO_LONG");}
  else if(usbLine=="SETTINGS")CowlogLoRa::printSettings();
  else if(usbLine=="STATUS"){
    Serial.printf("UNIFIED build=%d collar_storage=%d pending=%u rx=%u ack=%u errors=%u free=%u\n",
      COWLOG_BUILD,int(storageReady.load()),pendingUploads.load(),collarReceived,collarAcks,collarErrors,ESP.getFreeHeap());
    Serial.printf("WATER key=%d enabled=%d revision=%u\n",int(WaterSwitch::registered.load()),int(waterEnabled()),unsigned(WaterSwitch::revision.load()));
    Guard g;Serial.printf("STATUS v2 node=parent radio=%d wifi=%d clock=%d storage=%d queue=%u http=%d telemetry_http=%d\n",int(radioReady.load()),WiFi.status(),time(nullptr)>=Water::MIN_EPOCH,fsReady,pathCount,lastHttp,lastTelemetryHttp);
    for(unsigned i=0;i<3;++i)Serial.printf("tank-%u calibration=%s\n",i+1,calibration[i].valid()?"ready":"missing");
  }else if(usbLine.startsWith("DEVICE_KEY ")){
    String key=usbLine.substring(11);bool valid=key.length()>=32&&key.length()<=96;
    for(unsigned i=0;i<key.length();++i)if(!isalnum(key[i])&&key[i]!='_'&&key[i]!='-')valid=false;
    if(valid){
      Guard g;
      if(waterEnabled())Serial.println("DEVICE_KEY_BUSY");
      else if(settings.putString("switchedKey",key)==key.length() && settings.getString("switchedKey","")==key){
        strlcpy(deviceKey,key.c_str(),sizeof(deviceKey));
        WaterSwitch::registered=true;
        Serial.println("DEVICE_KEY_SAVED");
      }else Serial.println("DEVICE_KEY_SAVE_FAILED");
    }
    else Serial.println("DEVICE_KEY_INVALID");
    for(unsigned i=0;i<key.length();++i)key.setCharAt(i,0);
    for(unsigned i=0;i<usbLine.length();++i)usbLine.setCharAt(i,0);
  }else if(usbLine=="INIT_STORAGE"){
    Guard g;
    if(fsReady)Serial.println("STORAGE_ALREADY_MOUNTED: format refused");
    else {fsReady=Unified::mountWater();if(fsReady)scanStorage();Serial.printf("STORAGE_INIT %s\n",fsReady?"OK":"FAILED");}
  }else if(usbLine.startsWith("WIFI ")){
    JsonDocument doc;bool ok=!deserializeJson(doc,usbLine.c_str()+5);
    const char *ssid=doc["ssid"] | "",*password=doc["password"] | "";
    if(!ok || !doc["ssid"].is<const char*>() || !doc["password"].is<const char*>() || !strlen(ssid) || strlen(ssid)>32 || strlen(password)>64)Serial.println("WIFI_CONFIG_INVALID");
    else {
      // Store both fields atomically as one NVS blob, never include them in logs.
      char blob[98]{};strlcpy(blob,ssid,33);strlcpy(blob+33,password,65);
      Guard g;
      if(settings.putBytes("wifi",blob,sizeof(blob))==sizeof(blob)){
        strlcpy(wifiSsid,ssid,sizeof(wifiSsid));strlcpy(wifiPassword,password,sizeof(wifiPassword));++wifiRevision;Serial.println("WIFI_SAVED");
      }else Serial.println("WIFI_SAVE_FAILED");
      memset(blob,0,sizeof(blob));
    }
  }else if(usbLine.startsWith("CAL ")){
    JsonDocument doc;bool ok=!deserializeJson(doc,usbLine.c_str()+4);
    unsigned tank=doc["tank"] | 0u;Water::Calibration cal;
    if(doc["points"].is<JsonArray>()){
      JsonArray a=doc["points"].as<JsonArray>();cal.count=a.size();
      if(a.size()>8)ok=false;
      for(unsigned i=0;ok && i<a.size();++i){
        if(!a[i]["mm"].is<float>() || !a[i]["percent"].is<float>()){ok=false;break;}
        cal.points[i]={a[i]["mm"].as<float>(),a[i]["percent"].as<float>()};
      }
    }else ok=false;
    // Two-point linear conversion must be explicitly selected by the operator.
    if(cal.count==2 && !(doc["linearConfirmed"] | false))ok=false;
    if(!ok || tank<1 || tank>3 || !cal.valid())Serial.println("CAL_INVALID: ordered full-to-empty points; confirm linear geometry for two points");
    else {
      Guard g;String key="cal"+String(tank);
      if(settings.putBytes(key.c_str(),&cal,sizeof(cal))==sizeof(cal)){calibration[tank-1]=cal;Serial.printf("CAL_SAVED tank-%u points=%u\n",tank,cal.count);}
      else Serial.println("CAL_SAVE_FAILED");
    }
  }else if(!usbLine.isEmpty())Serial.println("Commands: STATUS / WIFI JSON / CAL JSON / INIT_STORAGE");
  for(size_t i=0;i<usbLine.length();++i)usbLine.setCharAt(i,0);
  usbLine="";usbOverflow=false;
}
void setup(){
  Serial.begin(115200);Serial.setTxTimeoutMs(20);Serial.setRxBufferSize(1024);delay(300);
  BootGuard::begin();
  Unified::tlsGate=xSemaphoreCreateMutex();
  if(!Unified::tlsGate){Serial.println("TLS_GATE_FAILED");delay(10000);ESP.restart();}
  Serial.println("UNIFIED-S3:WATER-COW:V1");
  parentBoot=esp_random();lock=xSemaphoreCreateMutex();
  if(!lock){Serial.println("FATAL_MUTEX");delay(60000);ESP.restart();}
  if(!settings.begin("mizulog",false)){Serial.println("FATAL_NVS");
delay(60000);ESP.restart();}
  for(unsigned n=1;n<=2;++n){String name="runtime"+String(n);Water::RuntimeConfig c;if(settings.getBytesLength(name.c_str())==sizeof(c) && settings.getBytes(name.c_str(),&c,sizeof(c))==sizeof(c) && c.valid())desiredRuntime[n-1]=c;}
  for(unsigned i=0;i<2;++i){
    String name="full"+String(i+1);estimateFull[i]=settings.getBool(name.c_str(),false);
    name="power"+String(i+1);desiredPower[i]=Unified::restoredPower(settings.getUChar(name.c_str(),Unified::MaxPower));
  }
  boots.begin("parent-boots");
  // Continue the pre-existing parent counter when migrating firmware.
  if(!boots.state.total)boots.state.total=settings.getUInt("boots",0);
  consumed=settings.getUInt("maintDone",0);
  boots.start(parentBoot);bootCount=boots.state.total;
  for(unsigned i=0;i<2;++i){String key="boots"+String(i+1);String saved=settings.getString(key.c_str(),"{}");deserializeJson(childBoots[i],saved);}
  char blob[98]{};
  if(settings.getBytesLength("wifi")==sizeof(blob) && settings.getBytes("wifi",blob,sizeof(blob))==sizeof(blob)){
    blob[32]=0;blob[97]=0;strlcpy(wifiSsid,blob,sizeof(wifiSsid));strlcpy(wifiPassword,blob+33,sizeof(wifiPassword));
  }else{
    strlcpy(wifiSsid,COWLOG_SSID,sizeof(wifiSsid));
    strlcpy(wifiPassword,COWLOG_PASSWORD,sizeof(wifiPassword));
  }
  memset(blob,0,sizeof(blob));
  for(unsigned i=0;i<3;++i){String minKey="minMm"+String(i+1);minimumMm[i]=settings.getUShort(minKey.c_str(),30);String key="cal"+String(i+1);if(settings.getBytesLength(key.c_str())==sizeof(Water::Calibration))settings.getBytes(key.c_str(),&calibration[i],sizeof(Water::Calibration));}
  for(unsigned i=0;i<3;++i){String key="rcal"+String(i+1);RemoteCalibration saved;
    if(settings.getBytesLength(key.c_str())==sizeof(saved)&&settings.getBytes(key.c_str(),&saved,sizeof(saved))==sizeof(saved)&&saved.magic==0x43414c31&&saved.value.valid()){
      saved.revision[32]=0;calibration[i]=saved.value;strlcpy(calibrationRevision[i],saved.revision,sizeof(calibrationRevision[i]));
    }
  }
  String savedKey=settings.getString("switchedKey","");strlcpy(deviceKey,savedKey.c_str(),sizeof(deviceKey));
  WaterSwitch::registered=savedKey.length()>=32 && savedKey.length()<=96;
  for(unsigned i=0;i<savedKey.length();++i)savedKey.setCharAt(i,0);
  for(unsigned i=0;i<2;++i){String key="done"+String(i+1);lastDone[i]=settings.getString(key.c_str(),"");}
  BootGuard::mark(BootGuard::Storage);
  gatewayBoot=parentBoot;
  fsReady=Unified::mountWater();if(fsReady)scanStorage();
  Serial.printf("Mizulog unified storage=%d queued=%u; if unavailable check partition table\n",fsReady,pathCount);
  BootGuard::mark(BootGuard::Radio);
  startUploads();
  beginRadio(false);
  TaskHandle_t task=nullptr;
  bool waterTask=xTaskCreatePinnedToCore(networkWorker,"water-network",24576,nullptr,1,&task,0)==pdPASS;
  bool syncTask=xTaskCreate(IntervalCache::task,"interval_sync",12288,nullptr,1,nullptr)==pdPASS;
  bool updateTask=xTaskCreate(otaWorker,"ota",16384,nullptr,1,nullptr)==pdPASS;
  bool tasks=waterTask && syncTask && updateTask;
  CowlogOta::confirm(tasks && radioReady && storageReady && fsReady);
  if(!tasks){Serial.println("NETWORK_TASK_FAILED");delay(30000);ESP.restart();}
  BootGuard::mark(BootGuard::Running);
}
// Run on the radio owner only. Never interrupt OTA or an active HTTPS transfer.
void runMaintenance(){
  if(receivedFlag || millis()<60000 || !waterEnabled())return;
  {
    Guard g;
    if(!pending.issued)return;
  }
  if(xSemaphoreTake(Unified::tlsGate,0)!=pdTRUE)return;
  bool run=false,reboot=false;
  {
    Guard g;
    if(!receivedFlag && !otaReady && pending.allowed(parentBoot,consumed,time(nullptr))){
      if(settings.putUInt("maintDone",pending.issued)==sizeof(uint32_t)){
        consumed=pending.issued;
        reboot=pending.reboot;
        radioResetOk=false;
        run=true;
      }
    }
    if(run || !pending.allowed(parentBoot,consumed,time(nullptr)))pending={};
  }
  if(run && reboot)ESP.restart();
  if(run){
    beginRadio(true);
    Guard g;radioResetOk=radioReady.load();
  }
  xSemaphoreGive(Unified::tlsGate);
}
void loop(){
  static bool healthy=false;
  static uint32_t retryStorage=0;
  if(!storageReady && millis()-retryStorage>=60000){retryStorage=millis();startUploads();}
  if(!healthy && radioReady && storageReady && fsReady && millis()>60000){BootGuard::healthy();healthy=true;}
  if(otaReady && !receivedFlag) ESP.restart();
  runMaintenance();
  for(unsigned budget=64;budget && Serial.available();--budget){
    char c=Serial.read();if(c=='\n')command();else if(c!='\r' && !usbOverflow){
      if(usbLine.length()<768)usbLine+=c;else{for(size_t i=0;i<usbLine.length();++i)usbLine.setCharAt(i,0);usbLine="";usbOverflow=true;}
    }
  }
  static uint32_t retryAt=0;
  if(!radioReady){
    if(uint32_t(millis()-retryAt)>=10000){
      retryAt=millis();beginRadio(true);
    }
    delay(5);return;
  }
  if(!receivedFlag){
    if(radioFault.busyStuck(digitalRead(CowlogLoRa::BUSY_PIN)==HIGH,millis())){
      radioStats([](RadioDiagnostic &d){++d.busyFaults;d.lastError=-1000;});radioReady=false;
    }
    delay(2);return;
  }
  const uint32_t packetAt=receivedAt;receivedFlag=false;
  uint8_t bytes[256]{};
  size_t length=radio.getPacketLength();
  if(!length || length>255){listen();return;}
  int result=radio.readData(bytes,length);
  const bool crc=result==RADIOLIB_ERR_CRC_MISMATCH;
  const bool recover=radioFault.readResult(result==RADIOLIB_ERR_NONE,crc);
  if(result!=RADIOLIB_ERR_NONE){
    radioStats([&](RadioDiagnostic &d){if(crc)++d.crc;else ++d.readErrors;d.lastError=result;});
    if(recover)radioReady=false;else listen();return;
  }
  switch(Unified::route(bytes,length)){
    case Unified::Route::Collar:
      handleCollar(bytes,length,packetAt,radio.getRSSI(),radio.getSNR());
      return;
    case Unified::Route::Drop:
      radioStats([](RadioDiagnostic &d){++d.invalid;});listen();return;
    case Unified::Route::Water: break;
  }
  radioStats([](RadioDiagnostic &d){++d.rx;});
  JsonDocument packet;
  if(deserializeJson(packet,reinterpret_cast<const char*>(bytes),length) ||
     !packet["n"].is<unsigned>() || !Water::sensorCount(packet["n"]) ||
     !packet["b"].is<uint32_t>() || !packet["q"].is<uint32_t>()){
    radioStats([](RadioDiagnostic &d){++d.invalid;});listen();return;
  }
  if(!waterEnabled() || !fsReady){Serial.println("WATER_NOT_PROVISIONED");listen();return;}
  if(packet["t"]=="diag"){cacheRawDiagnostic(packet);listen();return;}
  if(packet["v"]==Water::VERSION && packet["t"]=="boot"){
    if(acceptBootJournal(packet)){char ack[64];Water::makeAck(ack,sizeof(ack),packet["n"],packet["b"],packet["q"]);sendAck(String("BOOT ")+ack,packetAt);}
    listen();return;
  }
  if(packet["j"].is<uint32_t>() && packet["l"].is<unsigned>())packet["m"]=packet["l"].as<unsigned>()>0;
  if((!packet["p"].isNull() && (!packet["p"].is<int>() || !Unified::validPower(packet["p"].as<int>()))) || !Water::validPacket(packet.as<JsonVariantConst>())){Serial.println("RX_INVALID");radioStats([](RadioDiagnostic &d){++d.invalid;});listen();return;}
  if(acceptPacket(packet,radio.getRSSI(),radio.getSNR())){
    char ack[64];Water::makeAck(ack,sizeof(ack),packet["n"],packet["b"],packet["q"]);
    String response=packet["c"].is<uint32_t>()?runtimeAck(packet["n"],packet["b"],packet["q"],packet["p"].is<unsigned>(),packet["c"],packet.as<JsonVariantConst>()):String(ack);sendAck(response,packetAt);
  }
  listen();
}
