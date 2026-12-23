#include "../parent/src/reading_limits.h"
#include <cassert>
#include <cmath>
int main() {
  using namespace ReadingLimits;
  assert(position(-90000000,180000000) && !position(INT32_MIN,0) && !position(90000001,0));
  assert(voltage(7000) && !voltage(7001) && !voltage(UINT16_MAX));
  assert(satellites(200) && !satellites(255));
  assert(rssi(-200) && !rssi(1) && !rssi(NAN));
  assert(snr(50) && !snr(-51) && !snr(INFINITY));
  constexpr int64_t now=1796900000;
  assert(measured(now-120,now,1)==now-120);
  assert(measured(UINT32_MAX,now,60)==now-60);
  assert(measured(0,now,UINT32_MAX)==now);
}
