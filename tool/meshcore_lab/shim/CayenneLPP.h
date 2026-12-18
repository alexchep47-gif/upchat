// Cayenne LPP encoder (same wire format as electroniccats/CayenneLPP) limited
// to the fields the companion firmware fills in.
#pragma once
#include <Arduino.h>

#define LPP_DIGITAL_INPUT 0
#define LPP_ANALOG_INPUT 2
#define LPP_TEMPERATURE 103
#define LPP_RELATIVE_HUMIDITY 104
#define LPP_BAROMETRIC_PRESSURE 115
#define LPP_VOLTAGE 116
#define LPP_GPS 136

class CayenneLPP {
  uint8_t* _buf;
  uint8_t _max, _len;
  bool room(uint8_t n) { return _len + n <= _max; }
  uint8_t put(uint8_t ch, uint8_t type, int32_t v, uint8_t bytes) {
    if (!room(2 + bytes)) return 0;
    _buf[_len++] = ch;
    _buf[_len++] = type;
    for (int i = bytes - 1; i >= 0; i--) _buf[_len++] = (uint8_t)(v >> (8 * i));
    return _len;
  }
public:
  explicit CayenneLPP(uint8_t size) : _max(size), _len(0) { _buf = new uint8_t[size]; }
  ~CayenneLPP() { delete[] _buf; }
  void reset() { _len = 0; }
  uint8_t getSize() const { return _len; }
  uint8_t* getBuffer() { return _buf; }
  uint8_t addVoltage(uint8_t ch, float v) { return put(ch, LPP_VOLTAGE, (int32_t)lroundf(v * 100), 2); }
  uint8_t addTemperature(uint8_t ch, float c) { return put(ch, LPP_TEMPERATURE, (int32_t)lroundf(c * 10), 2); }
  uint8_t addRelativeHumidity(uint8_t ch, float h) { return put(ch, LPP_RELATIVE_HUMIDITY, (int32_t)lroundf(h * 2), 1); }
  uint8_t addBarometricPressure(uint8_t ch, float p) { return put(ch, LPP_BAROMETRIC_PRESSURE, (int32_t)lroundf(p * 10), 2); }
  uint8_t addGPS(uint8_t ch, float lat, float lon, float alt) {
    if (!room(11)) return 0;
    put(ch, LPP_GPS, (int32_t)lroundf(lat * 10000), 3);
    int32_t lo = (int32_t)lroundf(lon * 10000), al = (int32_t)lroundf(alt * 100);
    for (int i = 2; i >= 0; i--) _buf[_len++] = (uint8_t)(lo >> (8 * i));
    for (int i = 2; i >= 0; i--) _buf[_len++] = (uint8_t)(al >> (8 * i));
    return _len;
  }
};
