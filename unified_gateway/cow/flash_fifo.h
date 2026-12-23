// Dedicated append-only journal in the previously unused data partition.
// Write payload + checksum before the commit word. Ack clears that word.
// The caller serializes operations; no operation waits for network or free space.
#pragma once
#include <esp_partition.h>
#include <esp_rom_crc.h>
#include <cstring>
#include "delivery.h"
#include <cstdint>

template<class T, unsigned Stride, unsigned Layout>
class FlashFifo {
  static constexpr unsigned Sector = 4096, MaxSectors = 383;
  static constexpr unsigned PerSector = Sector / Stride;
  static constexpr uint32_t Live = 0x73ca52bd;
  struct Entry { uint32_t state, crc; uint64_t order; T value; };
  static_assert(sizeof(Entry) <= Stride && Sector % Stride == 0, "slot size");
  const esp_partition_t *part = nullptr;
  uint8_t occupied[(MaxSectors * PerSector + 7) / 8]{};
  unsigned capacity = 0, head = 0, next = 0, used = 0;
  uint64_t serial = 0;
  bool marked(unsigned i) const { return occupied[i/8] & (1u << (i%8)); }
  unsigned address(unsigned i) const { return Sector + i * Stride; }
  static uint32_t checksum(const Entry &e) {
    return esp_rom_crc32_le(0, reinterpret_cast<const uint8_t*>(&e.order), sizeof(e)-offsetof(Entry,order));
  }
  bool read(unsigned offset, void *data, unsigned size) {
    return esp_partition_read(part,offset,data,size)==ESP_OK;
  }
  bool write(unsigned offset,const void *data,unsigned size) {
    return esp_partition_write(part,offset,data,size)==ESP_OK;
  }
 public:
  unsigned count() const { return used; }
  bool begin(void (*observe)(const T &, DeliveryId) = nullptr) {
    capacity=head=next=used=0;
    serial=0;
    memset(occupied,0,sizeof(occupied));
    part = esp_partition_find_first(ESP_PARTITION_TYPE_DATA,ESP_PARTITION_SUBTYPE_DATA_SPIFFS,"spiffs");
    if (!part || part->address!=0x670000 || part->size>0x180000 || part->size%Sector || part->size < Sector*2 || part->encrypted) return false;
    unsigned sectors = part->size / Sector - 1;
    capacity = (sectors > MaxSectors ? MaxSectors : sectors) * PerSector;
    uint32_t header[4], expected[]={0x434f574a,Layout,Stride,sizeof(T)};
    if (!read(0,header,sizeof(header))) return false;
    uint8_t block[1024];
    if (memcmp(header,expected,sizeof(header))) {
      // Never format an unknown filesystem. A partly written initial signature
      // is recoverable only when all other bytes are erased.
      for(unsigned i=0;i<4;i++) if ((header[i]&expected[i])!=expected[i]) return false;
      for(unsigned pos=0;pos<part->size;pos+=sizeof(block)) {
#ifdef ARDUINO
        if (!(pos % 65536)) delay(1);
#endif
        if (!read(pos,block,sizeof(block))) return false;
        for(unsigned j=pos?0:sizeof(header);j<sizeof(block);j++) if(block[j]!=0xff) return false;
      }
      if (!write(0,expected,sizeof(expected))) return false;
    }
    uint64_t oldest=UINT64_MAX;
    for(unsigned base=0;base<capacity;base+=sizeof(block)/Stride) {
#ifdef ARDUINO
      if (!(base % (65536/Stride))) delay(1);
#endif
      if (!read(address(base),block,sizeof(block))) return false;
      for(unsigned off=0;off<sizeof(block);off+=Stride) {
        Entry e;
        memcpy(&e,block+off,sizeof(e));
        if ((e.state!=Live && e.state!=0) || checksum(e)!=e.crc) continue;
        unsigned i=base+off/Stride;
        if(e.order>serial) { serial=e.order; next=(i+1)%capacity; }
        if(e.state!=Live) continue;
        occupied[i/8] |= 1u<<(i%8); ++used;
        if(observe) observe(e.value,{e.order,i});
        if(e.order<oldest) { oldest=e.order; head=i; }
      }
    }
    return true;
  }
  bool push(const T &value, DeliveryId *id=nullptr) {
    if(!capacity || used==capacity || marked(next)) return false;
    // Skip slots from interrupted appends. Never erase a sector with live data.
    for(unsigned k=0;k<PerSector+1;k++) {
      unsigned i=next;
      if(marked(i)) return false;
      if(i%PerSector==0) {
        for(unsigned j=i;j<i+PerSector;j++) if(marked(j)) return false;
        if(esp_partition_erase_range(part,address(i),Sector)!=ESP_OK) return false;
      } else {
        uint8_t slot[Stride];
        if (!read(address(i),slot,Stride)) return false;
        bool erased=true;
        for(auto b:slot) if(b!=0xff) { erased=false; break; }
        if(!erased) { next=(i+1)%capacity; continue; }
      }
      Entry e{};
      e.order=serial+1; e.value=value; e.crc=checksum(e);
      if(!write(address(i)+4,&e.crc,sizeof(e)-4) || !write(address(i),&Live,4)) return false;
      serial=e.order; next=(i+1)%capacity;
      if(id) *id={serial,i};
      occupied[i/8] |= 1u<<(i%8);
      if(!used) head=i;
      ++used; return true;
    }
    return false;
  }
  bool lookup(DeliveryId id, T &value) {
    Entry e;
    if (id.slot>=capacity || !marked(id.slot) || !read(address(id.slot),&e,sizeof(e))
        || e.state!=Live || e.order!=id.order || checksum(e)!=e.crc) return false;
    value=e.value; return true;
  }
  bool retire(DeliveryId id) {
    T value;
    return lookup(id,value) && clearSlot(id.slot);
  }
  bool peek(T &value, DeliveryId *id=nullptr) {
    Entry e;
    if (!used || !read(address(head),&e,sizeof(e))) return false;
    if (e.state!=Live || checksum(e)!=e.crc) {
      pop();
      return false;
    }
    if(id) *id={e.order,head};
    value=e.value; return true;
  }
  bool pop() { return used && clearSlot(head); }
 private:
  bool clearSlot(unsigned slot) {
    uint32_t retired=0;
    if (!write(address(slot),&retired,4)) return false;
    occupied[slot/8] &= ~(1u<<(slot%8));
    if (--used && slot==head) do {head=(head+1)%capacity;} while(!marked(head));
    return true;
  }
};
