#pragma once
#include <cstdint>
#include "water_model.h"
namespace Water {
// Call under the parent mutex: reception can replace a slot while HTTPS is in flight.
template<class Key> struct LatestUploads {
  struct Slot { Key key{}; uint32_t generation=0,due=0; unsigned failures=0; bool pending=false; } slots[2];
  unsigned first=0;
  void received(unsigned node,const Key &key,uint32_t now=0){
    if(node<1||node>2)return;
    auto &s=slots[node-1];if(!s.pending)s.due=now;s.key=key;++s.generation;s.pending=true;
  }
  bool contains(const Key &key) const {return (slots[0].pending&&slots[0].key==key)||(slots[1].pending&&slots[1].key==key);}
  bool next(uint32_t now,unsigned &node,Key &key,uint32_t &generation){
    for(unsigned i=0;i<2;++i){unsigned n=(first+i)%2;auto &s=slots[n];
      if(s.pending&&int32_t(now-s.due)>=0){node=n+1;key=s.key;generation=s.generation;first=(n+1)%2;return true;}
    }return false;
  }
  void finished(unsigned node,uint32_t generation,bool failed,uint32_t now){
    auto &s=slots[node-1];
    if(failed){uint32_t delay=retryDelay(s.failures++);s.due=now+(delay>30000?30000:delay);return;}
    s.failures=0;s.due=now;
    // An old HTTP response must not discard a newer packet from the same child.
    if(s.generation==generation)s.pending=false;
  }
};
}
