#pragma once
#include <ArduinoJson.h>
#include "water_model.h"
namespace Water {
inline bool acceptedResponse(int code, const char *text, size_t length) {
  if(code<200 || code>=300 || length>4096) return false;
  JsonDocument result;
  return !deserializeJson(result,text,length) && result["accepted"].is<bool>() && result["accepted"].as<bool>();
}
inline bool validPacket(JsonVariantConst value) {
  if (!value.is<JsonObjectConst>() || !value["t"].isNull()) return false;
  if (!value["v"].is<unsigned>() || value["v"].as<unsigned>() != VERSION ||
      !value["n"].is<unsigned>() || !sensorCount(value["n"].as<unsigned>()) ||
      !value["b"].is<uint32_t>() || !value["q"].is<uint32_t>() || !value["q"].as<uint32_t>()) return false;
  const unsigned node=value["n"];
  const auto sensors=value["s"].as<JsonArrayConst>();
  if (sensors.size()!=sensorCount(node)) return false;
  unsigned seen=0;
  for (JsonObjectConst s:sensors) {
    if (!s["i"].is<unsigned>() || !tankFor(node,s["i"].as<unsigned>()) || !s["ok"].is<bool>()) return false;
    const unsigned bit=1u<<s["i"].as<unsigned>();
    if (seen&bit) return false;
    seen|=bit;
    if (s["ok"].as<bool>()) {
      if (!s["d"].is<unsigned>() || s["d"].as<unsigned>()<1 || s["d"].as<unsigned>()>4500 ||
          !s["a"].is<unsigned>() || s["a"].as<unsigned>()>MAX_SAMPLE_AGE_MS ||
          !s["k"].is<unsigned>() || s["k"].as<unsigned>()<3 || s["k"].as<unsigned>()>5 ||
          !s["r"].is<unsigned>() || s["r"].as<unsigned>()>4499) return false;
    } else if (!s["d"].isNull()) return false;
  }
  return true;
}
}
