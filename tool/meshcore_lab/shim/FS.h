// Filesystem used by the companion firmware, backed by a real host directory.
#pragma once
#include <Arduino.h>
#include <string>

namespace fs {

class File : public Stream {
  FILE* _f = nullptr;
  std::string _name;
public:
  File() {}
  File(FILE* f, const std::string& name) : _f(f), _name(name) {}
  File(const File& o) = delete;
  File& operator=(const File& o) = delete;
  File(File&& o) noexcept : _f(o._f), _name(o._name) { o._f = nullptr; }
  File& operator=(File&& o) noexcept {
    if (this != &o) { close(); _f = o._f; _name = o._name; o._f = nullptr; }
    return *this;
  }
  ~File() { close(); }
  operator bool() const { return _f != nullptr; }
  void close() { if (_f) { fclose(_f); _f = nullptr; } }
  size_t size() const;
  bool seek(uint32_t pos) { return _f && fseek(_f, (long)pos, SEEK_SET) == 0; }
  size_t position() const { return _f ? (size_t)ftell(_f) : 0; }
  const char* name() const { return _name.c_str(); }
  bool isDirectory() const { return false; }
  File openNextFile() { return File(); }  // directory listing: debug console only
  int available() override;
  int read() override { if (!_f) return -1; int c = fgetc(_f); return c == EOF ? -1 : c; }
  int peek() override;
  size_t read(uint8_t* buf, size_t n) { return _f ? fread(buf, 1, n, _f) : 0; }
  size_t readBytes(uint8_t* buf, size_t n) override { return read(buf, n); }
  size_t write(uint8_t c) override { return _f ? fwrite(&c, 1, 1, _f) : 0; }
  size_t write(const uint8_t* b, size_t n) override { return _f ? fwrite(b, 1, n, _f) : 0; }
  void flush() override { if (_f) fflush(_f); }
};

class FS {
protected:
  std::string _root;
  std::string path(const char* p) const;
public:
  void setRoot(const std::string& root) { _root = root; }
  File open(const char* path, const char* mode = "r", bool create = false);
  bool exists(const char* path);
  bool remove(const char* path);
  bool rename(const char* from, const char* to);
  bool mkdir(const char* path);
};

}  // namespace fs

using fs::File;
