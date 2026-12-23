#include <Arduino.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <WiFi.h>
#include <Preferences.h>
#include <TinyGPSPlus.h>
#include <esp_sleep.h>
#include <driver/gpio.h>
#include <sys/time.h>
#include <esp_system.h>
#include "lora_config.h"
#include "../../bounded_radio.h"
#include "../../telemetry_link.h"
#include <time.h>
#include <soc/esp32s3/rtc.h>
#include "../../flash_fifo.h"
#include "../../boot_guard.h"
#include <esp_timer.h>
#define OTA_ROLE "collar"
#ifndef COWLOG_BUILD
#define COWLOG_BUILD 14
#endif
#include "../../ota_update.h"
#include "../../parent/include/wifi_local.h"
RTC_DATA_ATTR bool updatePending;
RTC_DATA_ATTR uint32_t retryAfterSeconds;


constexpr int GPS_RX = 44, GPS_TX = 43, GPS_WAKE = 40, GPS_RESET = 41;
constexpr int BAT_ADC = 10;
constexpr uint32_t ACK_MS = 2000, GPS_FRESH_MS = 5000;
#include "fix_quality.h"
TinyGPSPlus gps;
FixQuality quality;
CowlogRadio radio = new Module(CowlogLoRa::CS_PIN, CowlogLoRa::DIO1_PIN,
                          CowlogLoRa::RESET_PIN, CowlogLoRa::BUSY_PIN);
volatile bool rxFlag = false;
RTC_DATA_ATTR uint32_t bootId = 0, sequence = 0, missedFixes = 0;
RTC_DATA_ATTR CowlogLink::PreviousTx previousTx{};
RTC_DATA_ATTR bool diagnosticPeer;
int64_t cycleStartUs;
bool timerWake, radioReady;
CowlogDebug::Session debugSession;
RTC_DATA_ATTR uint32_t finishedDebug;
int64_t monoMs() { return esp_timer_get_time()/1000; }
uint32_t lastAdc = 0, adcSum = 0, adcSamples = 0;
float batteryV = NAN;

#include "gps_window.h"
RTC_DATA_ATTR CowlogLink::Setting activeSetting{0, CowlogLink::PERIOD_SECONDS};

void loadSetting() {
  activeSetting = {0, CowlogLink::PERIOD_SECONDS};
  Preferences prefs;
  CowlogLink::Setting saved{};
  if (prefs.begin("cowlog-radio", true)) {
    updatePending = prefs.getBool("ota_pending",false);
    if (prefs.getBytesLength("interval") == sizeof(saved) &&
        prefs.getBytes("interval", &saved, sizeof(saved)) == sizeof(saved) &&
        CowlogLink::validPeriod(saved.seconds)) activeSetting = saved;
    prefs.end();
  }
}

void applySetting(const CowlogLink::Setting &setting) {
  if (setting.revision <= activeSetting.revision || !CowlogLink::validPeriod(setting.seconds)) return;
  Preferences prefs;
  if (prefs.begin("cowlog-radio", false)) {
    if (prefs.putBytes("interval", &setting, sizeof(setting)) == sizeof(setting)) activeSetting = setting;
    prefs.end();
  }
}

void IRAM_ATTR received() { rxFlag = true; }
bool freshFix() { return gps.location.isValid() && gps.location.age() <= GPS_FRESH_MS; }

void readGps() {
  for (unsigned n=0;n<256 && Serial1.available();++n) {
    char c=char(Serial1.read());
    if(quality.feed(c,gps.encode(c)) && freshFix() && gps.hdop.isValid() &&
        gps.hdop.age()<100 && gps.satellites.isValid() && gps.satellites.age()<100){
      quality.capture(millis(),lround(gps.location.lat()*1e6),lround(gps.location.lng()*1e6),
                      gps.satellites.value(),gps.hdop.value());
    }
  }
}

void sampleBattery() {
  if (millis() - lastAdc < 20) return;
  lastAdc = millis();
  adcSum += analogReadMilliVolts(BAT_ADC);
  if (++adcSamples >= 16) {
    batteryV = (adcSum / 16.0f) * 2.0f / 1000.0f;
    adcSum = 0; adcSamples = 0;
  }
}

struct LocalRecord { CowlogLink::OtaReport frame; uint32_t rtcSeconds; };
FlashFifo<LocalRecord,64,0x4301> backlog;
bool storageReady;

LocalRecord measure() {
  CowlogLink::OtaReport frame{};
  frame.firmware=COWLOG_BUILD;
  auto &report=frame.report;
  auto &packet = report.sample;
  report.revision = activeSetting.revision;
  packet.kind = CowlogLink::STORED_SAMPLE;
  packet.intervalSeconds = activeSetting.seconds;
  uint64_t mac = ESP.getEfuseMac();
  memcpy(packet.mac, &mac, sizeof(packet.mac));
  packet.boot = bootId;
  packet.sequence = ++sequence;
  packet.batteryMv = isnan(batteryV) ? UINT16_MAX : lroundf(batteryV * 1000);
  packet.satellites = gps.satellites.isValid() ? min(255UL, (unsigned long)gps.satellites.value()) : 0;
  packet.lat = packet.lon = INT32_MIN;
  if (quality.fresh(millis())) {
    packet.lat=quality.lat; packet.lon=quality.lon;
    packet.satellites=quality.satellites;
    CowlogLink::attachQuality(frame,quality.hdop100);
  } else if (freshFix()) {
    packet.lat = lround(gps.location.lat() * 1e6);
    packet.lon = lround(gps.location.lng() * 1e6);
  }
  if (gps.time.isValid() && gps.date.isValid() && gps.time.age()<2000 &&
      gps.date.age()<2000 && gps.date.year()>=2024) {
    struct tm utc{};
    utc.tm_year=gps.date.year()-1900; utc.tm_mon=gps.date.month()-1; utc.tm_mday=gps.date.day();
    utc.tm_hour=gps.time.hour(); utc.tm_min=gps.time.minute(); utc.tm_sec=gps.time.second();
    time_t t=mktime(&utc);
    if(t>0) packet.utc=t;
  }
  time_t wall=time(nullptr);
  if (!packet.utc && wall>=1704067200) packet.utc=wall;
  return {frame,uint32_t(esp_rtc_get_time_us()/1000000)};
}

bool transmit(const LocalRecord &record) {
  CowlogLink::StoredReport wire{record.frame, UINT32_MAX};
  auto &packet=wire.frame.report.sample;
  if(packet.boot==bootId) wire.ageSeconds=uint32_t(esp_rtc_get_time_us()/1000000)-record.rtcSeconds;
  if (!CowlogLink::channelClear(radio)) {
    delay(25 + esp_random() % 200);
    if (!CowlogLink::channelClear(radio)) { Serial.println("LORA_CHANNEL_BUSY"); return false; }
  }
  rxFlag = false;
  CowlogLink::DiagnosticReport extended{wire, previousTx};
  size_t length = diagnosticPeer ? sizeof(extended) : sizeof(wire);
  // Periodic legacy fallback permits replacement with an older gateway while most
  // retries still carry the preceding failed ACK observation.
  if (diagnosticPeer && previousTx.ack == 1 && previousTx.retries % 4 == 3) length = sizeof(wire);
  int rc = radio.transmit(reinterpret_cast<uint8_t*>(&extended), length);
  readGps();
  Serial.printf("LORA_TX id=%lu code=%d period_ms=%lu\n", (unsigned long)packet.sequence, rc, activeSetting.seconds * 1000UL);
  if (rc != RADIOLIB_ERR_NONE) return false;
  bool same = previousTx.ack && previousTx.boot == packet.boot && previousTx.sequence == packet.sequence;
  uint32_t retries = same ? previousTx.retries : 0;
  if (same && retries < UINT32_MAX) ++retries;
  previousTx = {packet.boot, packet.sequence, retries, 1};
  rxFlag = false;
  if (radio.startReceive() != RADIOLIB_ERR_NONE) return false;
  const uint32_t started = millis();
  while (millis() - started < ACK_MS) {
    if (rxFlag) {
      rxFlag = false;
      CowlogLink::ConfigReply reply{};
      uint8_t tag[12];
      size_t length = radio.getPacketLength();
      rc = radio.readData(reinterpret_cast<uint8_t*>(&reply), sizeof(reply));
      if (rc == RADIOLIB_ERR_NONE && length == sizeof(reply) && reply.ack.kind == CowlogLink::STORED_REPLY &&
          reply.ack.boot == packet.boot && reply.ack.sequence == packet.sequence &&
          CowlogLink::signReply(packet.mac, reply, tag) && memcmp(tag, reply.tag, sizeof(tag)) == 0) {
        bool pending = (reply.setting.seconds & CowlogLink::OTA_PENDING) != 0;
        if (pending != updatePending) {
          Preferences prefs;
          if (prefs.begin("cowlog-radio",false)) {
            prefs.putBool("ota_pending",pending);
            prefs.end();
          }
          updatePending=pending;
          retryAfterSeconds=0;
        }
        previousTx.ack = 2;
        diagnosticPeer = (reply.setting.seconds & CowlogLink::LINK_DIAGNOSTICS) != 0;
        reply.setting.seconds &= ~(CowlogLink::OTA_PENDING | CowlogLink::LINK_DIAGNOSTICS);
        // A replayed historical frame must not start or renew a session.
        if (reply.setting.seconds & CowlogDebug::Flag) {
          if (packet.boot==bootId && packet.sequence==sequence &&
              reply.setting.revision!=finishedDebug && !pending)
            debugSession.command(reply.setting.revision,reply.setting.seconds & ~CowlogDebug::Flag,monoMs());
        } else {
          if (packet.boot==bootId && packet.sequence==sequence) debugSession.stop();
          applySetting(reply.setting);
        }
        Serial.printf("LORA_ACK_OK id=%lu\n", (unsigned long)packet.sequence);
        return true;
      }
      if (radio.startReceive() != RADIOLIB_ERR_NONE) break;
    }
    delay(1);
  }
  Serial.println("LORA_ACK_TIMEOUT");
  return false;
}

// Diagnostic probes are volatile. Normal records still use the durable journal.
void runDebug() {
  if (!debugSession.id) return;
  auto safe=[](){
    return debugSession.safe(monoMs(),isfinite(batteryV)?lroundf(1000*batteryV):0,updatePending);
  };
  if (safe()) Serial.println("DEBUG start");
  int64_t nextProbe=monoMs()+CowlogDebug::PeriodMs;
  while (safe()) {
    readGps();
    sampleBattery();
    if (!safe()) break;
    const int64_t now=monoMs();
    if (now<nextProbe) {delay(4);continue;}
    LocalRecord item=measure();
    bool regular=now-cycleStartUs/1000>=int64_t(activeSetting.seconds)*1000;
    if (regular) {
      cycleStartUs=esp_timer_get_time();
      DeliveryId id;
      bool stored=storageReady && backlog.push(item,&id);
      bool ack=transmit(item);
      if (ack && stored) backlog.retire(id);
      if (!stored && !ack) Serial.println("SPOOL unavailable and direct delivery failed");
      debugSession.result(ack);
    } else {
      item.frame.report.sample.kind=CowlogLink::hasQuality(item.frame.report.sample.kind)
        ? CowlogLink::QUALITY_PROBE : CowlogDebug::Probe;
      item.frame.report.revision=debugSession.id;
      debugSession.result(transmit(item));
      Serial.printf("DEBUG sample mv=%u fix=%d missed=%u\n",item.frame.report.sample.batteryMv,freshFix(),debugSession.missed);
    }
    nextProbe=max(now+int64_t(CowlogDebug::PeriodMs),monoMs()+250);
  }
  finishedDebug=debugSession.id;
  Serial.println("DEBUG stop");
}

void setup() {
  cycleStartUs = esp_timer_get_time();
  Serial.begin(115200); Serial.setTxTimeoutMs(20);
  bool recovering=BootGuard::begin();
  timerWake = !recovering && esp_sleep_get_wakeup_cause() == ESP_SLEEP_WAKEUP_TIMER;
  if (!timerWake) {
    previousTx = {}; diagnosticPeer = false;
    bootId = esp_random() & 0x7fffffff;
    loadSetting();
    sequence = 0;
    missedFixes = 0;
  }
  gpio_deep_sleep_hold_dis();
  gpio_hold_dis(gpio_num_t(GPS_WAKE));
  gpio_hold_dis(gpio_num_t(CowlogLoRa::CS_PIN));
  digitalWrite(GPS_WAKE, HIGH); pinMode(GPS_WAKE, OUTPUT_OPEN_DRAIN);
  digitalWrite(GPS_RESET, HIGH); pinMode(GPS_RESET, OUTPUT_OPEN_DRAIN);
  Serial1.setRxBufferSize(2048);
  Serial1.begin(9600, SERIAL_8N1, GPS_RX, GPS_TX);
  WiFi.mode(WIFI_OFF);
  setenv("TZ", "UTC0", 1); tzset();
  analogReadResolution(12); analogSetPinAttenuation(BAT_ADC, ADC_11db);
  pinMode(BAT_ADC, INPUT);
  BootGuard::mark(BootGuard::Radio);
  int rc = CowlogLoRa::begin(radio);
  if (rc != RADIOLIB_ERR_NONE) { delay(100); rc=CowlogLoRa::begin(radio); }
  if (rc == RADIOLIB_ERR_NONE) rc = radio.setRxBoostedGainMode(true, true);
  radioReady = rc == RADIOLIB_ERR_NONE;
  BootGuard::mark(BootGuard::Storage);
  storageReady=backlog.begin();
  CowlogOta::confirm(radioReady && storageReady);
  if (radioReady) radio.setPacketReceivedAction(received);
  Serial.printf("COWLOG_COLLAR timer_wake=%d radio=%d\n", timerWake, rc);
}

void loop() {
  // Occasionally allow a full acquisition window after extended loss of sky view.
  BootGuard::mark(BootGuard::Measurement);
  const bool acquire = !timerWake || (missedFixes && missedFixes % 10 == 0);
  // A missing radio can spend 21 s in setup. Do not count queued NMEA
  // from that period as a fresh fix, or skip sampling on timer wake.
  const uint32_t start = millis();
  const uint32_t budget = GpsWindow::budgetMs(activeSetting.revision,
      activeSetting.seconds, acquire, start, ACK_MS);
  if (start >= 2000U) {
    for (int n = Serial1.available(); n > 0; --n) Serial1.read();
  }
  GpsWindow::QualityWait wait;
  while (uint32_t(millis() - start) < budget) {
    readGps();
    sampleBattery();
    if (freshFix() && !isnan(batteryV)) {
      const uint32_t now=millis();
      if(wait.done(now,gps.location.age(),batteryV,quality.fresh(now),
                   now-quality.at,quality.hdop100)) break;
    }
    delay(1);
  }
  if (freshFix()) missedFixes = 0; else ++missedFixes;
  LocalRecord fresh=measure();
  bool retained = storageReady
      ? sendCycle(backlog, fresh, radioReady, [](const LocalRecord &item) {
          BootGuard::mark(BootGuard::Transfer);
          return transmit(item);
        }, [](){ delay(140+esp_random()%160); })
      : (radioReady && transmit(fresh));
  if (!retained) Serial.println("SPOOL unavailable and direct delivery failed");
  Serial.printf("SPOOL remaining=%u\n",backlog.count());
  if (radioReady) { runDebug(); radio.sleep(); }
  if (retryAfterSeconds > activeSetting.seconds) retryAfterSeconds -= activeSetting.seconds;
  else retryAfterSeconds = 0;
  if (updatePending && !retryAfterSeconds && isfinite(batteryV) && batteryV >= 3.75f) {
    BootGuard::mark(BootGuard::WifiUpdate);
    retryAfterSeconds = 900;
    digitalWrite(GPS_WAKE, LOW);
    WiFi.persistent(false);
    WiFi.mode(WIFI_STA);
    WiFi.begin(COWLOG_SSID,COWLOG_PASSWORD);
    uint32_t start=millis();
    while (WiFi.status()!=WL_CONNECTED && millis()-start<5000) delay(50);
    if (WiFi.status()==WL_CONNECTED) {
      configTime(0,0,"time.aws.com","pool.ntp.org");
      while (time(nullptr)<1704067200 && millis()-start<10000) delay(50);
      if (time(nullptr)>=1704067200 && CowlogOta::stage()) ESP.restart();
    }
    WiFi.mode(WIFI_OFF);
  }
  // Open-drain LOW parks the L76K; retain the output across digital power-down.
  digitalWrite(GPS_WAKE, LOW);
  gpio_hold_en(gpio_num_t(GPS_WAKE));
  digitalWrite(CowlogLoRa::CS_PIN, HIGH);
  gpio_hold_en(gpio_num_t(CowlogLoRa::CS_PIN));
  gpio_deep_sleep_hold_en();
  int64_t nextWakeUs = cycleStartUs + int64_t(activeSetting.seconds) * 1000000;
  if (!timerWake) {
    // Stagger the initial phase only; subsequent wake cycles use the configured period.
    nextWakeUs += esp_random() % 3000000;
  }
  Serial.printf("SLEEP seq=%lu fix=%d awake_ms=%lu\n", (unsigned long)sequence, freshFix(), (unsigned long)millis());
  int64_t remainingUs = nextWakeUs - esp_timer_get_time();
  uint64_t sleepUs = remainingUs > 0 ? remainingUs : 1000000;
  if (esp_sleep_enable_timer_wakeup(sleepUs)!=ESP_OK) {
    Serial.println("SLEEP timer unavailable; retry after one interval");
    delay(activeSetting.seconds * 1000UL);
    ESP.restart();
  }
  BootGuard::mark(BootGuard::Sleep);
  esp_deep_sleep_start();
}
