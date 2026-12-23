#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>

class DistanceReader {
 public:
  static constexpr uint32_t freshMs = 2000;
  struct Reading {
    bool valid = false;
    uint16_t median = 0;
    uint16_t latest = 0;
    uint16_t spread = 0;
    uint8_t samples = 0;
    uint32_t age = 0;
  };
  struct Diagnostic {
    bool hasRaw=false, hasBytes=false, hasValid=false;
    uint16_t raw=0;
    uint32_t rawAge=0, byteAge=0, validAge=0;
    // 0 valid, 1 below range, 2 above range, 3 no bytes, 4 no fresh good frame, 5 insufficient valid samples.
    uint8_t state=3;
  };
  Diagnostic diagnostic(uint32_t now) const {
    Diagnostic d;d.hasRaw=haveRaw_;d.hasBytes=haveBytes_;d.hasValid=validFrames>0;
    d.raw=raw_;d.rawAge=uint32_t(now-lastRaw_);d.byteAge=uint32_t(now-lastByte_);d.validAge=uint32_t(now-lastValid_);
    if(!d.hasBytes||d.byteAge>freshMs)d.state=3;
    else if(!d.hasRaw||d.rawAge>freshMs)d.state=4;
    else if(d.raw==0)d.state=1;
    else if(d.raw>4500)d.state=2;
    else d.state=reading(now).valid?0:5;
    return d;
  }
  void feed(uint8_t byte, uint32_t now) {
    if (count_ && uint32_t(now - lastByte_) > 50) count_ = 0;
    lastByte_ = now;haveBytes_=true;
    if (count_ == 4) {
      std::memmove(frame_, frame_ + 1, 3);
      count_ = 3;
    }
    frame_[count_++] = byte;
    if (count_ != 4 || frame_[0] != 0xFF) return;
    if (uint8_t(frame_[0] + frame_[1] + frame_[2]) != frame_[3]) {
      ++checksumErrors;
      return;
    }
    count_ = 0;
    const uint16_t mm = uint16_t(frame_[1]) * 256 + frame_[2];
    raw_=mm;lastRaw_=now;haveRaw_=true; // Retain checksum-verified raw values for diagnostics only.
    if (mm == 0 || mm > 4500) { ++rangeErrors; return; }
    samples_[next_].value = mm;
    samples_[next_].time = now;
    samples_[next_].used = true;
    next_ = (next_ + 1) % 5;
    latest_ = mm;
    lastValid_ = now;
    ++validFrames;
  }
  Reading reading(uint32_t now) const {
    Reading result;
    uint16_t values[5];
    for (const auto &sample : samples_) {
      if (sample.used && uint32_t(now - sample.time) <= freshMs) {
        values[result.samples++] = sample.value;
      }
    }
    result.age = uint32_t(now - lastValid_);
    result.latest = latest_;
    if (result.samples < 3) return result;
    std::sort(values, values + result.samples);
    const auto n = result.samples;
    result.median = n % 2 ? values[n / 2]
        : uint16_t((uint32_t(values[n / 2 - 1]) + values[n / 2]) / 2);
    result.spread = values[n - 1] - values[0];
    result.valid = true;
    return result;
  }
  uint32_t validFrames = 0;
  uint32_t checksumErrors = 0;
  uint32_t rangeErrors = 0;
 private:
  bool haveRaw_=false,haveBytes_=false;
  uint16_t raw_=0;
  uint32_t lastRaw_=0;
  struct Sample { uint16_t value = 0; uint32_t time = 0; bool used = false; };
  Sample samples_[5];
  uint8_t next_ = 0;
  uint8_t frame_[4] = {};
  uint8_t count_ = 0;
  uint32_t lastByte_ = 0;
  uint32_t lastValid_ = 0;
  uint16_t latest_ = 0;
};
