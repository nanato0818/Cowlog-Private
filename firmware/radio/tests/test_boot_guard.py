"""Exercise the actual boot guard with reset reasons and simulated retained RTC memory."""
import subprocess
import tempfile
from pathlib import Path

with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    (base/'Arduino.h').write_text("""
#include <stdint.h>
#include <algorithm>
using std::min;
#define RTC_NOINIT_ATTR
struct { void printf(const char*,...) {} } Serial;
void delay(int) {}
""")
    (base/'esp_system.h').write_text("""
enum Reason {ESP_RST_POWERON,ESP_RST_DEEPSLEEP,ESP_RST_TASK_WDT,ESP_RST_INT_WDT,
ESP_RST_WDT,ESP_RST_PANIC,ESP_RST_SW}; Reason reason;
Reason esp_reset_reason(){return reason;}
""")
    (base/'esp_sleep.h').write_text("""
#include <cassert>
constexpr int ESP_OK=0;
int esp_sleep_enable_timer_wakeup(uint64_t t){assert(t==60000000ULL);return ESP_OK;}
void esp_deep_sleep_start(){throw 1;}
""")
    (base/'check.cpp').write_text("""
#include "boot_guard.h"
using namespace BootGuard;
void expectSleep(){try {begin(); assert(false);} catch(int) {assert(trace.cooling);}}
int main(){
 for(auto error:{ESP_RST_TASK_WDT,ESP_RST_INT_WDT,ESP_RST_WDT,ESP_RST_PANIC}){
   reason=ESP_RST_POWERON;assert(!begin() && !trace.failures);
   reason=error;begin();assert(trace.failures==1);begin();assert(trace.failures==2);expectSleep();
   reason=ESP_RST_DEEPSLEEP;assert(begin() && trace.failures==3);
   reason=error;expectSleep();
   reason=ESP_RST_DEEPSLEEP;assert(begin());healthy();
   reason=error;begin();assert(trace.failures==1);
   reason=ESP_RST_DEEPSLEEP;assert(!begin()&&!trace.failures);
   reason=ESP_RST_SW;assert(!begin()&&!trace.failures);
 }
}
""")
    subprocess.run(['c++','-std=c++17','-I',tmp,'-I',str(Path(__file__).resolve().parents[1]),
                    str(base/'check.cpp'),'-o',str(base/'check')],check=True)
    subprocess.run([str(base/'check')],check=True)
    print('Boot guard reset, cooldown and recovery tests passed')
