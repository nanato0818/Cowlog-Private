#pragma once
#include <stdint.h>
namespace Maintenance {
struct Command {
  uint32_t issued=0, boot=0;
  bool reboot=false;
  bool allowed(uint32_t current, uint32_t done, int64_t now) const {
    return boot==current && issued>done && now>=issued && now<int64_t(issued)+120;
  }
};
}
