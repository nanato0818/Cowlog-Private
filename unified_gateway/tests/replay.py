"""Compile actual post-IRQ dispatch and ACK paths with in-memory flash/radio doubles."""
import tempfile,subprocess
from pathlib import Path
main=Path('src/main.cpp').read_text()
link=Path('cow/telemetry_link.h').read_text()
collar=Path('cow/parent/src/collar.h').read_text()
upload=Path('cow/parent/src/cloud_upload.h').read_text()
cpp=r'''
#include "route.h"
#include "power.h"
#include "lease.h"
#include "water_protocol.h"
#include "radio_health.h"
#include "debug_session.h"
#include <cassert>
#include <ctime>
#include <string>
#include <algorithm>
using String=std::string;
int RADIOLIB_ERR_NONE=0,RADIOLIB_LORA_DETECTED=2;
bool cowStore=true,waterStore=true,clear=true,fsReady=true,signOK=true;
char deviceKey[2]="k";bool waterEnabled(){return deviceKey[0]!=0;}
unsigned cowWrites=0,waterWrites=0,rx=0,bootWrites=0,diag=0;
uint32_t gatewayBoot=42;
std::string ack;
struct FakeRadio{
 float getRSSI(){return -90;}
 float getSNR(){return 2;}
 int transmit(uint8_t* bytes,size_t n){ack.assign((char*)bytes,n);return 0;}
}radio;
struct Log {void println(const char*){} void printf(const char*,...){} }Serial;
uint32_t millis(){return 333;}
int64_t esp_timer_get_time(){return 1000000;}
void delay(unsigned){}
void listen(){rx++;}
struct RadioDiagnostic{unsigned rx=0,invalid=0;}rd;
template<class F>void radioStats(F f){f(rd);}
void sendAck(String a,uint32_t){ack=a;}
void cacheRawDiagnostic(JsonDocument&){diag++;}
bool acceptBootJournal(JsonDocument&){bootWrites++;return waterStore;}
bool acceptPacket(JsonDocument&,float,float){waterWrites++;return waterStore;}
String runtimeAck(unsigned,uint32_t,uint32_t,bool,uint32_t,JsonVariantConst){return "settings";}
Unified::DebugLease debugLease;
'''
cpp+=link[link.index('namespace CowlogLink'):link.index('// Bind the command')]
cpp+='''bool channelClear(FakeRadio&){return clear;}
bool signReply(const uint8_t*,const ConfigReply&,uint8_t*){return signOK;}
}
'''
cpp+=link[link.index('namespace CowlogLink',link.index('inline bool channelClear')):]
cpp+=upload[upload.index('struct GatewayRecord'):upload.index('static FlashFifo')]
cpp+='''
bool enqueueUpload(const GatewayRecord&){++cowWrites;return cowStore;}
namespace IntervalCache {
 CowlogLink::Setting lookup(uint64_t){return {};}
 CowlogLink::Setting debugFor(uint64_t){return {};}
 bool reserved(uint64_t){return false;}
}
namespace LinkMonitor {
 void observe(uint64_t,CowlogLink::PreviousTx,time_t){}
 void debug(uint64_t,uint32_t,CowlogLink::Sample,time_t,float,float,bool,uint16_t){}
}
'''
cpp+=collar[collar.index('static_assert'):]
cpp+='void dispatch(const uint8_t *bytes,size_t length){ack.clear();uint32_t packetAt=millis();\n'
cpp+=main[main.index('  switch(Unified::route'):]
cpp+=r'''
void send(std::string s){dispatch((const uint8_t*)s.data(),s.size());}
int main(){
 const char *a=R"({"v":1,"n":1,"b":351,"q":1,"p":22,"s":[{"i":1,"ok":false,"d":null},{"i":2,"ok":false,"d":null}]})";
 const char *b=R"({"v":1,"n":2,"b":352,"q":2,"p":10,"s":[{"i":1,"ok":true,"d":12,"a":50,"k":3,"r":1}]})";
 CowlogLink::DiagnosticReport c{};
 auto &p=c.stored.frame.report.sample;
 p.kind=0xd6;p.intervalSeconds=60;p.mac[0]=1;p.boot=351;c.stored.frame.firmware=9;
 auto cow=[&]{dispatch((uint8_t*)&c,sizeof c);};
 for(unsigned i=1;i<=5000;i++){
  p.sequence=i;
  send(a);assert(ack=="A:1:351:1");
  cow();assert(ack.size()==27 && uint8_t(ack[0])==0xd7);
  send(b);assert(ack=="A:2:352:2");
 }
 assert(rx==15000 && cowWrites==5000 && waterWrites==10000);
 cowStore=false;cow();assert(ack.empty());send(b);assert(!ack.empty());
 waterStore=false;cowStore=true;send(a);assert(ack.empty());cow();assert(!ack.empty());
 waterStore=true;deviceKey[0]=0;send(a);assert(ack.empty());cow();assert(!ack.empty());
 deviceKey[0]='k';signOK=false;cow();assert(ack.empty());
 signOK=true;clear=false;cow();assert(ack.empty());clear=true;
 unsigned before=cowWrites;p.kind=0xd8;cow();assert(!ack.empty()&&cowWrites==before);
 p.kind=0xd6;p.satellites=8;c.stored.frame.firmware=10;
 CowlogLink::attachQuality(c.stored.frame,145);
 assert(p.kind==0xd9 && CowlogLink::hdopOf(c.stored.frame)==145);
 assert(CowlogLink::buildOf(c.stored.frame)==10);
 cow();assert(!ack.empty()&&cowWrites==before+1);before=cowWrites;
 p.kind=0xda;cow();assert(!ack.empty()&&cowWrites==before);
 p.satellites=3;assert(!CowlogLink::hdopOf(c.stored.frame));
 p.kind=0xd6;p.intervalSeconds=0;cow();assert(ack.empty()&&cowWrites==before);
 send("{}{}");assert(ack.empty());
 send(R"({"v":1,"n":2,"b":1,"q":1,"t":"diag"})");assert(diag==1&&ack.empty());
 send(R"({"v":1,"n":2,"b":1,"q":2,"t":"boot"})");assert(bootWrites==1&&ack=="BOOT A:2:1:2");
}
'''
with tempfile.TemporaryDirectory() as tmp:
 t=Path(tmp)/'test.cpp';t.write_text(cpp)
 subprocess.run(['clang++','-std=c++17','-Iinclude','-Iwater','-Icow','-I.pio/libdeps/unified_s3/ArduinoJson/src','-fsanitize=address,undefined','-fno-sanitize-recover=all',str(t),'-o',tmp+'/check'],check=True)
 subprocess.run([tmp+'/check'],check=True)
 print('PASS mixed dispatch, ACK isolation and injected storage/signing/channel failures')
