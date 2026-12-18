#pragma once
#include <FS.h>

namespace fs {
class SPIFFSFS : public FS {
public:
  bool begin(bool formatOnFail = false) { (void)formatOnFail; return true; }
  bool format();
  size_t totalBytes() const { return 1024 * 1024; }
  size_t usedBytes() const;
};
}  // namespace fs

extern fs::SPIFFSFS SPIFFS;
