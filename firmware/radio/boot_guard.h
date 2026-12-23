#pragma once
#include <Arduino.h>
#include <esp_sleep.h>
#include <esp_system.h>

namespace BootGuard {
// RTC no-init survives software resets and timer wakes. Ignore stale state after power-on.
constexpr uint32_t Magic = 0x43474234;
struct Trace { uint32_t magic, failures, cooling, stage; };
static RTC_NOINIT_ATTR volatile Trace trace;
enum Stage { Startup=1, Storage, Radio, Measurement, Transfer, WifiUpdate, Sleep, Running };
static void mark(Stage stage) { trace.stage=stage; }
static bool begin() {
  auto reason=esp_reset_reason();
  bool valid=reason!=ESP_RST_POWERON && trace.magic==Magic && trace.failures<=3 && trace.cooling<=1;
  bool recovering=valid && trace.cooling && reason==ESP_RST_DEEPSLEEP;
  unsigned previous=valid?trace.stage:0;
  bool crash=reason==ESP_RST_INT_WDT || reason==ESP_RST_TASK_WDT ||
             reason==ESP_RST_WDT || reason==ESP_RST_PANIC;
  unsigned failures=crash ? (valid?trace.failures:0)+1 : recovering?trace.failures:0;
  trace.magic=Magic;
  trace.failures=min(failures,3u);
  trace.cooling=0;
  mark(Startup);
  Serial.printf("BOOT reason=%d previous_stage=%u failures=%u recovery_wake=%d\n",
                int(reason),previous,unsigned(trace.failures),recovering);
  if(crash && failures>=3) {
    trace.cooling=1;
    if(esp_sleep_enable_timer_wakeup(60000000ULL)==ESP_OK) esp_deep_sleep_start();
    delay(60000); // Yield even if the sleep timer could not be armed.
    trace.cooling=0;
  }
  return recovering;
}
static void healthy() { trace.failures=0; }
}
