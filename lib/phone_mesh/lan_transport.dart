import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'mesh_packet.dart' show hex;
import 'phone_mesh.dart';

/// Phones on the same Wi-Fi network, or connected to one phone's hotspot:
/// each says hello by UDP broadcast every few seconds, and the phones that
/// hear each other open a TCP link. Nothing goes to the Internet.
///
/// Hello (UDP): "UPCH", version 1, peer id (8 bytes), TCP port (u16).
/// On TCP: the same hello first, then packets each preceded by their length
/// (u32, big-endian).
class LanTransport implements PhoneMeshTransport {
  LanTransport({
    this.discoveryPort = defaultDiscoveryPort,
    this.listenPort = 0,
    List<InternetAddress> Function()? targets,
    this.helloEvery = const Duration(seconds: 3),
    this.onLock,
  }) : _targets = targets;

  static const defaultDiscoveryPort = 47851;
  static const _magic = [0x55, 0x50, 0x43, 0x48]; // "UPCH"
  static const _maxPacket = 1 << 17;

  /// UDP port of the hellos (the same on every phone).
  final int discoveryPort;

  /// TCP port of the links (0: any free one, announced in the hellos).
  final int listenPort;
  final Duration helloEvery;

  /// Where hellos go; by default the broadcast addresses of this phone's
  /// networks. Tests give their own.
  final List<InternetAddress> Function()? _targets;

  /// Android only receives broadcasts while it holds a Wi-Fi lock.
  final Future<void> Function(bool on)? onLock;

  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();
  final _conns = <String, _Conn>{};
  final _manual = <(String, int)>{};
  RawDatagramSocket? _udp;
  ServerSocket? _server;
  Timer? _hello;
  Uint8List? _me;
  List<InternetAddress> _broadcasts = [];
  final _connecting = <String>{};

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;
  @override
  Stream<int> get links => _links.stream;

  bool get running => _me != null;

  /// Phones linked over the network now.
  int get linkCount => _conns.values.where((c) => c.peer != null).length;

  /// TCP port this phone listens on (to give it to another phone by hand).
  int? get port => _server?.port;

  /// This phone's addresses on its networks.
  Future<List<String>> addresses() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return [for (final i in list) for (final a in i.addresses) if (!a.isLoopback) a.address];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> start(Uint8List peerId) async {
    if (_me != null) return;
    _me = peerId;
    await onLock?.call(true);
    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, listenPort);
    } on SocketException {
      // The usual port is taken: any other one (announced in the hellos).
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
    _server!.listen((s) => _accept(s, initiatedByMe: false), onError: (Object _) {});
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true, reusePort: _reusePort);
      udp.broadcastEnabled = true;
      udp.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = udp.receive();
        if (d != null) _onHello(d.data, d.address);
      });
      _udp = udp;
    } on SocketException {
      // Another app holds the port: manual addresses still work.
    }
    await _refreshTargets();
    _sayHello();
    _hello = Timer.periodic(helloEvery, (_) async {
      await _refreshTargets();
      _sayHello();
      _connectManual();
    });
    _connectManual();
  }

  static bool get _reusePort => !kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isAndroid);

  @override
  Future<void> stop() async {
    if (_me == null) return;
    _me = null;
    _hello?.cancel();
    _udp?.close();
    _udp = null;
    await _server?.close();
    _server = null;
    for (final c in _conns.values.toList()) {
      c.socket.destroy();
    }
    _conns.clear();
    _links.add(0);
    await onLock?.call(false);
  }

  /// A phone to link to by its address (when broadcasts do not get
  /// through, as on some hotspots).
  void addManual(String host, int port) {
    _manual.add((host, port));
    _connectManual();
  }

  @override
  Future<void> send(Uint8List packet, {String? except}) async {
    final frame = Uint8List(4 + packet.length);
    ByteData.sublistView(frame).setUint32(0, packet.length);
    frame.setRange(4, frame.length, packet);
    for (final c in _conns.values.toList()) {
      if (c.peer == null || c.id == except) continue;
      try {
        c.socket.add(frame);
      } catch (_) {
        _drop(c);
      }
    }
  }

  Uint8List _helloBytes() {
    final b = BytesBuilder()
      ..add(_magic)
      ..addByte(1)
      ..add(_me!)
      ..addByte((_server?.port ?? 0) >> 8)
      ..addByte((_server?.port ?? 0) & 0xFF);
    return b.toBytes();
  }

  static (Uint8List, int)? _parseHello(Uint8List d) {
    if (d.length < 15) return null;
    for (var i = 0; i < 4; i++) {
      if (d[i] != _magic[i]) return null;
    }
    if (d[4] != 1) return null;
    return (Uint8List.fromList(d.sublist(5, 13)), d[13] << 8 | d[14]);
  }

  Future<void> _refreshTargets() async {
    if (_targets != null) {
      _broadcasts = _targets();
      return;
    }
    final out = <InternetAddress>[InternetAddress('255.255.255.255')];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (a.isLoopback) continue;
          // Phone networks and hotspots are /24 almost always.
          final p = a.rawAddress;
          out.add(InternetAddress.fromRawAddress(Uint8List.fromList([p[0], p[1], p[2], 255])));
        }
      }
    } catch (_) {}
    _broadcasts = out;
  }

  void _sayHello() {
    final udp = _udp;
    if (udp == null || _me == null) return;
    final hello = _helloBytes();
    for (final t in _broadcasts) {
      try {
        udp.send(hello, t, discoveryPort);
      } catch (_) {}
    }
  }

  void _onHello(Uint8List data, InternetAddress from) {
    final me = _me;
    final h = _parseHello(data);
    if (me == null || h == null) return;
    final (peer, port) = h;
    final id = hex(peer);
    if (id == hex(me) || port == 0) return;
    // Answer directly too: some networks pass unicast but not broadcast.
    try {
      _udp?.send(_helloBytes(), from, discoveryPort);
    } catch (_) {}
    if (_linkedTo(id) || _connecting.contains(id)) return;
    // Both phones hear each other: the smaller id dials, unless the other
    // one cannot hear this phone (then it dials after a moment).
    final dialNow = hex(me).compareTo(id) < 0;
    _connecting.add(id);
    Future<void>.delayed(dialNow ? Duration.zero : helloEvery * 2, () async {
      if (_me == null || _linkedTo(id)) {
        _connecting.remove(id);
        return;
      }
      await _dial(from.address, port);
      _connecting.remove(id);
    });
  }

  bool _linkedTo(String peer) => _conns.values.any((c) => c.peer == peer);

  void _connectManual() {
    if (_me == null) return;
    for (final (host, port) in _manual) {
      final key = '$host:$port';
      if (_conns.values.any((c) => c.dialed == key || (c.peer != null && c.host == host)) || _connecting.contains(key)) continue;
      _connecting.add(key);
      unawaited(_dial(host, port).whenComplete(() => _connecting.remove(key)));
    }
  }

  Future<void> _dial(String host, int port) async {
    try {
      final s = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
      _accept(s, initiatedByMe: true, dialed: '$host:$port');
    } catch (_) {}
  }

  void _accept(Socket s, {required bool initiatedByMe, String? dialed}) {
    if (_me == null) {
      s.destroy();
      return;
    }
    s.setOption(SocketOption.tcpNoDelay, true);
    final c = _Conn('${s.remoteAddress.address}:${s.remotePort}', s, initiatedByMe, dialed);
    _conns[c.id] = c;
    // Write errors (the other side gone) end the link, nothing more.
    unawaited(s.done.then((_) => _drop(c), onError: (Object _) => _drop(c)));
    s.add(_helloBytes());
    s.listen((chunk) => _onData(c, chunk), onDone: () => _drop(c), onError: (Object _) => _drop(c), cancelOnError: true);
    // No hello within a few seconds: not an UpChat phone.
    Timer(const Duration(seconds: 5), () {
      if (c.peer == null && _conns.containsKey(c.id)) _drop(c);
    });
  }

  void _onData(_Conn c, Uint8List chunk) {
    c.buffer.add(chunk);
    var data = c.buffer.takeBytes();
    var o = 0;
    while (true) {
      if (c.peer == null) {
        if (data.length - o < 15) break;
        final h = _parseHello(Uint8List.sublistView(data, o, o + 15));
        if (h == null) {
          _drop(c);
          return;
        }
        o += 15;
        final id = hex(h.$1);
        // Already linked to that phone: keep one link, the same on both
        // sides (the one the smaller id dialed).
        final other = _conns.values.where((x) => x != c && x.peer == id).firstOrNull;
        if (other != null) {
          final smallerDials = hex(_me!).compareTo(id) < 0;
          final keepNew = c.initiatedByMe == smallerDials;
          if (!keepNew) {
            _drop(c);
            return;
          }
          _drop(other);
        }
        c.peer = id;
        _links.add(linkCount);
        continue;
      }
      if (data.length - o < 4) break;
      final len = ByteData.sublistView(data, o, o + 4).getUint32(0);
      if (len > _maxPacket) {
        _drop(c);
        return;
      }
      if (data.length - o - 4 < len) break;
      _in.add((c.id, Uint8List.fromList(Uint8List.sublistView(data, o + 4, o + 4 + len))));
      o += 4 + len;
    }
    if (o < data.length) c.buffer.add(Uint8List.sublistView(data, o));
    data = Uint8List(0);
  }

  void _drop(_Conn c) {
    if (_conns.remove(c.id) == null) return;
    c.socket.destroy();
    if (c.peer != null) _links.add(linkCount);
  }
}

class _Conn {
  _Conn(this.id, this.socket, this.initiatedByMe, this.dialed) : host = socket.remoteAddress.address;
  final String id;
  final String host;
  final Socket socket;
  final bool initiatedByMe;

  /// "host:port" when this phone dialed a manual address.
  final String? dialed;
  String? peer;
  final buffer = BytesBuilder(copy: false);
}

/// The app listens on this port, so another phone can add it by address.
const appLanPort = 47852;

PhoneMeshTransport? makeLan({Future<void> Function(bool on)? onLock}) => LanTransport(listenPort: appLanPort, onLock: onLock);

void addLanAddress(PhoneMeshTransport t, String host, int port) {
  if (t is LanTransport) t.addManual(host, port);
}

Future<(List<String>, int?)> lanInfo(PhoneMeshTransport t) async =>
    t is LanTransport ? (await t.addresses(), t.port) : (const <String>[], null);
