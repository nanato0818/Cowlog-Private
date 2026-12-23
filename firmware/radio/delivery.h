#pragma once
#include <stdint.h>

// A flash slot can be reused. Never retire a slot by index alone.
struct DeliveryId {
  uint64_t order = 0;
  unsigned slot = 0;
};

// One durable write before radio transmission. When the ring is blocked by a
// live sector, still try the fresh sample directly; do not erase unacked data.
template<class Queue, class Sample, class Send, class Pause>
bool sendCycle(Queue &queue, const Sample &fresh, bool online, Send send, Pause pause) {
  DeliveryId id;
  bool saved = queue.push(fresh, &id);
  if (!online || !send(fresh)) return saved;
  if (saved && !queue.retire(id)) return true;
  for (unsigned i=0; i<2 && queue.count(); ++i) {
    Sample old;
    if (!queue.peek(old)) break;
    pause();
    if (!send(old) || !queue.pop()) break;
  }
  return true;
}

// One pending fast-path ticket per collar. Every other report remains in
// the journal. Reconstruct from live entries on boot, regardless of wrap.
template<unsigned N>
class LatestFirst {
  struct Slot {
    uint64_t mac = 0;
    int64_t stamp = 0;
    DeliveryId id{};
    bool pending = false;
  } slots[N];
  unsigned cursor = 0, burst = 0;
 public:
  void observe(uint64_t mac, int64_t stamp, DeliveryId id) {
    if (!mac || !stamp) return;
    for (auto &s:slots) {
      if (s.mac && s.mac!=mac) continue;
      if (!s.mac || stamp>s.stamp || (stamp==s.stamp && id.order>s.id.order))
        s={mac,stamp,id,true};
      return;
    }
    // Additional devices still have FIFO delivery.
  }
  bool select(DeliveryId &id) {
    // Force history progress even if new reports arrive continuously.
    if (burst>=N) { burst=0; return false; }
    for (unsigned i=0;i<N;++i) {
      auto &s=slots[cursor];
      cursor=(cursor+1)%N;
      if (!s.pending) continue;
      id=s.id; ++burst; return true;
    }
    burst=0; return false;
  }
  void complete(DeliveryId id) {
    for (auto &s:slots) if (s.pending && s.id.order==id.order && s.id.slot==id.slot)
      s.pending=false;
  }
};
