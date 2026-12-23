#include "../child/src/gps_window.h"
#include <cassert>
int main() {
  using namespace GpsWindow;
  QualityWait late;
  assert(!late.done(2000,0,4.03f,false,0,0));
  assert(!late.done(3500,500,4.03f,false,0,0)); // old premature exit
  assert(!late.done(6000,0,4.03f,true,0,960));
  assert(!late.done(9000,0,4.03f,false,2000,140)); // stale HDOP
  assert(late.done(10000,0,4.03f,true,0,140));
  QualityWait good, borderline, stalled, weak, low, sparse, rollover;
  assert(good.done(300,0,4.0f,true,0,500));
  assert(!borderline.done(300,0,4.0f,true,0,501));
  assert(borderline.done(12300,0,4.0f,true,0,501));
  assert(stalled.done(4100,4000,4.0f,false,5000,0));
  assert(weak.done(2000,1200,4.0f,true,1400,900));
  assert(!low.done(300,0,3.74f,false,0,0));
  assert(low.done(1800,500,3.74f,false,0,0));
  assert(!sparse.done(1000,0,4.0f,false,0,0));
  assert(!sparse.done(12999,999,4.0f,false,0,0));
  assert(sparse.done(13000,0,4.0f,false,0,0));
  assert(!rollover.done(UINT32_MAX-499,0,4.0f,false,0,0));
  assert(!rollover.done(11499,0,4.0f,false,0,0));
  assert(rollover.done(11500,0,4.0f,false,0,0));
  constexpr uint32_t marker = 0x40000000U + 64;
  static_assert(normalSeconds(0) == 30 && normalSeconds(10) == 30);
  static_assert(normalSeconds(marker+4)==30 && normalSeconds(marker+46)==30);
  static_assert(normalSeconds(0x8000000aU)==30);
  assert(budgetMs(0,60,false,250,2000)==29750);
  assert(budgetMs(marker+5,60,true,250,2000)==44750);
  assert(budgetMs(marker+45,15,false,250,2000)==11750);
  assert(budgetMs(marker+5,60,false,21000,2000)==5000);
  assert(budgetMs(0,15,false,21000,2000)==2000);
  for (uint32_t seconds=5; seconds<=45; ++seconds) {
    assert(normalSeconds(marker+seconds)==seconds);
    for (uint16_t period=15;period<=3600;++period) {
      auto budget=budgetMs(marker+seconds,period,false,100,2000);
      assert(budget+100<=seconds*1000 && budget+3100<=period*1000U);
    }
  }
}
