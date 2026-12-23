#pragma once
#include <RadioLib.h>

// RadioLib 7.8.1's SX126x TX launch waits for BUSY without a deadline.
// Preserve its setup and RX path, but let the caller recover from a stuck pin.
class CowlogRadio : public SX1262 {
 public:
  using SX1262::SX1262;
  int16_t launchMode() override {
    if (stagedMode != RADIOLIB_RADIO_MODE_TX) return SX1262::launchMode();
    Module *module=getMod();
    module->setRfSwitchState(txMode);
    int16_t rc=setTx(RADIOLIB_SX126X_TX_TIMEOUT_NONE);
    stagedMode=RADIOLIB_RADIO_MODE_NONE;
    if (rc!=RADIOLIB_ERR_NONE) return rc;
    const uint32_t start=millis();
    while (module->hal->digitalRead(module->getGpio())) {
      if (uint32_t(millis()-start)>=100) return RADIOLIB_ERR_SPI_CMD_TIMEOUT;
      delay(1);
    }
    return RADIOLIB_ERR_NONE;
  }
};
