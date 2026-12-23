#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
namespace Water {
struct RuntimeConfig {
  uint32_t magic=0x57434631, revision=0, periodSec=30, awakeSec=0;
  bool sleep=false;
  bool valid() const {return magic==0x57434631 && periodSec>=30 && periodSec<=86400 && awakeSec<=300 && (!awakeSec || awakeSec+10<periodSec);}
  bool same(const RuntimeConfig &b) const {return revision==b.revision&&periodSec==b.periodSec&&awakeSec==b.awakeSec&&sleep==b.sleep;}
};
inline uint32_t sleepMillis(const RuntimeConfig &c,uint32_t elapsed,uint32_t jitter=0){
  const uint32_t target=c.periodSec*1000+jitter;
  return elapsed<target?target-elapsed:1000;
}
inline bool newerConfig(const RuntimeConfig &next,const RuntimeConfig &current){return next.valid() && next.revision>current.revision;}
inline bool configBody(const char *text,unsigned node,uint32_t boot,uint32_t seq,RuntimeConfig &out,char *body,size_t size,char *mac){
  unsigned n=0,sleep=0;unsigned long b=0,q=0,r=0,p=0,a=0;int consumed=0;
  if(sscanf(text,"A:%u:%lu:%lu|C:%lu:%lu:%u:%lu|%32[0-9a-f]%n",&n,&b,&q,&r,&p,&sleep,&a,mac,&consumed )!=8 || !consumed || text[consumed] || strlen(mac)!=32 || n!=node || b>UINT32_MAX || q>UINT32_MAX || b!=boot || q!=seq || sleep>1 || r>UINT32_MAX || p>86400 || a>300)return false;
  out.revision=r;out.periodSec=p;out.sleep=sleep;out.awakeSec=a;
  const char *end=strrchr(text,'|');size_t len=end-text;if(len>=size)return false;memcpy(body,text,len);body[len]=0;
  return out.valid();
}
}
