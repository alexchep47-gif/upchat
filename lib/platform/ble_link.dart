import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../mesh/transport/radio_link.dart';
import 'radio_family.dart';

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
      throw RadioLinkException(bleConnectError(e.description, e.code));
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
      BluetoothCharacteristic? find(Guid id) => svc.characteristics.where((c) => c.uuid == id).firstOrNull;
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

/// How sure we are that a Bluetooth device is a mesh radio.
enum BleMatch {
  /// Advertises the radio service: certainly a radio.
  radio,

  /// Name follows the radio naming pattern ("Name_1a2b"), or the device is
  /// already paired: probably a radio whose advertisement hides the service.
  likely,

  /// Anything else with a name. Shown apart, in case the radio is unusual.
  other,
}

/// Sorts one advertisement. Some radios put the service UUID only in the
/// scan response, which several phones drop when the scan is filtered by
/// service in hardware: that is why the scan is not filtered and why the
/// name is checked too.
BleMatch classifyBleDevice({required String name, required List<String> serviceUuids, bool paired = false}) {
  final svc = MeshBleUuids.service.str128.toLowerCase();
  final uuids = [for (final u in serviceUuids) u.toLowerCase()];
  if (uuids.contains(svc)) return BleMatch.radio;
  if (meshCoreBleName.hasMatch(name.trim())) return BleMatch.radio;
  // Nordic UART: MeshCore radios, but other devices use it too.
  if (uuids.contains(meshCoreBleService)) return BleMatch.likely;
  if (_radioName.hasMatch(name.trim())) return BleMatch.likely;
  if (paired && _radioWords.hasMatch(name)) return BleMatch.likely;
  return BleMatch.other;
}

/// Which firmware a Bluetooth radio runs: MeshCore radios call themselves
/// "MeshCore-…" and offer the Nordic UART service; the rest is Meshtastic.
RadioFamily bleFamily({required String name, required List<String> serviceUuids}) {
  final uuids = [for (final u in serviceUuids) u.toLowerCase()];
  if (uuids.contains(MeshBleUuids.service.str128.toLowerCase())) return RadioFamily.meshtastic;
  if (meshCoreBleName.hasMatch(name.trim()) || uuids.contains(meshCoreBleService)) return RadioFamily.meshcore;
  return RadioFamily.meshtastic;
}

/// Default radio Bluetooth name: owner short name, underscore, last four
/// hex digits of the MAC address ("Meshtastic_1a2b", "ALEX_9f03").
final _radioName = RegExp(r'^.{1,24}_[0-9a-fA-F]{4}$');
final _radioWords = RegExp(
  r'mesh|lora|t-?beam|t-?echo|heltec|rak|wisblock|station ?g|tlora|nano ?g',
  caseSensitive: false,
);

/// One device found during a Bluetooth scan.
class BleRadioCandidate {
  BleRadioCandidate(this.device, this.name, this.rssi,
      {this.match = BleMatch.radio, this.paired = false, this.family = RadioFamily.meshtastic});
  final BluetoothDevice device;
  final String name;
  final RadioFamily family;

  /// Signal strength in dBm, or null for a paired device not heard yet.
  final int? rssi;
  final BleMatch match;
  final bool paired;
}

class BleScanner {
  /// Scans for [timeout] and streams every named device found, best radios
  /// first. Radios already paired with the phone, or already connected to
  /// it (they stop advertising then), are listed straight away.
  static Stream<List<BleRadioCandidate>> scan({Duration timeout = const Duration(seconds: 12)}) {
    final ctrl = StreamController<List<BleRadioCandidate>>();
    StreamSubscription<List<ScanResult>>? sub;
    final known = <String, BleRadioCandidate>{};

    void emit() {
      if (ctrl.isClosed) return;
      final list = known.values.toList()
        ..sort((a, b) {
          final m = a.match.index.compareTo(b.match.index);
          if (m != 0) return m;
          return (b.rssi ?? -200).compareTo(a.rssi ?? -200);
        });
      ctrl.add(list);
    }

    ctrl.onListen = () async {
      if (kIsWeb) {
        await _pickInBrowser(ctrl, known, emit);
        return;
      }
      try {
        final paired = <BluetoothDevice>[
          ...await FlutterBluePlus.systemDevices([MeshBleUuids.service, Guid(meshCoreBleService)])
              .catchError((_) => <BluetoothDevice>[]),
          if (!kIsWeb && Platform.isAndroid)
            ...await FlutterBluePlus.bondedDevices.catchError((_) => <BluetoothDevice>[]),
        ];
        for (final d in paired) {
          final name = d.platformName;
          if (name.isEmpty) continue;
          final match = classifyBleDevice(name: name, serviceUuids: const [], paired: true);
          if (match == BleMatch.other) continue;
          known[d.remoteId.str] = BleRadioCandidate(d, name, null,
              match: match, paired: true, family: bleFamily(name: name, serviceUuids: const []));
        }
        if (known.isNotEmpty) emit();
      } catch (_) {
        // Listing paired devices is a bonus; the scan below is what counts.
      }
      sub = FlutterBluePlus.onScanResults.listen((results) {
        for (final r in results) {
          final ad = r.advertisementData;
          final name = ad.advName.isNotEmpty ? ad.advName : r.device.platformName;
          final uuids = [for (final u in ad.serviceUuids) u.str128];
          final match = classifyBleDevice(name: name, serviceUuids: uuids);
          if (name.isEmpty && match != BleMatch.radio) continue;
          final id = r.device.remoteId.str;
          final wasPaired = known[id]?.paired ?? false;
          final best = wasPaired && match == BleMatch.other ? BleMatch.likely : match;
          known[id] = BleRadioCandidate(r.device, name, r.rssi,
              match: best, paired: wasPaired, family: bleFamily(name: name, serviceUuids: uuids));
        }
        emit();
      });
      try {
        await FlutterBluePlus.startScan(timeout: timeout);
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

  /// Web Bluetooth has no background scan: the browser shows its own list
  /// of radios advertising the mesh service, and the user picks one.
  static Future<void> _pickInBrowser(
    StreamController<List<BleRadioCandidate>> ctrl,
    Map<String, BleRadioCandidate> known,
    void Function() emit,
  ) async {
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        final name = r.device.platformName.isNotEmpty ? r.device.platformName : 'Radio';
        known[r.device.remoteId.str] = BleRadioCandidate(r.device, name, null,
            match: BleMatch.radio, family: bleFamily(name: name, serviceUuids: const []));
      }
      emit();
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [MeshBleUuids.service, Guid(meshCoreBleService)],
        webOptionalServices: [MeshBleUuids.service, Guid(meshCoreBleService)],
      );
    } catch (e) {
      // Closing the browser's chooser is a normal answer, not an error.
      final text = '$e';
      if (!ctrl.isClosed && !text.contains('NotFoundError') && !text.contains('cancelled')) ctrl.addError(e);
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
    await FlutterBluePlus.stopScan().catchError((_) {});
    if (!ctrl.isClosed) await ctrl.close();
  }

  /// Rebuilds a device handle from a saved address, for reconnection.
  static BluetoothDevice deviceFromAddress(String address) => BluetoothDevice.fromId(address);
}

/// Plain words for a failed Bluetooth connection. Android reports most
/// refusals as ANDROID_SPECIFIC_ERROR (GATT status 133): usually a device
/// that is not a radio, or a radio already connected to another phone.
String bleConnectError(String? description, Object? code) {
  final raw = '${description ?? ''} ${code ?? ''}'.toUpperCase();
  if (raw.contains('ANDROID_SPECIFIC_ERROR') || raw.contains('133')) {
    return 'L’appareil a refusé la connexion. Seules les radios Meshtastic et MeshCore se connectent ici : '
        'un téléphone, une montre ou des écouteurs ne peuvent pas. Si c’est bien une radio, '
        'vérifie qu’aucun autre téléphone n’y est connecté, puis éteins-la et rallume-la.';
  }
  return 'Connexion Bluetooth impossible : ${description ?? code}';
}
