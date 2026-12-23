#pragma once
#include <cstdint>
namespace Water {
// Preserve the child RX turnaround guard without adding it after flash writes.
inline uint32_t ackTurnaroundWait(uint32_t receivedAt,uint32_t now){
 const uint32_t elapsed=now-receivedAt;return elapsed<30?30-elapsed:0;
}
class RadioFaultPolicy {
 unsigned failures=0;bool busy=false;uint32_t busyAt=0;
 public:
 void clear(){failures=0;busy=false;}
 bool readResult(bool ok,bool crc){
  if(ok||crc){failures=0;return false;}
  return ++failures>=3;
 }
 bool busyStuck(bool high,uint32_t now){
  if(!high){busy=false;return false;}
  if(!busy){busy=true;busyAt=now;return false;}
  return uint32_t(now-busyAt)>=3000;
 }
};
}
