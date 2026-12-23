#pragma once
#include <atomic>
#include <esp_partition.h>
#include "route.h"
#include "power.h"

namespace Unified {
// Only network tasks acquire this lock. Never wait for TLS in the RX path.
static SemaphoreHandle_t tlsGate;
struct Network {
  Network(){xSemaphoreTake(tlsGate,portMAX_DELAY);}
  ~Network(){xSemaphoreGive(tlsGate);}
  Network(const Network&)=delete;
};
static const esp_partition_t *waterPartition() {
  auto p=esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_SPIFFS,"water");
  return p && p->address==0x490000 && p->size==0x1e0000 ? p : nullptr;
}
static bool mountWater(){
  auto part=waterPartition();
  if (!part) return false;
  if (LittleFS.begin(false,"/littlefs",10,"water")) return true;
  // A pre-existing, unreadable filesystem is never reformatted automatically.
  uint8_t bytes[1024];
  for(unsigned off=0;off<part->size;off+=sizeof(bytes)){
    if(esp_partition_read(part,off,bytes,sizeof(bytes))!=ESP_OK) return false;
    for(auto b:bytes) if(b!=255) return false;
    if(!(off%65536)) delay(1);
  }
  return LittleFS.format() && LittleFS.begin(false,"/littlefs",10,"water");
}
}
