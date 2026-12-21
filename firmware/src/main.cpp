// ESP32-C3 SuperMini DMX512 output node (Enttec DMX USB Pro over USB CDC).
// Outputs the last received frame continuously at 40 Hz and restores it
// from RTC memory after a software reset.

#include <Arduino.h>
#include "driver/uart.h"
#include "esp_attr.h"
#include "esp_idf_version.h"

static constexpr uart_port_t DMX_UART = UART_NUM_1;
static constexpr int DMX_TX_PIN = 1;          // MAX485 DI
static constexpr uint32_t DMX_FRAME_MS = 25;  // 40 frames per second
static constexpr int DMX_BREAK_BITS = 24;     // 24 * 4 us = 96 us break
static constexpr uint16_t DMX_SLOTS = 512;
static constexpr size_t FRAME_LEN = 1 + DMX_SLOTS;  // start code + slots

static uint8_t frame[FRAME_LEN];

// Survives watchdog/software reset (not power loss).
static constexpr uint32_t RTC_MAGIC = 0x444D5831;
RTC_NOINIT_ATTR uint32_t rtcMagic;
RTC_NOINIT_ATTR uint32_t rtcCrc;
RTC_NOINIT_ATTR uint8_t rtcFrame[FRAME_LEN];

static uint32_t crc32(const uint8_t *data, size_t len) {
  uint32_t c = 0xFFFFFFFFu;
  for (size_t i = 0; i < len; i++) {
    c ^= data[i];
    for (int b = 0; b < 8; b++)
      c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u)));
  }
  return ~c;
}

static bool rtcValid() {
  return rtcMagic == RTC_MAGIC && rtcCrc == crc32(rtcFrame, FRAME_LEN);
}

static void rtcSave() {
  memcpy(rtcFrame, frame, FRAME_LEN);
  rtcCrc = crc32(rtcFrame, FRAME_LEN);
  __sync_synchronize();
  rtcMagic = RTC_MAGIC;
}

static void dmxInit() {
  uart_config_t cfg = {};
  cfg.baud_rate = 250000;
  cfg.data_bits = UART_DATA_8_BITS;
  cfg.parity = UART_PARITY_DISABLE;
  cfg.stop_bits = UART_STOP_BITS_2;
  cfg.flow_ctrl = UART_HW_FLOWCTRL_DISABLE;
#if ESP_IDF_VERSION >= ESP_IDF_VERSION_VAL(5, 0, 0)
  cfg.source_clk = UART_SCLK_DEFAULT;
#else
  cfg.source_clk = UART_SCLK_APB;
#endif
  uart_driver_install(DMX_UART, 256, 0, 0, nullptr, 0);
  uart_param_config(DMX_UART, &cfg);
  uart_set_pin(DMX_UART, DMX_TX_PIN, UART_PIN_NO_CHANGE,
               UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE);
}

static void dmxSendFrame() {
  // Sends frame, then holds TX low for a 96 us break. The next frame
  // follows after the mark-after-break delay below.
  uart_write_bytes_with_break(DMX_UART, frame, FRAME_LEN, DMX_BREAK_BITS);
  delayMicroseconds(12);  // mark after break
}

static void sendPacket(uint8_t label, const uint8_t *payload, uint16_t len) {
  uint8_t hdr[4] = {0x7E, label, uint8_t(len & 0xFF), uint8_t(len >> 8)};
  Serial.write(hdr, sizeof(hdr));
  if (len) Serial.write(payload, len);
  uint8_t end = 0xE7;
  Serial.write(&end, 1);
  Serial.flush();
}

static void handlePacket(uint8_t label, const uint8_t *data, uint16_t len) {
  switch (label) {
    case 6:  // Output Only Send DMX Packet
      if (len >= 1 && len <= FRAME_LEN) {
        uint8_t next[FRAME_LEN] = {0};
        memcpy(next, data, len);
        memcpy(frame, next, FRAME_LEN);
        rtcSave();
      }
      break;
    case 3: {  // Get Widget Parameters
      uint8_t p[5] = {0x00, 0x01, 0x09, 0x01, 0x28};  // v1.0, 96us, 10.7us, 40pps
      sendPacket(3, p, sizeof(p));
      break;
    }
    case 10: {  // Get Widget Serial Number
      uint8_t p[4] = {0x33, 0x50, 0x53, 0x45};
      sendPacket(10, p, sizeof(p));
      break;
    }
    default:
      break;
  }
}

static constexpr size_t RX_MAX = 5 + 600;
static uint8_t rxBuf[RX_MAX];
static size_t rxLen = 0;

static void pollUsb() {
  while (Serial.available() > 0) {
    uint8_t b = uint8_t(Serial.read());
    if (rxLen == 0) {
      if (b == 0x7E) rxBuf[rxLen++] = b;
      continue;
    }
    rxBuf[rxLen++] = b;
    if (rxLen >= 4) {
      uint16_t dlen = uint16_t(rxBuf[2]) | (uint16_t(rxBuf[3]) << 8);
      if (dlen > 600) {
        rxLen = 0;
        continue;
      }
      size_t total = 4u + dlen + 1u;
      if (rxLen >= total) {
        if (rxBuf[total - 1] == 0xE7)
          handlePacket(rxBuf[1], &rxBuf[4], dlen);
        rxLen = 0;
      }
    }
  }
}

void setup() {
  Serial.setRxBufferSize(2048);  // absorb full 518-byte Enttec frames while DMX frame is sending
  Serial.begin(115200);
  memset(frame, 0, sizeof(frame));
  if (rtcValid()) memcpy(frame, rtcFrame, FRAME_LEN);
  dmxInit();
}

void loop() {
  static uint32_t nextFrameMs = 0;
  uint32_t now = millis();
  if (int32_t(now - nextFrameMs) >= 0) {
    nextFrameMs += DMX_FRAME_MS;
    if (int32_t(now - nextFrameMs) > 0) nextFrameMs = now + DMX_FRAME_MS;
    dmxSendFrame();
  }
  pollUsb();
}
