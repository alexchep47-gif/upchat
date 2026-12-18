import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../mesh/transport/radio_link.dart';
import '../platform/ble_link.dart' show bleConnectError;
import 'protocol.dart';

/// GATT layout of a MeshCore companion radio (Nordic UART service): the app
/// writes frames to RX, the radio notifies frames on TX.
class MeshCoreBleUuids {
  static final service = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
  static final rx = Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e');
  static final tx = Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e');
}

/// A MeshCore companion radio over Bluetooth LE: one frame per write and per
/// notification.
class MeshCoreBleLink extends RadioLink {
  MeshCoreBleLink(this.device, {String? name}) : _name = name;

  final BluetoothDevice device;
  final String? _name;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  final _frames = StreamController<Uint8List>.broadcast();
  final _done = Completer<void>();
  bool _closing = false;

  @override
  String get label => 'Bluetooth · ${_name ?? device.platformName}';

  @override
  String get address => device.remoteId.str;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> open() async {
    try {
      await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 20), mtu: 512);
    } on FlutterBluePlusException catch (e) {
      throw RadioLinkException(bleConnectError(e.description, e.code));
    } on TimeoutException {
      throw RadioLinkException('La radio ne répond pas en Bluetooth (trop loin ou éteinte ?)');
    }
    _connSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _finish(_closing ? null : 'Bluetooth déconnecté');
    });
    try {
      final services = await device.discoverServices();
      final svc = services.where((s) => s.uuid == MeshCoreBleUuids.service).firstOrNull;
      if (svc == null) throw RadioLinkException('Cet appareil n’est pas une radio MeshCore');
      BluetoothCharacteristic? find(Guid id) => svc.characteristics.where((c) => c.uuid == id).firstOrNull;
      _rx = find(MeshCoreBleUuids.rx);
      final tx = find(MeshCoreBleUuids.tx);
      if (_rx == null || tx == null) throw RadioLinkException('Service MeshCore incomplet');
      _notifySub = tx.onValueReceived.listen((v) {
        if (v.isNotEmpty && !_frames.isClosed) _frames.add(Uint8List.fromList(v));
      });
      device.cancelWhenDisconnected(_notifySub!);
      // The radio asks for its PIN (shown on its screen, or 123456) here.
      await tx.setNotifyValue(true, timeout: 60);
    } on RadioLinkException {
      await close();
      rethrow;
    } on FlutterBluePlusException catch (e) {
      await close();
      final msg = e.description ?? '';
      if (msg.toLowerCase().contains('auth') || msg.toLowerCase().contains('bond')) {
        throw RadioLinkException('Appairage refusé : vérifie le code PIN de la radio');
      }
      throw RadioLinkException('Erreur Bluetooth : ${msg.isEmpty ? e.code : msg}');
    }
  }

  void _finish(String? reason) {
    if (_done.isCompleted) return;
    if (reason != null) closeReason = reason;
    _done.complete();
    _notifySub?.cancel();
    _connSub?.cancel();
    if (!_frames.isClosed) _frames.close();
  }

  @override
  Future<void> send(Uint8List frame) async {
    final c = _rx;
    if (c == null || device.isDisconnected) throw RadioLinkException('Bluetooth déconnecté');
    await c.write(frame, withoutResponse: false);
  }

  @override
  Future<void> close() async {
    _closing = true;
    try {
      await device.disconnect();
    } catch (_) {}
    _finish(null);
  }
}

/// A MeshCore companion radio over TCP (Wi‑Fi companion builds, or a
/// serial-to-TCP bridge): frames carry a '<'/'>' header and a length.
class MeshCoreTcpLink extends RadioLink {
  MeshCoreTcpLink(this.host, this.port, {this.connectTimeout = const Duration(seconds: 8)});

  /// Port of MeshCore's Wi‑Fi companion firmware.
  static const defaultPort = 5000;

  static MeshCoreTcpLink parse(String input) {
    final s = input.trim();
    final i = s.lastIndexOf(':');
    if (i <= 0) return MeshCoreTcpLink(s, defaultPort);
    final port = int.tryParse(s.substring(i + 1));
    if (port == null || port <= 0 || port > 65535) throw const FormatException('Port invalide (1 à 65535)');
    return MeshCoreTcpLink(s.substring(0, i), port);
  }

  final String host;
  final int port;
  final Duration connectTimeout;
  Socket? _socket;
  final _framer = McStreamFramer();
  final _frames = StreamController<Uint8List>.broadcast();
  final _done = Completer<void>();

  @override
  String get label => 'Wi‑Fi · $host';

  @override
  String get address => '$host:$port';

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> open() async {
    try {
      final s = await Socket.connect(host, port, timeout: connectTimeout);
      s.setOption(SocketOption.tcpNoDelay, true);
      _socket = s;
      s.listen(
        (data) {
          for (final f in _framer.add(data)) {
            if (!_frames.isClosed) _frames.add(f);
          }
        },
        onError: (Object e) => _finish('Connexion perdue : $e'),
        onDone: () => _finish(null),
        cancelOnError: true,
      );
    } on SocketException catch (e) {
      throw RadioLinkException('Impossible de joindre $host:$port (${e.osError?.message ?? e.message})');
    } on TimeoutException {
      throw RadioLinkException('Aucune réponse de $host:$port');
    }
  }

  void _finish(String? reason) {
    if (_done.isCompleted) return;
    if (reason != null) closeReason = reason;
    _done.complete();
    if (!_frames.isClosed) _frames.close();
  }

  @override
  Future<void> send(Uint8List frame) async {
    final s = _socket;
    if (s == null) throw RadioLinkException('Pas connecté');
    s.add(McStreamFramer.wrap(frame));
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
