import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../mesh/transport/radio_link.dart';

/// GATT layout of the radio client API over Bluetooth LE.
class MeshBleUuids {
  static final service = Guid('6ba1b218-15a8-461f-9fa8-5dcae273eafd');
  static final toRadio = Guid('f75c76d2-129e-4dad-a1dd-7866124401e7');
  static final fromRadio = Guid('2c55e69e-4993-11ed-b878-0242ac120002');
  static final fromNum = Guid('ed9da18b-a800-4f66-a670-aa7547e34453');
}

/// FlutterBluePlus is used under its non-profit licence (personal project).
const _fbpLicense = License.nonprofit;

/// Link to a radio over Bluetooth LE.
///
/// Protocol: write `ToRadio` protobufs to the ToRadio characteristic; read
/// the FromRadio characteristic repeatedly until it returns an empty value;
/// the FromNum characteristic notifies when new data is waiting. Pairing
/// (PIN shown on the radio screen, 123456 by default) is triggered by
/// Android the first time an encrypted characteristic is read.
class BleRadioLink extends RadioLink {
  BleRadioLink(this.device, {String? name}) : _name = name;

  final BluetoothDevice device;
  final String? _name;

  BluetoothCharacteristic? _toRadio;
  BluetoothCharacteristic? _fromRadio;
  BluetoothCharacteristic? _fromNum;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _notifySub;
  final _frames = StreamController<Uint8List>.broadcast();
  final _done = Completer<void>();
  bool _draining = false;
  bool _drainAgain = false;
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
      await device.connect(license: _fbpLicense, timeout: const Duration(seconds: 20), mtu: 512);
    } on FlutterBluePlusException catch (e) {
      throw RadioLinkException('Connexion Bluetooth impossible : ${e.description ?? e.code}');
    } on TimeoutException {
      throw RadioLinkException('La radio ne répond pas en Bluetooth (trop loin ou éteinte ?)');
    }
    _connSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) {
        _finish(_closing ? null : 'Bluetooth déconnecté');
      }
    });
    try {
      final services = await device.discoverServices();
      final svc = services.where((s) => s.uuid == MeshBleUuids.service).firstOrNull;
      if (svc == null) {
        throw RadioLinkException('Cet appareil n’est pas une radio compatible');
      }
      BluetoothCharacteristic? find(Guid id) =>
          svc.characteristics.where((c) => c.uuid == id).firstOrNull;
      _toRadio = find(MeshBleUuids.toRadio);
      _fromRadio = find(MeshBleUuids.fromRadio);
      _fromNum = find(MeshBleUuids.fromNum);
      if (_toRadio == null || _fromRadio == null) {
        throw RadioLinkException('Service radio incomplet');
      }
      if (_fromNum != null) {
        _notifySub = _fromNum!.onValueReceived.listen((_) => poll());
        device.cancelWhenDisconnected(_notifySub!);
        // Subscribing to an encrypted characteristic triggers pairing.
        await _fromNum!.setNotifyValue(true, timeout: 60);
      }
    } on RadioLinkException {
      await close();
      rethrow;
    } on FlutterBluePlusException catch (e) {
      await close();
      final msg = e.description ?? '';
      if (msg.toLowerCase().contains('auth') || msg.toLowerCase().contains('bond')) {
        throw RadioLinkException('Appairage refusé : vérifie le code PIN affiché sur la radio');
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
  Future<void> send(Uint8List toRadio) async {
    final c = _toRadio;
    if (c == null || device.isDisconnected) throw RadioLinkException('Bluetooth déconnecté');
    await c.write(toRadio, withoutResponse: false);
    // The radio may have an answer ready right away.
    unawaited(poll());
  }

  /// Reads FromRadio until empty. Re-entrant calls are coalesced.
  @override
  Future<void> poll() async {
    if (_draining) {
      _drainAgain = true;
      return;
    }
    final c = _fromRadio;
    if (c == null) return;
    _draining = true;
    try {
      do {
        _drainAgain = false;
        while (!device.isDisconnected) {
          final value = await c.read(timeout: 20);
          if (value.isEmpty) break;
          if (!_frames.isClosed) _frames.add(Uint8List.fromList(value));
        }
      } while (_drainAgain && !device.isDisconnected);
    } catch (e) {
      if (!device.isDisconnected) {
        // A failed read usually means pairing was refused or the link died.
        _finish('Lecture Bluetooth impossible : $e');
        unawaited(device.disconnect());
      }
    } finally {
      _draining = false;
    }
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

/// One radio found during a Bluetooth scan.
class BleRadioCandidate {
  BleRadioCandidate(this.device, this.name, this.rssi);
  final BluetoothDevice device;
  final String name;
  final int rssi;
}

class BleScanner {
  /// Scans for radios advertising the mesh service for [timeout].
  static Stream<List<BleRadioCandidate>> scan({Duration timeout = const Duration(seconds: 12)}) {
    final ctrl = StreamController<List<BleRadioCandidate>>();
    StreamSubscription<List<ScanResult>>? sub;
    ctrl.onListen = () async {
      sub = FlutterBluePlus.onScanResults.listen((results) {
        final list = [
          for (final r in results)
            BleRadioCandidate(
              r.device,
              r.advertisementData.advName.isNotEmpty ? r.advertisementData.advName : r.device.platformName,
              r.rssi,
            ),
        ]..sort((a, b) => b.rssi.compareTo(a.rssi));
        if (!ctrl.isClosed) ctrl.add(list);
      });
      try {
        await FlutterBluePlus.startScan(withServices: [MeshBleUuids.service], timeout: timeout);
        await FlutterBluePlus.isScanning.where((s) => !s).first;
      } catch (e) {
        if (!ctrl.isClosed) ctrl.addError(e);
      }
      await sub?.cancel();
      if (!ctrl.isClosed) await ctrl.close();
    };
    ctrl.onCancel = () async {
      await sub?.cancel();
      await FlutterBluePlus.stopScan();
    };
    return ctrl.stream;
  }

  /// Rebuilds a device handle from a saved address, for reconnection.
  static BluetoothDevice deviceFromAddress(String address) => BluetoothDevice.fromId(address);
}
