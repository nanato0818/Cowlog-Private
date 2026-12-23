#pragma once
#include <stdint.h>
namespace Unified {
// Only the radio loop touches this short-lived reservation. No clock sync required.
struct DebugLease {
  uint64_t owner=0;
  uint32_t until=0;
  bool allow(uint64_t id,uint32_t seconds,uint32_t now){
    if(!id || seconds>900)return false;
    if(owner && int32_t(now-until)>=0)owner=0;
    if(!seconds){
      if(owner==id)owner=0;
      return false;
    }
    if(owner && owner!=id)return false;
    owner=id;until=now+seconds*1000u+3000u;
    return true;
  }
};
}
