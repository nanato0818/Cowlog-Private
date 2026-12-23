#pragma once
#include <stdint.h>

namespace GpsWindow {
// Authenticated interval revisions 01...xxxxxx carry the normal GPS window
// in the low 6 bits. Older gateways forward the entire uint32_t unchanged.
constexpr uint32_t DefaultSeconds = 30;
constexpr uint32_t AcquireSeconds = 45;
// The receiver can report a position several seconds before a usable GGA.
// Never extend the outer acquisition or transmission deadline. Keep the old
// early exit at low voltage, and send before a stalled stream ages out.
constexpr uint32_t QualityWaitMs = 12000;
constexpr uint16_t ActivityHdop100 = 500;
struct QualityWait {
  uint32_t first = 0;
  bool started = false;

  // Called only with a fresh location and a completed battery reading.
  bool done(uint32_t now, uint32_t locationAge, float volts, bool freshQuality,
            uint32_t qualityAge, uint16_t hdop100) {
    if (!started) { first = now; started = true; }
    const uint32_t elapsed = now - first;
    if (freshQuality && hdop100 > 0 && hdop100 <= ActivityHdop100) return true;
    if (!(volts >= 3.75f && volts <= 4.5f)) return freshQuality || elapsed >= 1500;
    return elapsed >= QualityWaitMs || locationAge >= 4000 ||
           (freshQuality && qualityAge >= 1400);
  }
};

constexpr uint32_t normalSeconds(uint32_t revision) {
  const uint32_t value = revision & 63U;
  return (revision >> 30) == 1 && value >= 5 && value <= AcquireSeconds
      ? value : DefaultSeconds;
}

inline uint32_t budgetMs(uint32_t revision, uint16_t period, bool acquire,
                         uint32_t start, uint32_t ackMs) {
  const uint32_t normal = normalSeconds(revision) * 1000U;
  const uint32_t end = acquire ? AcquireSeconds * 1000U : normal;
  const uint32_t cycle = uint32_t(period) * 1000U;
  const uint32_t reserve = ackMs + 1000U;
  const uint32_t deadline = cycle > reserve ? cycle - reserve : 0;
  const uint32_t available = start < deadline ? deadline - start : 0;
  uint32_t budget = start < end ? end - start : 0;
  // A delayed radio startup flushes old NMEA. Allow a fresh sentence
  // even if the original measurement deadline has already passed.
  if (start >= 2000U && budget < normal) budget = normal;
  if (budget > available) budget = available;
  return start >= 2000U && budget < 2000U ? 2000U : budget;
}
}
