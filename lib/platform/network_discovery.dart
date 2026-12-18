import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../mesh/proto/messages.dart';
import '../mesh/transport/stream_framing.dart';
import '../mesh/transport/tcp_link.dart';
import '../meshcore/links.dart';
import '../meshcore/protocol.dart';
import 'radio_family.dart';

/// A radio answering on the local network.
class NetworkRadio {
  const NetworkRadio({
    required this.host,
    this.port = TcpRadioLink.defaultPort,
    this.name,
    required this.via,
    this.family = RadioFamily.meshtastic,
  });
  final String host;
  final int port;
  final RadioFamily family;

  /// Name announced on the network (mDNS), if any.
  final String? name;

  /// How it was found: 'mdns' or 'scan'.
  final String via;

  /// Text to give [TcpRadioLink.parse] or [MeshCoreTcpLink.parse].
  String get address {
    final def = family == RadioFamily.meshcore ? MeshCoreTcpLink.defaultPort : TcpRadioLink.defaultPort;
    return port == def ? host : '$host:$port';
  }
}

/// Finds radios on the Wi‑Fi network: names announced over mDNS
/// (`_meshtastic._tcp` and `_meshcore._tcp`, Android NsdManager) and a sweep
/// of the phone's /24 subnet on the Meshtastic API port and the MeshCore
/// companion port. Every hit is checked by asking it who it is: only devices
/// that answer with a real radio frame are listed (mDNS announcements
/// excepted: they are radios by definition).
class NetworkRadioFinder {
  NetworkRadioFinder({
    this.port = TcpRadioLink.defaultPort,
    this.meshCorePort = MeshCoreTcpLink.defaultPort,
    this.connectTimeout = const Duration(milliseconds: 700),
    this.answerTimeout = const Duration(seconds: 4),
    this.parallel = 48,
    Future<List<NetworkRadio>> Function(Duration)? mdns,
    Future<List<NetworkRadio>> Function(Duration)? meshCoreMdns,
    Future<List<InternetAddress>> Function()? localAddresses,
  })  : _mdns = mdns ?? ((w) => _platformMdns(w, RadioFamily.meshtastic)),
        _mcMdns = meshCoreMdns ?? (mdns == null ? (w) => _platformMdns(w, RadioFamily.meshcore) : (_) async => const []),
        _local = localAddresses ?? _localIPv4;

  final int port;

  /// Port of MeshCore Wi‑Fi companions; 0 skips them.
  final int meshCorePort;
  final Duration connectTimeout;
  final Duration answerTimeout;
  final int parallel;
  final Future<List<NetworkRadio>> Function(Duration) _mdns;
  final Future<List<NetworkRadio>> Function(Duration) _mcMdns;
  final Future<List<InternetAddress>> Function() _local;

  /// The address a radio in access-point mode gives itself.
  static const accessPointAddress = '192.168.42.1';

  bool _stopped = false;

  /// "host:port" of radios this phone is connected to: not probed, since a
  /// MeshCore companion drops its current app for a new connection.
  Set<String> inUse = {};

  void stop() => _stopped = true;

  /// Streams the radios found, as they are confirmed. Closes when the
  /// search is over.
  Stream<NetworkRadio> search({Duration mdnsWindow = const Duration(seconds: 4)}) {
    final out = StreamController<NetworkRadio>();
    final seen = <String>{};
    void found(NetworkRadio r) {
      if (out.isClosed || !seen.add('${r.family.name}|${r.address}')) return;
      out.add(r);
    }

    out.onListen = () async {
      _stopped = false;
      // A radio announcing "_meshtastic._tcp" is listed without being
      // probed: a radio serves one API client at a time and a probe would
      // drop a phone already connected to it.
      Future<void> announced(Future<List<NetworkRadio>> list) => list.then((list) {
            for (final r in list) {
              if (!_stopped) found(r);
            }
          }).catchError((_) {});
      final mdns = Future.wait([announced(_mdns(mdnsWindow)), announced(_mcMdns(mdnsWindow))]);
      final hosts = candidateHosts(await _local().catchError((_) => <InternetAddress>[]));
      final targets = [
        for (final h in hosts) ...[
          (h, port, RadioFamily.meshtastic),
          if (meshCorePort > 0) (h, meshCorePort, RadioFamily.meshcore),
        ],
      ];
      var next = 0;
      Future<void> worker() async {
        while (!_stopped && next < targets.length) {
          final (host, p, family) = targets[next++];
          if (inUse.contains('$host:$p')) continue;
          final ok = family == RadioFamily.meshcore ? await probeMeshCore(host, p) : await probe(host, p);
          if (ok) found(NetworkRadio(host: host, port: p, via: 'scan', family: family));
        }
      }

      await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
      await mdns;
      if (!out.isClosed) await out.close();
    };
    out.onCancel = stop;
    return out.stream;
  }

  /// Hosts to try, most likely first: the radio access point, each subnet's
  /// router-side addresses, then the rest of each /24. The phone's own
  /// addresses are skipped.
  static List<String> candidateHosts(List<InternetAddress> local) {
    final mine = {for (final a in local) a.address};
    final out = <String>[];
    final seen = <String>{};
    void add(String h) {
      if (!mine.contains(h) && seen.add(h)) out.add(h);
    }

    final prefixes = <String>[];
    for (final a in local) {
      if (a.type != InternetAddressType.IPv4 || !isPrivate(a)) continue;
      final p = a.rawAddress;
      final prefix = '${p[0]}.${p[1]}.${p[2]}';
      if (!prefixes.contains(prefix)) prefixes.add(prefix);
    }
    if (prefixes.contains('192.168.42')) add(accessPointAddress);
    for (final prefix in prefixes) {
      for (final last in const [1, 2, 254]) {
        add('$prefix.$last');
      }
    }
    for (final prefix in prefixes) {
      for (var i = 1; i < 255; i++) {
        add('$prefix.$i');
      }
    }
    if (!seen.contains(accessPointAddress)) add(accessPointAddress);
    return out;
  }

  /// Private (RFC 1918) IPv4 address: only those subnets are swept.
  static bool isPrivate(InternetAddress a) {
    if (a.type != InternetAddressType.IPv4) return false;
    final p = a.rawAddress;
    return p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] <= 31) || (p[0] == 192 && p[1] == 168);
  }

  /// True if [host]:[port] answers like a radio: it accepts the connection
  /// and replies to a configuration request with a framed radio message.
  Future<bool> probe(String host, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: connectTimeout);
    } catch (_) {
      return false;
    }
    final answered = Completer<bool>();
    final deframer = StreamDeframer();
    final sub = socket.listen(
      (data) {
        for (final f in deframer.add(data)) {
          if (_looksLikeFromRadio(f) && !answered.isCompleted) answered.complete(true);
        }
      },
      onError: (Object _) {
        if (!answered.isCompleted) answered.complete(false);
      },
      onDone: () {
        if (!answered.isCompleted) answered.complete(false);
      },
      cancelOnError: true,
    );
    try {
      socket.add(StreamFraming.wrap(ToRadio.wantConfig(0x55504348).encode()));
      await socket.flush();
      final ok = await answered.future.timeout(answerTimeout, onTimeout: () => false);
      if (ok) {
        // Tell the radio this short session is over.
        socket.add(StreamFraming.wrap(ToRadio.disconnect().encode()));
        await socket.flush().catchError((_) {});
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      await sub.cancel();
      socket.destroy();
    }
  }

  /// True if [host]:[port] answers like a MeshCore companion: a device
  /// query gets a framed DEVICE_INFO back.
  Future<bool> probeMeshCore(String host, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: connectTimeout);
    } catch (_) {
      return false;
    }
    final answered = Completer<bool>();
    final framer = McStreamFramer();
    final sub = socket.listen(
      (data) {
        for (final f in framer.add(data)) {
          if (f.isNotEmpty && f[0] == McResp.deviceInfo && !answered.isCompleted) answered.complete(true);
        }
      },
      onError: (Object _) {
        if (!answered.isCompleted) answered.complete(false);
      },
      onDone: () {
        if (!answered.isCompleted) answered.complete(false);
      },
      cancelOnError: true,
    );
    try {
      socket.add(McStreamFramer.wrap(McCommands.deviceQuery()));
      await socket.flush();
      return await answered.future.timeout(answerTimeout, onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      await sub.cancel();
      socket.destroy();
    }
  }

  static bool _looksLikeFromRadio(Uint8List frame) {
    try {
      FromRadio.decode(frame);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<List<InternetAddress>> _localIPv4() async {
    final out = <InternetAddress>[];
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      out.addAll(i.addresses.where((a) => !a.isLoopback));
    }
    return out;
  }

  static const _channel = MethodChannel('upchat/platform');

  static Future<List<NetworkRadio>> _platformMdns(Duration window, RadioFamily family) async {
    if (kIsWeb || !Platform.isAndroid) return const [];
    final meshcore = family == RadioFamily.meshcore;
    final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'discoverRadios',
      {'timeoutMs': window.inMilliseconds, 'service': meshcore ? '_meshcore._tcp' : '_meshtastic._tcp'},
    );
    return [
      for (final m in raw ?? const <Map<Object?, Object?>>[])
        if (m['host'] is String)
          NetworkRadio(
            host: m['host']! as String,
            port: (m['port'] as int?) ?? (meshcore ? MeshCoreTcpLink.defaultPort : TcpRadioLink.defaultPort),
            name: m['name'] as String?,
            via: 'mdns',
            family: family,
          ),
    ];
  }
}
