#include "route.h"
#include "lease.h"
#include "power.h"
#include "image_guard.h"
#include "water_protocol.h"
#include <cassert>
#include <string>
using namespace Unified;
int main(){
 uint8_t buf[256]{};
 assert(route(nullptr,0)==Route::Drop);
 for(unsigned k=0;k<256;k++){
  buf[0]=k;
  for(unsigned n=0;n<=256;n++){
    bool cow=(k==0xd1&&n==32)||(k==0xd3&&n==36)||(k==0xd5&&n==40)||
       ((k==0xd6||k==0xd8||k==0xd9||k==0xda)&&(n==44||n==57));
    assert(route(buf,n)==(cow?Route::Collar:Route::Drop));
  }
 }
 auto water=[](std::string s){
  if(route((const uint8_t*)s.data(),s.size())!=Route::Water)return false;
  JsonDocument p;
  return !deserializeJson(p,s) && Water::validPacket(p.as<JsonVariantConst>());
 };
 std::string frame=R"({"v":1,"n":2,"b":165,"q":1,"p":22,"s":[{"i":1,"ok":true,"d":14,"a":50,"k":3,"r":0}]})";
 assert(water(frame));
 assert(water(R"({"v":1,"n":1,"b":123,"q":2,"s":[{"i":1,"ok":false,"d":null},{"i":2,"ok":false,"d":null}]})"));
 for(size_t i=0;i<frame.size();i++)assert(!water(frame.substr(0,i)));
 assert(!water(frame+frame)&&!water(frame+std::string(1,0))&&!water(frame+"{}"));
 assert(!water(R"({"v":1,"n":3,"b":1,"q":1,"s":[]})"));
 for(int p=-100;p<100;p++)assert(validPower(p)==(p>=0&&p<=22));
 assert(restoredPower(255)==22 && restoredPower(0)==0);
 assert(commandPower(22,10,false)==10);
 assert(commandPower(22,10,true)==22);
 assert(commandPower(22,22,false)==22);
 assert(commandPower(4,22,true)==4);
 DebugLease l;
 uint32_t now=0xffffff00;
 assert(l.allow(2,900,now));assert(!l.allow(3,300,now+1));
 assert(l.allow(3,1,now+903001));assert(!l.allow(2,900,now+903002));
 assert(!l.allow(3,0,now+903003));assert(l.allow(2,900,now+903004));
 assert(!l.allow(2,901,now+903005));
 std::string target="UNIFIED-S3:WATER-COW:V1";
 for(size_t i=0;i<=target.size();i++){
   ImageGuard g;
   g.add((const uint8_t*)target.data(),i);
   g.add((const uint8_t*)target.data()+i,target.size()-i);
   assert(g.found());
 }
 for(auto bad:{"COWLOG-IMAGE:gateway:12:END","MIZULOG_PARENT:2026121103","UNIFIED-S3:WATER-COW:V2"}){
   ImageGuard g;g.add((const uint8_t*)bad,strlen(bad));assert(!g.found());
 }
}
