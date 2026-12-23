#pragma once
#include <stdint.h>

namespace ReadingLimits {
inline bool position(int32_t lat,int32_t lon) {
  return lat>=-90000000 && lat<=90000000 && lon>=-180000000 && lon<=180000000;
}
inline bool voltage(uint16_t mv) { return mv<=7000; }
inline bool satellites(uint8_t n) { return n<=200; }
inline bool rssi(float value) { return value>=-200 && value<=0; }
inline bool snr(float value) { return value>=-50 && value<=50; }
inline int64_t measured(uint32_t utc,int64_t received,uint32_t age) {
  if(utc>=1704067200 && utc<=received+300) return utc;
  if(age!=UINT32_MAX && received-int64_t(age)>=1704067200) return received-age;
  return received;
}
}
