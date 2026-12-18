// Linux host for the official MeshCore companion_radio firmware.
//
//   meshcore_node --name A --dir /data/a --tcp 5000 --air 47001 --peer 47002
//
// The companion protocol is served on TCP exactly like a Wi-Fi companion
// (frames '<' len16 payload from the app, '>' len16 payload to the app, handled
// by the firmware's own ArduinoSerialInterface). Radio packets are exchanged
// with the other lab nodes over UDP on 127.0.0.1.
#include <Arduino.h>
#include <SPIFFS.h>
#include <target.h>
#include <MyMesh.h>
#include <helpers/ArduinoSerialInterface.h>

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <string>
#include <vector>

// ---------------------------------------------------------------- Arduino core
// Boot time is the first call: firmware globals read millis() while they are
// constructed, before main() runs.
static struct timespec g_start;
static bool g_started = false;
static void clock_init() {
  if (!g_started) { clock_gettime(CLOCK_MONOTONIC, &g_start); g_started = true; }
}
static uint64_t now_us() {
  clock_init();
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)(t.tv_sec - g_start.tv_sec) * 1000000ULL + (t.tv_nsec - g_start.tv_nsec) / 1000;
}
unsigned long millis() { return (unsigned long)(now_us() / 1000); }
unsigned long micros() { return (unsigned long)now_us(); }
void delay(unsigned long ms) { usleep(ms * 1000); }
void yield() {}
long random(long max) { return max <= 0 ? 0 : ::random() % max; }
long random(long lo, long hi) { return hi <= lo ? lo : lo + ::random() % (hi - lo); }
void randomSeed(unsigned long seed) { srandom((unsigned)seed); }

HostConsole Serial;

static uint32_t urandom32() {
  uint32_t v = 0;
  int fd = ::open("/dev/urandom", O_RDONLY);
  if (fd >= 0) { if (::read(fd, &v, sizeof(v)) != sizeof(v)) v = 0; ::close(fd); }
  return v ^ (uint32_t)now_us() ^ ((uint32_t)getpid() << 16);
}

// ---------------------------------------------------------------- filesystem
namespace fs {
std::string FS::path(const char* p) const { return _root + (p[0] == '/' ? "" : "/") + p; }
File FS::open(const char* p, const char* mode, bool create) {
  std::string full = path(p);
  bool write = mode && (mode[0] == 'w' || mode[0] == 'a');
  if (!write && !create) {
    struct stat st;
    if (stat(full.c_str(), &st) != 0 || !S_ISREG(st.st_mode)) return File();
  }
  if (write) {
    // SPIFFS has a flat namespace: "/identity/_main.id" needs no mkdir there.
    for (size_t i = _root.size() + 1; i < full.size(); i++)
      if (full[i] == '/') ::mkdir(full.substr(0, i).c_str(), 0755);
  }
  std::string m = write ? (mode[0] == 'a' ? "ab+" : "wb+") : "rb";
  if (mode && mode[0] == 'r' && strchr(mode, '+')) m = "rb+";
  FILE* f = fopen(full.c_str(), m.c_str());
  return f ? File(f, p) : File();
}
bool FS::exists(const char* p) { struct stat st; return stat(path(p).c_str(), &st) == 0; }
bool FS::remove(const char* p) { return ::remove(path(p).c_str()) == 0; }
bool FS::rename(const char* a, const char* b) { return ::rename(path(a).c_str(), path(b).c_str()) == 0; }
bool FS::mkdir(const char* p) { return ::mkdir(path(p).c_str(), 0755) == 0 || errno == EEXIST; }

size_t File::size() const {
  if (!_f) return 0;
  long cur = ftell(_f);
  fseek(_f, 0, SEEK_END);
  long end = ftell(_f);
  fseek(_f, cur, SEEK_SET);
  return (size_t)end;
}
int File::available() { return _f ? (int)(size() - position()) : 0; }
int File::peek() {
  if (!_f) return -1;
  int c = fgetc(_f);
  if (c == EOF) return -1;
  ungetc(c, _f);
  return c;
}

static size_t dir_bytes(const std::string& dir) {
  size_t total = 0;
  DIR* d = opendir(dir.c_str());
  if (!d) return 0;
  while (struct dirent* e = readdir(d)) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    std::string p = dir + "/" + e->d_name;
    struct stat st;
    if (stat(p.c_str(), &st) != 0) continue;
    total += S_ISDIR(st.st_mode) ? dir_bytes(p) : (size_t)st.st_size;
  }
  closedir(d);
  return total;
}
static void dir_clear(const std::string& dir) {
  DIR* d = opendir(dir.c_str());
  if (!d) return;
  while (struct dirent* e = readdir(d)) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    std::string p = dir + "/" + e->d_name;
    struct stat st;
    if (stat(p.c_str(), &st) == 0 && S_ISDIR(st.st_mode)) { dir_clear(p); rmdir(p.c_str()); }
    else unlink(p.c_str());
  }
  closedir(d);
}
size_t SPIFFSFS::usedBytes() const { return dir_bytes(_root); }
bool SPIFFSFS::format() { dir_clear(_root); return true; }
}  // namespace fs

fs::SPIFFSFS SPIFFS;

// ---------------------------------------------------------------- board + radio
HostBoard board;
UdpRadio radio_driver;
VolatileRTCClock rtc_clock;
SensorManager sensors;

static volatile bool g_reboot = false;
void HostBoard::reboot() { g_reboot = true; }

bool UdpRadio::open(uint16_t port, const std::vector<uint16_t>& peers) {
  _peers = peers;
  _sock = socket(AF_INET, SOCK_DGRAM, 0);
  if (_sock < 0) return false;
  int one = 1;
  setsockopt(_sock, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_port = htons(port);
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (bind(_sock, (sockaddr*)&a, sizeof(a)) != 0) return false;
  fcntl(_sock, F_SETFL, O_NONBLOCK);
  return true;
}

int UdpRadio::recvRaw(uint8_t* bytes, int sz) {
  if (_sending) return 0;  // half duplex, like a LoRa transceiver
  ssize_t n = recv(_sock, bytes, sz, 0);
  if (n <= 0) return 0;
  n_recv++;
  if (getenv("LAB_DEBUG")) fprintf(stderr, "[lab] rx %d bytes\n", (int)n);
  _last_snr = 9.5f;
  _last_rssi = -62.0f;
  return (int)n;
}

// LoRa time on air (Semtech AN1200.13), explicit header, CRC on, preamble 16.
uint32_t UdpRadio::getEstAirtimeFor(int len) {
  double tsym = pow(2.0, _sf) / (_bw * 1000.0) * 1000.0;
  int de = (_sf >= 11 && _bw <= 125.0f) ? 1 : 0;
  double num = 8.0 * len - 4.0 * _sf + 28 + 16;
  double payload = 8 + std::max(ceil(num / (4.0 * (_sf - 2 * de))) * (_cr), 0.0);
  double preamble = (16 + 4.25) * tsym;
  return (uint32_t)(preamble + payload * tsym);
}

float UdpRadio::packetScore(float snr, int packet_len) {
  static const float threshold[] = {-7.5f, -10.0f, -12.5f, -15.0f, -17.5f, -20.0f};
  int sf = 10;
  if (snr < threshold[sf - 7]) return 0.0f;
  float rate = (snr - threshold[sf - 7]) / 10.0f;
  float penalty = 1.0f - (packet_len / 256.0f);
  return std::max(0.0f, std::min(1.0f, rate * penalty));
}

bool UdpRadio::startSendRaw(const uint8_t* bytes, int len) {
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  for (uint16_t p : _peers) {
    a.sin_port = htons(p);
    sendto(_sock, bytes, len, 0, (sockaddr*)&a, sizeof(a));
  }
  n_sent++;
  if (getenv("LAB_DEBUG")) fprintf(stderr, "[lab] tx %d bytes, airtime %u ms\n", len, getEstAirtimeFor(len));
  _sending = true;
  _tx_until = millis() + getEstAirtimeFor(len);
  return true;
}

bool UdpRadio::isSendComplete() { return _sending && (long)(millis() - _tx_until) >= 0; }

uint32_t UdpRadio::getRngSeed() { return urandom32(); }

bool radio_init() { return true; }

mesh::LocalIdentity radio_new_identity() {
  StdRNG rng;
  rng.begin(urandom32());
  return mesh::LocalIdentity(&rng);
}

// ---------------------------------------------------------------- TCP companion port
class TcpStream : public Stream {
  int _listen = -1, _client = -1;
  uint8_t _buf[2048];
  int _len = 0, _pos = 0;
  void drop() { if (_client >= 0) { ::close(_client); _client = -1; _len = _pos = 0; fprintf(stderr, "[lab] app disconnected\n"); } }
  void fill() {
    // Like the firmware's SerialWifiInterface: a new app connection
    // replaces the current one.
    int c = accept(_listen, nullptr, nullptr);
    if (c >= 0) {
      if (_client >= 0) drop();
      int one = 1;
      setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
      fcntl(c, F_SETFL, O_NONBLOCK);
      _client = c;
      fprintf(stderr, "[lab] app connected\n");
    }
    if (_client < 0) return;
    if (_pos < _len) return;
    ssize_t n = recv(_client, _buf, sizeof(_buf), 0);
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK)) { drop(); return; }
    if (n > 0) { _len = (int)n; _pos = 0; }
  }
public:
  bool listenOn(uint16_t port) {
    _listen = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(_listen, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(_listen, (sockaddr*)&a, sizeof(a)) != 0 || listen(_listen, 4) != 0) return false;
    fcntl(_listen, F_SETFL, O_NONBLOCK);
    return true;
  }
  int available() override { fill(); return _len - _pos; }
  int read() override { fill(); return _pos < _len ? _buf[_pos++] : -1; }
  size_t write(uint8_t c) override { return write(&c, 1); }
  size_t write(const uint8_t* b, size_t n) override {
    if (_client < 0) return n;  // nobody listening: the firmware treats it as sent
    size_t off = 0;
    while (off < n) {
      ssize_t w = send(_client, b + off, n - off, MSG_NOSIGNAL);
      if (w > 0) { off += w; continue; }
      if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) { usleep(200); continue; }
      drop();
      break;
    }
    return n;
  }
};

// ---------------------------------------------------------------- firmware wiring (as examples/companion_radio/main.cpp)
StdRNG fast_rng;
SimpleMeshTables tables;
DataStore store(SPIFFS, rtc_clock);
MyMesh the_mesh(radio_driver, fast_rng, rtc_clock, tables, store);
static ArduinoSerialInterface app_interface;
static TcpStream app_stream;

static void usage() {
  fprintf(stderr, "usage: meshcore_node --dir DIR --tcp PORT --air PORT [--peer PORT]... [--name NAME]\n");
  exit(2);
}

int main(int argc, char** argv) {
  clock_init();
  signal(SIGPIPE, SIG_IGN);
  std::string dir, name;
  int tcp = 0, air = 0;
  std::vector<uint16_t> peers;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    if (i + 1 >= argc) usage();
    if (a == "--dir") dir = argv[++i];
    else if (a == "--tcp") tcp = atoi(argv[++i]);
    else if (a == "--air") air = atoi(argv[++i]);
    else if (a == "--peer") peers.push_back((uint16_t)atoi(argv[++i]));
    else if (a == "--name") name = argv[++i];
    else usage();
  }
  if (dir.empty() || !tcp || !air) usage();
  ::mkdir(dir.c_str(), 0755);
  SPIFFS.setRoot(dir);

  if (!radio_driver.open((uint16_t)air, peers)) { perror("udp"); return 1; }
  if (!app_stream.listenOn((uint16_t)tcp)) { perror("tcp"); return 1; }

  // setup(), as in the firmware
  Serial.begin(115200);
  radio_init();
  fast_rng.begin(radio_driver.getRngSeed());
  SPIFFS.begin(true);
  store.begin();
  the_mesh.begin();
  if (!name.empty() && !SPIFFS.exists("/.named")) {
    // First boot only: same effect as the app's CMD_SET_ADVERT_NAME.
    NodePrefs* prefs = the_mesh.getNodePrefs();
    strncpy(prefs->node_name, name.c_str(), sizeof(prefs->node_name) - 1);
    the_mesh.savePrefs();
    File marker = SPIFFS.open("/.named", "w", true);
  }
  the_mesh.setBLEPin(0);
  app_interface.begin(app_stream);
  the_mesh.startInterface(app_interface);
  sensors.begin();
  board.onBootComplete();
  fprintf(stderr, "[lab] MeshCore %s companion '%s' ready: tcp %d, air %d\n", FIRMWARE_VERSION,
          the_mesh.getNodeName(), tcp, air);

  // loop(), as in the firmware
  while (!g_reboot) {
    the_mesh.loop();
    sensors.loop();
    rtc_clock.tick();
    usleep(500);
  }
  fprintf(stderr, "[lab] reboot requested, exiting\n");
  return 0;
}
