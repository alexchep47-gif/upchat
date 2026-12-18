// Minimal Arduino API for running the official MeshCore companion firmware as
// a Linux process (UpChat test lab). Only what the firmware actually calls.
#pragma once

#include <cstdint>
#include <cstddef>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <cstdarg>
#include <cmath>
#include <algorithm>
#include <string>

typedef bool boolean;
typedef uint8_t byte;

unsigned long millis();
unsigned long micros();
void delay(unsigned long ms);
void yield();

using std::min;
using std::max;

template <typename T, typename U, typename V>
inline auto constrain(T amt, U low, V high) -> decltype(amt + low + high) {
  return amt < low ? low : (amt > high ? high : amt);
}

long random(long max);
long random(long min, long max);
void randomSeed(unsigned long seed);

inline char* ltoa(long value, char* str, int radix) {
  char tmp[66];
  unsigned long v = (value < 0 && radix == 10) ? -(unsigned long)value : (unsigned long)value;
  int i = 0;
  do { int d = v % radix; tmp[i++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v /= radix; } while (v);
  int k = 0;
  if (value < 0 && radix == 10) str[k++] = '-';
  while (i) str[k++] = tmp[--i];
  str[k] = 0;
  return str;
}
inline char* itoa(int value, char* str, int radix) { return ltoa(value, str, radix); }

#define DEC 10
#define HEX 16
#define LOW 0
#define HIGH 1
#define INPUT 0
#define OUTPUT 1
inline void pinMode(uint8_t, uint8_t) {}
inline void digitalWrite(uint8_t, uint8_t) {}
inline int digitalRead(uint8_t) { return LOW; }
inline int analogRead(uint8_t) { return 0; }

class String {
  std::string s;
public:
  String() {}
  String(const char* c) : s(c ? c : "") {}
  String(const std::string& v) : s(v) {}
  const char* c_str() const { return s.c_str(); }
  unsigned int length() const { return (unsigned int)s.size(); }
};

class Print {
public:
  virtual ~Print() {}
  virtual size_t write(uint8_t c) = 0;
  virtual size_t write(const uint8_t* buf, size_t n) {
    size_t k = 0;
    while (k < n && write(buf[k])) k++;
    return k;
  }
  size_t write(const char* str) { return write((const uint8_t*)str, strlen(str)); }
  size_t print(const char* str) { return write(str); }
  size_t print(char c) { return write((uint8_t)c); }
  size_t print(int n, int base = DEC) { return printf(base == HEX ? "%x" : "%d", n); }
  size_t print(unsigned int n, int base = DEC) { return printf(base == HEX ? "%x" : "%u", n); }
  size_t print(long n, int base = DEC) { return printf(base == HEX ? "%lx" : "%ld", n); }
  size_t print(unsigned long n, int base = DEC) { return printf(base == HEX ? "%lx" : "%lu", n); }
  size_t print(double n, int digits = 2) { return printf("%.*f", digits, n); }
  size_t println() { return write("\n"); }
  template <typename T> size_t println(T v) { size_t k = print(v); return k + println(); }
  size_t printf(const char* fmt, ...) __attribute__((format(printf, 2, 3))) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return 0;
    if (n >= (int)sizeof(buf)) n = sizeof(buf) - 1;
    return write((const uint8_t*)buf, n);
  }
};

class Stream : public Print {
public:
  virtual int available() = 0;
  virtual int read() = 0;
  virtual int peek() { return -1; }
  virtual void flush() {}
  virtual size_t readBytes(uint8_t* buf, size_t n) {
    size_t k = 0;
    while (k < n) {
      int c = read();
      if (c < 0) break;
      buf[k++] = (uint8_t)c;
    }
    return k;
  }
  size_t readBytes(char* buf, size_t n) { return readBytes((uint8_t*)buf, n); }
  void setTimeout(unsigned long) {}
};

// Console: the firmware's debug output goes to stderr; it never reads it.
class HostConsole : public Stream {
public:
  void begin(unsigned long) {}
  int available() override { return 0; }
  int read() override { return -1; }
  size_t write(uint8_t c) override { return fwrite(&c, 1, 1, stderr); }
  size_t write(const uint8_t* b, size_t n) override { return fwrite(b, 1, n, stderr); }
  operator bool() const { return true; }
};
extern HostConsole Serial;
