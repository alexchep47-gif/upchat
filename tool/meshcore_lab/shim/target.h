// Board definition for the Linux build of the MeshCore companion firmware.
// The radio is a real packet transport (UDP between lab nodes) that stands in
// for LoRa air: the firmware sends and receives its exact over-the-air bytes.
#pragma once

#include <Mesh.h>
#include <helpers/ArduinoHelpers.h>
#include <helpers/SensorManager.h>
#include <vector>

class HostBoard : public mesh::MainBoard {
public:
  uint16_t getBattMilliVolts() override { return 4100; }
  float getMCUTemperature() override { return 31.5f; }
  const char* getManufacturerName() const override { return "UpChat lab (Linux)"; }
  void reboot() override;
  void powerOff() override { reboot(); }
  uint8_t getStartupReason() const override { return 0; }
  template <typename T> void attachDynamicPrefs(T*) {}  // same no-op as ESP32Board
};

class UdpRadio : public mesh::Radio {
  int _sock = -1;
  std::vector<uint16_t> _peers;
  float _freq = 869.525f, _bw = 250.0f;
  uint8_t _sf = 11, _cr = 5;
  int8_t _tx_power = 22;
  unsigned long _tx_until = 0;
  bool _sending = false;
  float _last_snr = 0, _last_rssi = 0;
  uint32_t n_recv = 0, n_sent = 0;
  bool _boosted = false;
public:
  bool open(uint16_t port, const std::vector<uint16_t>& peers);
  int recvRaw(uint8_t* bytes, int sz) override;
  uint32_t getEstAirtimeFor(int len_bytes) override;
  float packetScore(float snr, int packet_len) override;
  bool startSendRaw(const uint8_t* bytes, int len) override;
  bool isSendComplete() override;
  void onSendFinished() override { _sending = false; }
  bool isInRecvMode() const override { return !_sending; }
  float getLastRSSI() const override { return _last_rssi; }
  float getLastSNR() const override { return _last_snr; }

  // RadioLibWrapper-compatible API used by the companion firmware.
  void setParams(float freq, float bw, uint8_t sf, uint8_t cr) { _freq = freq; _bw = bw; _sf = sf; _cr = cr; }
  void setTxPower(int8_t dbm) { _tx_power = dbm; }
  uint32_t getPacketsRecv() const { return n_recv; }
  uint32_t getPacketsRecvErrors() const { return 0; }
  uint32_t getPacketsSent() const { return n_sent; }
  bool getRxBoostedGainMode() const { return _boosted; }
  bool setRxBoostedGainMode(bool on) { _boosted = on; return true; }
  uint32_t getRngSeed();
};

extern HostBoard board;
extern UdpRadio radio_driver;
extern VolatileRTCClock rtc_clock;
extern SensorManager sensors;

bool radio_init();
mesh::LocalIdentity radio_new_identity();
