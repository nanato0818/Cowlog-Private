#pragma once
#include <Arduino.h>
#include "debug_session.h"
#include <RadioLib.h>
#include <mbedtls/md.h>
#include "config_key_local.h"

// Little-endian wire format shared by the two ESP32s. Coordinates use microdegrees.
namespace CowlogLink {
constexpr uint8_t TELEMETRY = 0xd1, ACK = 0xd2;
constexpr uint16_t PERIOD_SECONDS = 60;
struct __attribute__((packed)) Sample {
  uint8_t kind;
  uint8_t mac[6];
  uint32_t boot, sequence, utc;
  int32_t lat, lon;
  uint16_t batteryMv, intervalSeconds;
  uint8_t satellites;
};
struct __attribute__((packed)) Reply {
  uint8_t kind;
  uint32_t boot, sequence;
};
static_assert(sizeof(Sample) == 32 && sizeof(Reply) == 9, "Unexpected wire layout");

constexpr uint8_t CONFIG_SAMPLE = 0xd3, CONFIG_REPLY = 0xd4;
struct __attribute__((packed)) Report {
  Sample sample;
  uint32_t revision;
};
constexpr uint8_t OTA_SAMPLE = 0xd5;
struct __attribute__((packed)) OtaReport {
  Report report;
  uint32_t firmware;
};
constexpr uint16_t OTA_PENDING = 0x8000;
struct __attribute__((packed)) Setting {
  uint32_t revision;
  uint16_t seconds;
};
struct __attribute__((packed)) ConfigReply {
  Reply ack;
  Setting setting;
  uint8_t tag[12];
};
static_assert(sizeof(Report) == 36 && sizeof(ConfigReply) == 27, "Unexpected config layout");

inline bool validPeriod(uint16_t seconds) { return seconds >= 15 && seconds <= 3600; }

// Bind the command to this collar and this particular uplink.
inline bool signReply(const uint8_t mac[6], const ConfigReply &reply, uint8_t tag[12]) {
  uint8_t message[6 + offsetof(ConfigReply, tag)], digest[32];
  memcpy(message, mac, 6);
  memcpy(message + 6, &reply, offsetof(ConfigReply, tag));
  if (mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), CONFIG_KEY, sizeof(CONFIG_KEY),
                      message, sizeof(message), digest) != 0) return false;
  memcpy(tag, digest, 12);
  return true;
}

inline bool channelClear(SX1262 &radio) {
  if (radio.startReceive() != RADIOLIB_ERR_NONE) return false;
  delay(2);
  uint32_t start = micros();
  bool clear = true;
  do {
    if (radio.getRSSI(false) >= -80) { clear = false; break; }
  } while (micros() - start < 6000);
  return radio.standby() == RADIOLIB_ERR_NONE && clear;
}
}

namespace CowlogLink {
// Building a new packet type prevents older gateways from acknowledging volatile data.
constexpr uint8_t STORED_SAMPLE=0xd6, STORED_REPLY=0xd7;
struct __attribute__((packed)) StoredReport { OtaReport frame; uint32_t ageSeconds; };
}

namespace CowlogLink {
// Only send the extension after a signed reply advertises support.
constexpr uint16_t LINK_DIAGNOSTICS = 0x4000;
struct __attribute__((packed)) PreviousTx {
  uint32_t boot, sequence, retries;
  uint8_t ack; // 0: no observation, 1: no verified ACK, 2: verified ACK
};
struct __attribute__((packed)) DiagnosticReport { StoredReport stored; PreviousTx previous; };
}

namespace CowlogLink {
// New kinds preserve all existing FIFO record sizes. Only these kinds
// split the firmware word into a build and an HDOP in hundredths.
constexpr uint8_t QUALITY_SAMPLE=0xd9, QUALITY_PROBE=0xda;
inline bool hasQuality(uint8_t kind) { return kind==QUALITY_SAMPLE || kind==QUALITY_PROBE; }
inline uint32_t buildOf(const OtaReport &f) {
  return hasQuality(f.report.sample.kind) ? f.firmware & 0xffffU : f.firmware;
}
inline uint16_t hdopOf(const OtaReport &f) {
  const auto &s=f.report.sample;
  uint16_t h=f.firmware>>16;
  return hasQuality(s.kind) && s.lat!=INT32_MIN && s.lon!=INT32_MIN &&
    s.satellites>=4 && s.satellites<=200 && h>0 && h<9900 ? h : 0;
}
inline void attachQuality(OtaReport &f, uint32_t hundredths) {
  if (f.firmware>65535 || !hundredths || hundredths>=9900) return;
  f.report.sample.kind=QUALITY_SAMPLE;
  f.firmware |= hundredths<<16;
}
}
