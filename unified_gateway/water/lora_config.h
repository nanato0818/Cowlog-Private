#pragma once
#include "power.h"

#include <Arduino.h>
#include <RadioLib.h>
#include <SPI.h>

namespace CowlogLoRa {

// SKU 113010003のWio-SX1262を、XIAOの左右14ピンへ
// 接続した場合のピン配置。
constexpr int CS_PIN = D4;
constexpr int DIO1_PIN = D1;
constexpr int RESET_PIN = D2;
constexpr int BUSY_PIN = D3;
constexpr int RF_SWITCH_PIN = D5;
constexpr int SCK_PIN = 7;
constexpr int MISO_PIN = 8;
constexpr int MOSI_PIN = 9;
// D4/D5はLoRa専用。外付けOLEDはS3 PlusのD11/D12を使用する。

// 親機と子機で、以下の値を必ず一致させる。
constexpr float FREQUENCY_MHZ = 920.6;
constexpr float BANDWIDTH_KHZ = 125.0;
constexpr uint8_t SPREADING_FACTOR = 9;
constexpr uint8_t CODING_RATE = 7;
constexpr uint8_t SYNC_WORD = 0x12;
constexpr int8_t TX_POWER_DBM = Unified::MaxPower;
constexpr uint16_t PREAMBLE_LENGTH = 8;
constexpr float TCXO_VOLTAGE = 1.8;

inline int begin(SX1262 &radio) {
  Serial.println("LoRa SPIを開始します");
  Serial.printf("CS=%d DIO1=%d RESET=%d BUSY=%d RF_SW=%d\n",
                CS_PIN, DIO1_PIN, RESET_PIN, BUSY_PIN, RF_SWITCH_PIN);
  Serial.printf("SCK=%d MISO=%d MOSI=%d\n", SCK_PIN, MISO_PIN, MOSI_PIN);

  pinMode(CS_PIN, OUTPUT);
  digitalWrite(CS_PIN, HIGH);
  pinMode(DIO1_PIN, INPUT_PULLDOWN);
  pinMode(BUSY_PIN, INPUT_PULLDOWN);
  pinMode(RESET_PIN, OUTPUT);

  digitalWrite(RESET_PIN, LOW);
  delay(50);
  digitalWrite(RESET_PIN, HIGH);
  delay(200);

  Serial.printf("RESET後のBUSY=%d\n", digitalRead(BUSY_PIN));
  const uint32_t busyWaitStarted = millis();
  while (digitalRead(BUSY_PIN) == HIGH &&
         millis() - busyWaitStarted < 2000) {
    delay(10);
  }
  if (digitalRead(BUSY_PIN) == HIGH) {
    Serial.println("SX1262のBUSYがHIGHのままです。ピン配置または接続を確認してください。");
    return -1000;
  }

  SPI.begin(SCK_PIN, MISO_PIN, MOSI_PIN, CS_PIN);

  // Wio-SX1262の外部RFスイッチはD5で制御する。
  // RX時はHIGH、TX時はLOWとなるよう、RX Enableとして登録する。
  radio.setRfSwitchPins(RF_SWITCH_PIN, RADIOLIB_NC);

  Serial.println("SX1262を初期化しています...");
  const int state = radio.begin(
      FREQUENCY_MHZ,
      BANDWIDTH_KHZ,
      SPREADING_FACTOR,
      CODING_RATE,
      SYNC_WORD,
      TX_POWER_DBM,
      PREAMBLE_LENGTH,
      TCXO_VOLTAGE);
  Serial.printf("SX1262初期化結果: %d\n", state);
  return state;
}

inline void printSettings() {
  Serial.println("LoRa初期化成功");
  Serial.printf("周波数: %.1f MHz\n", FREQUENCY_MHZ);
  Serial.printf("帯域幅: %.1f kHz / SF: %u / CR: 4/%u\n",
                BANDWIDTH_KHZ, SPREADING_FACTOR, CODING_RATE);
  Serial.printf("送信出力: %d dBm\n", TX_POWER_DBM);
}

}  // namespace CowlogLoRa
