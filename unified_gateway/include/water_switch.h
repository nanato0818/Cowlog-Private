#pragma once
#include <atomic>
#include <stdint.h>
namespace WaterSwitch {
// The only writer is the Cowlog interval worker. Never persist an ON grant.
// The key is published only after NVS read-back. The key itself stays local.
static std::atomic<bool> registered{false};
static std::atomic<uint32_t> revision{0};
static std::atomic<int64_t> validUntil{0};
constexpr int64_t lifetimeUs=120000000;
inline bool activeAt(int64_t now) {
  return registered.load() && now < validUntil.load();
}
inline void apply(bool enabled,uint32_t version,int64_t now) {
  if(version<revision.load())return;
  validUntil.store(enabled && registered.load() && version ? now+lifetimeUs : 0);
  revision.store(version);
}
}
