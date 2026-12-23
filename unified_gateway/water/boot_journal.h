#pragma once
#include <Preferences.h>
#include <ArduinoJson.h>
#include <esp_system.h>
// One atomic NVS blob, written only at real boot or when a timestamp is resolved.
// Deep sleep timer wakes do not append records or wear flash.
struct BootJournal {
  struct Entry { uint32_t id,count,reason; int64_t at; };
  struct State { uint32_t magic=0x4d5a4231,total=0,size=0; Entry entries[4]{}; } state;
  Preferences nvs; bool ready=false,ok=true;
  bool begin(const char *name){ready=nvs.begin(name,false);if(!ready){ok=false;return false;}
    if(nvs.getBytesLength("journal")==sizeof(state)){
      State saved;if(nvs.getBytes("journal",&saved,sizeof(saved))==sizeof(saved)&&saved.magic==state.magic&&saved.size<=4)state=saved;
    }return true;}
  void save(){if(!ready||nvs.putBytes("journal",&state,sizeof(state))!=sizeof(state))ok=false;}
  void start(uint32_t id){
    if(state.size==4){for(unsigned i=1;i<4;++i)state.entries[i-1]=state.entries[i];--state.size;}
    auto &e=state.entries[state.size++];e={id,++state.total,uint32_t(esp_reset_reason()),0};save();}
  void resolve(uint32_t id,int64_t now,uint64_t uptimeMs){
    if(now<1700000000)return;
    for(unsigned i=0;i<state.size;++i){auto &e=state.entries[i];if(e.id==id&&!e.at){e.at=now-int64_t(uptimeMs/1000);save();}}
  }
  void encode(JsonArray out)const{for(unsigned i=0;i<state.size;++i){const auto &e=state.entries[i];auto row=out.add<JsonArray>();row.add(e.id);row.add(e.count);row.add(e.reason);row.add(e.at);}}
};
