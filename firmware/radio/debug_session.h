#pragma once
#include <stdint.h>

namespace CowlogDebug {
constexpr uint16_t Flag=0x2000;
constexpr uint16_t MaxSeconds=900;
constexpr uint16_t LowMv=3550;
constexpr uint32_t PeriodMs=2000;
constexpr uint8_t Probe=0xd8;

// Deadlines use monotonic time; an ACK for the same lease can shorten,
// never restart, its timer. A separate ID is used for each activation.
struct Session {
  uint32_t id=0;
  int64_t until=0;
  unsigned missed=0;
  void stop() { until=0; }
  bool active(int64_t now) const { return until>now; }
  void command(uint32_t token, uint16_t seconds, int64_t now) {
    if (!token || !seconds || seconds>MaxSeconds) { stop(); return; }
    int64_t deadline=now+int64_t(seconds)*1000;
    if (id!=token) { id=token; until=deadline; missed=0; }
    else if (deadline<until) until=deadline;
  }
  void result(bool ack) {
    if (ack) missed=0;
    else if (++missed>=3) stop();
  }
  bool safe(int64_t now, uint16_t mv, bool ota) {
    if (ota || mv<=LowMv || mv>4500) stop();
    return active(now);
  }
};
}
