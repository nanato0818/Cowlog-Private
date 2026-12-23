#pragma once
#include <cstdint>

namespace Water {
enum class DebugAction { Ignore, Start, Stop, CancelPending };

// Called only after the authenticated command matches this boot and packet.
// "seen" is durable, while a deadline belongs only to this execution.
inline DebugAction debugAction(uint32_t seen, uint64_t deadline, uint64_t now,
                               uint32_t requested, uint32_t seconds) {
  if (seconds > 900 || requested < seen) return DebugAction::Ignore;
  if (seconds == 0) {
    if (requested > seen) return DebugAction::CancelPending;
    return deadline ? DebugAction::Stop : DebugAction::Ignore;
  }
  if (requested == seen || now < deadline) return DebugAction::Ignore;
  return DebugAction::Start;
}
}
