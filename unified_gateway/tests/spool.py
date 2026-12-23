"""Compile the production journal against a NOR flash fault model and run recovery tests."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]/'cow'
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path/'esp_partition.h').write_text("""
#pragma once
#include <cstdint>
#include <cstddef>
#include <cstring>
#include <cassert>
constexpr int ESP_OK=0,ESP_PARTITION_TYPE_DATA=1,ESP_PARTITION_SUBTYPE_DATA_SPIFFS=2;
struct esp_partition_t { unsigned size; bool encrypted; unsigned address=0x670000; };
static esp_partition_t partition{3*4096,false};
static uint8_t memory[12*4096]; static int budget=-1;
inline auto esp_partition_find_first(int,int,const char* label) {assert(!strcmp(label,"spiffs")); return &partition;}
inline int esp_partition_read(const esp_partition_t*,unsigned at,void* out,unsigned n){
 assert(at+n<=sizeof(memory)); memcpy(out,memory+at,n); return 0;}
inline int esp_partition_write(const esp_partition_t*,unsigned at,const void* data,unsigned n){
 assert(at+n<=sizeof(memory));
 for(unsigned i=0;i<n;i++){if(budget==0)return -1; if(budget>0)--budget;
 memory[at+i]&=static_cast<const uint8_t*>(data)[i];} return 0;}
inline int esp_partition_erase_range(const esp_partition_t*,unsigned at,unsigned n){
 assert(!(at%4096)&&n==4096&&at+n<=sizeof(memory));
 memset(memory+at,255,n);return 0;}
""")
    (path/'esp_rom_crc.h').write_text("""
#include <zlib.h>
inline uint32_t esp_rom_crc32_le(uint32_t seed,const uint8_t *buf,unsigned n){
 return crc32(seed,buf,n);}
""")
    (path/'test.cpp').write_text("""
#include "flash_fifo.h"
using Q=FlashFifo<unsigned,64,123>;
void drain(Q& q,unsigned n){unsigned actual=0;assert(q.peek(actual)&&actual==n&&q.pop());}
int main(){
 memset(memory,255,sizeof(memory));
 partition.size=12*4096;
 Q child;partition.address=0x490000;assert(!child.begin());partition.address=0x670000;assert(child.begin());
 for(unsigned i=1;i<=500;i++)assert(child.push(i));
 unsigned tx[3],n=0;
 auto send=[&](unsigned v){assert(n<3);tx[n++]=v;return true;};
 assert(sendCycle(child,501u,true,send,[]{}));
 assert(n==3 && tx[0]==501 && tx[1]==1 && tx[2]==2 && child.count()==498);
 Q restarted;assert(restarted.begin()&&restarted.count()==498);
 n=0;
 assert(sendCycle(restarted,502u,true,[&](unsigned v){send(v);return false;},[]{}));
 assert(n==1 && tx[0]==502 && restarted.count()==499);
 n=0;
 assert(sendCycle(restarted,503u,true,send,[]{}));
 assert(tx[0]==503 && tx[1]==3 && tx[2]==4);
 Q recoveredAgain;assert(recoveredAgain.begin());
 for(unsigned i=5;i<=500;i++)drain(recoveredAgain,i);
 drain(recoveredAgain,502);assert(!recoveredAgain.count());
 // A constantly updating collar cannot starve the other 19 or the FIFO.
 LatestFirst<100> herd;
 for(unsigned i=1;i<=20;++i)herd.observe(i,100,{100+i,i});
 for(unsigned i=1;i<=20;++i){
   DeliveryId fast;
   assert(herd.select(fast)&&fast.slot==i);
   herd.complete(fast);
   herd.observe(1,100+i,{200+i,1});
 }
 for(unsigned i=0;i<80;++i){
   DeliveryId fast;
   assert(herd.select(fast)&&fast.slot==1);
   herd.complete(fast);
   herd.observe(1,121+i,{221+i,1});
 }
 DeliveryId next;
 assert(!herd.select(next)&&herd.select(next));
 // A newer arrival while HTTP is in flight must survive its predecessor's ACK.
 LatestFirst<2> priority;
 DeliveryId a,b,c,d,selected;
 assert(recoveredAgain.push(10,&a)&&recoveredAgain.push(20,&b)&&recoveredAgain.push(30,&c));
 priority.observe(1,10,a);priority.observe(2,20,b);priority.observe(1,30,c);
 priority.observe(1,10,a);
 assert(priority.select(selected)&&selected.order==c.order);
 assert(recoveredAgain.push(40,&d));priority.observe(1,40,d);
 assert(recoveredAgain.retire(selected));priority.complete(selected);
 assert(priority.select(selected)&&selected.order==b.order);
 assert(recoveredAgain.retire(selected));priority.complete(selected);
 assert(!priority.select(selected));drain(recoveredAgain,10);
 assert(priority.select(selected)&&selected.order==d.order);
 Q reboot;static LatestFirst<2> scan;
 assert(reboot.begin([](const unsigned &v,DeliveryId id){scan.observe(1,v,id);}));
 assert(scan.select(selected)&&selected.order==d.order&&reboot.retire(selected)&&!reboot.count());
 partition.size=3*4096;
 memset(memory,255,sizeof(memory)); memory[8000]=0; Q foreign;assert(!foreign.begin());
 for(int cut=0;cut<30;cut++){
   memset(memory,255,sizeof(memory)); Q q;assert(q.begin()&&q.push(11));
   budget=cut;bool committed=q.push(22);budget=-1;
   Q recovered;assert(recovered.begin());drain(recovered,11);
   if(committed)drain(recovered,22);
   assert(!recovered.count()&&recovered.push(33));drain(recovered,33);
 }
 // A torn retirement can replay an accepted record, but cannot lose the next one.
 for(int cut=0;cut<=4;cut++) {
   memset(memory,255,sizeof(memory));Q q;assert(q.begin()&&q.push(11)&&q.push(22));
   budget=cut;q.pop();budget=-1;
   Q recovered;assert(recovered.begin());
   if(recovered.count()==2)drain(recovered,11);
   drain(recovered,22);assert(!recovered.count());
 }
 memset(memory,255,sizeof(memory));Q full;assert(full.begin());
 for(unsigned i=0;i<128;i++)assert(full.push(i));
 assert(!full.push(128));
 n=0;assert(!sendCycle(full,999u,true,[&](unsigned v){send(v);return false;},[]{}));
 assert(n==1 && tx[0]==999 && full.count()==128);
 Q restored;assert(restored.begin()&&restored.count()==128);
 for(unsigned i=0;i<64;i++)drain(restored,i);
 for(unsigned i=128;i<192;i++)assert(restored.push(i));
 Q wrapped;assert(wrapped.begin());for(unsigned i=64;i<192;i++)drain(wrapped,i);
 assert(!wrapped.count());
 for(unsigned i=0;i<128;++i)assert(wrapped.push(i));
 n=0;assert(sendCycle(wrapped,999u,true,send,[]{}));
 assert(n==3&&tx[0]==999&&tx[1]==0&&tx[2]==1&&wrapped.count()==126);
 // 20 collars at one sample/minute for 30 days, across many wraps and restarts.
 memset(memory,255,sizeof(memory));unsigned incoming=0,delivered=0;
 for(unsigned day=0;day<30;day++) {
   Q gateway; assert(gateway.begin());
   for(unsigned minute=0;minute<1440;minute++) {
     for(unsigned cow=0;cow<20;cow++)assert(gateway.push(incoming++));
     for(unsigned cow=0;cow<20;cow++)drain(gateway,delivered++);
   }
 }
 assert(incoming==864000 && delivered==incoming);
 memset(memory,255,sizeof(memory));Q corrupt;assert(corrupt.begin()&&corrupt.push(5)&&corrupt.push(6));
 memory[4096+16]^=1;unsigned value=0;assert(!corrupt.peek(value));drain(corrupt,6);
}
""")
    subprocess.run(['c++','-std=c++17','-I',temp,'-I',str(ROOT),str(path/'test.cpp'),
                    '-lz','-o',str(path/'check')],check=True)
    subprocess.run([str(path/'check')],check=True)
    print('Flash FIFO recovery, capacity, wraparound and corruption tests passed')
