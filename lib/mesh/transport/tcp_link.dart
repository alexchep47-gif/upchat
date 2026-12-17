import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'radio_link.dart';
import 'stream_framing.dart';

/// Link to a radio reachable over the local network (Wi‑Fi / Ethernet
/// radios, or a Linux node) on the API port, 4403 by default.
class TcpRadioLink extends RadioLink {
  TcpRadioLink(this.host, {this.port = defaultPort, this.connectTimeout = const Duration(seconds: 8)});

  static const int defaultPort = 4403;

  final String host;
  final int port;
  final Duration connectTimeout;

  Socket? _socket;
  final _frames = StreamController<Uint8List>.broadcast();
  final _done = Completer<void>();
  final _deframer = StreamDeframer();

  @override
  String get label => 'Wi‑Fi · $host';

  @override
  String get address => port == defaultPort ? host : '$host:$port';

  /// Parses "host" or "host:port" (IPv4 or DNS name). Throws a
  /// [FormatException] with a French message on anything else.
  static TcpRadioLink parse(String input) {
    final s = input.trim();
    var host = s;
    var port = defaultPort;
    final idx = s.lastIndexOf(':');
    if (idx >= 0) {
      host = s.substring(0, idx);
      final p = int.tryParse(s.substring(idx + 1));
      if (p == null || p <= 0 || p > 65535) {
        throw const FormatException('Port invalide (1 à 65535)');
      }
      port = p;
    }
    if (!_hostPattern.hasMatch(host)) {
      throw const FormatException('Adresse invalide');
    }
    return TcpRadioLink(host, port: port);
  }

  static final _hostPattern = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*$');

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> open() async {
    try {
      final socket = await Socket.connect(host, port, timeout: connectTimeout);
      socket.setOption(SocketOption.tcpNoDelay, true);
      _socket = socket;
      socket.listen(
        (data) {
          for (final f in _deframer.add(data)) {
            _frames.add(f);
          }
        },
        onError: (Object e) => _finish(e),
        onDone: () => _finish(null),
        cancelOnError: true,
      );
    } on SocketException catch (e) {
      throw RadioLinkException(
        'Impossible de joindre $host:$port (${e.osError?.message ?? e.message})',
      );
    } on TimeoutException {
      throw RadioLinkException('Aucune réponse de $host:$port');
    }
  }

  void _finish(Object? error) {
    if (!_done.isCompleted) {
      if (error != null) closeReason = 'Connexion perdue : $error';
      _done.complete();
    }
    if (!_frames.isClosed) _frames.close();
  }

  @override
  Future<void> send(Uint8List toRadio) async {
    final s = _socket;
    if (s == null) throw RadioLinkException('Pas connecté');
    s.add(StreamFraming.wrap(toRadio));
    await s.flush();
  }

  @override
  Future<void> close() async {
    final s = _socket;
    _socket = null;
    if (s != null) {
      try {
        await s.close();
      } catch (_) {}
      s.destroy();
    }
    _finish(null);
  }
}
