#pragma once
#include <cmath>
#include <cstdint>
#include <cstdio>
namespace Water {
constexpr uint32_t VERSION = 1;
constexpr size_t MAX_PACKET = 240;
constexpr uint32_t PERIOD_MS = 600000;
constexpr uint32_t MAX_SAMPLE_AGE_MS = 10000;
constexpr uint32_t MAX_QUEUE_AGE_S = 86400;
constexpr uint16_t MAX_QUEUE = 320; // > one day at two packets / ten minutes
constexpr int64_t MIN_EPOCH = 1700000000;
struct Point { float mm = 0; float percent = 0; };
struct Calibration {
  uint8_t count = 0;
  Point points[8]{}; // increasing distance, decreasing volume percentage
  bool valid() const {
    if (count < 2 || count > 8) return false;
    for (unsigned i = 0; i < count; ++i) {
      const auto &p = points[i];
      if (!std::isfinite(p.mm) || !std::isfinite(p.percent) || p.mm < 30 || p.mm > 4500 || p.percent < 0 || p.percent > 100) return false;
      if (i && (p.mm <= points[i-1].mm || p.percent >= points[i-1].percent)) return false;
    }
    return points[0].percent == 100 && points[count-1].percent == 0;
  }
  bool convert(float mm, float &percent) const {
    if (!valid() || !std::isfinite(mm) || mm < points[0].mm || mm > points[count-1].mm) return false;
    for (unsigned i=1; i<count; ++i) {
      if (mm <= points[i].mm) {
        const auto &a=points[i-1], &b=points[i];
        percent=a.percent+(b.percent-a.percent)*(mm-a.mm)/(b.mm-a.mm); return true;
      }
    }
    return false;
  }
};
inline unsigned sensorCount(unsigned node) { return node == 1 ? 2 : node == 2 ? 1 : 0; }
inline unsigned tankFor(unsigned node, unsigned sensor) {
  return sensor >= 1 && sensor <= sensorCount(node) ? (node == 1 ? sensor : 3) : 0;
}
inline bool acceptableTime(int64_t measured, int64_t now) {
  return now >= MIN_EPOCH && measured >= now-MAX_QUEUE_AGE_S && measured <= now+300;
}
// Anchor packets received before NTP only while this same parent boot is alive.
inline bool resolveReceiveEpoch(int64_t stored, uint32_t host, uint32_t currentHost,
                                int64_t receivedMs, int64_t currentMs, int64_t now, int64_t &out) {
  if(now<MIN_EPOCH) return false;
  if(stored>=MIN_EPOCH){out=stored;return true;}
  if(stored!=0 || host!=currentHost || currentMs<receivedMs) return false;
  out=now-(currentMs-receivedMs)/1000;return true;
}
inline uint32_t retryDelay(unsigned failures) {
  const unsigned n = failures > 6 ? 6 : failures;
  const uint32_t delay=5000u*(1u<<n);
  return delay > 300000u ? 300000u : delay;
}
inline void makeAck(char *out, size_t size, unsigned node, uint32_t boot, uint32_t seq) {
  snprintf(out,size,"A:%u:%lu:%lu",node,(unsigned long)boot,(unsigned long)seq);
}
}
