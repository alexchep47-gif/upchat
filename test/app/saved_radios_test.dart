import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/transport/radio_link.dart';
import 'package:upchat/platform/ble_link.dart';
import 'package:upchat/platform/background.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('upchat_store');
    await LocalStore.instance.initForTest(dir.path);
  });
  tearDownAll(() => dir.delete(recursive: true));
  setUp(() async {
    for (final k in ['radios', 'radio_kind', 'radio_address', 'radio_label', BackgroundKeeper.settingKey]) {
      await LocalStore.instance.setSetting(k, null);
    }
  });

  test('a radio used before the list existed shows up in it', () async {
    final store = LocalStore.instance;
    await store.setSetting('radio_kind', 'network');
    await store.setSetting('radio_address', '192.168.1.20:4403');
    await store.setSetting('radio_label', 'Wi‑Fi · 192.168.1.20');
    final mesh = MeshController(store: store);
    expect(mesh.savedRadios.single.title, '192.168.1.20');
    expect(mesh.currentRadioId, 'network|192.168.1.20:4403');
  });

  test('radios that worked are remembered, most recent first, and survive a restart; forgetting removes one', () async {
    final store = LocalStore.instance;
    // Two radios that answered once (they have a node number).
    await store.setSetting('radios', [
      for (final (i, a) in [(1, '127.0.0.1:1'), (2, '127.0.0.2:1')])
        SavedRadio(kind: RadioKind.network, address: a, label: 'Wi‑Fi · $a', nodeNum: i, lastUsed: DateTime(2026, 1, i))
            .toJson(),
    ]);
    final mesh = MeshController(store: store);
    // Offline right now: still remembered, as tried last.
    await mesh.connectNetwork('127.0.0.1:1').catchError((_) {});
    await mesh.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await mesh.connectNetwork('127.0.0.2:1').catchError((_) {});
    await mesh.disconnect();

    final again = MeshController(store: store);
    expect(again.savedRadios.map((r) => r.address), ['127.0.0.2:1', '127.0.0.1:1']);
    expect(again.currentRadioId, 'network|127.0.0.2:1');

    await again.forgetSaved(again.savedRadios.last);
    expect(again.savedRadios.map((r) => r.address), ['127.0.0.2:1']);
    expect(again.currentRadioId, 'network|127.0.0.2:1', reason: 'forgetting another radio keeps the current one');
    await again.forgetSaved(again.savedRadios.single);
    expect(again.savedRadios, isEmpty);
    expect(again.currentRadioId, isNull);
  });

  test('a device that refuses the connection (not a radio) is not kept', () async {
    final store = LocalStore.instance;
    await store.setSetting('radios', [
      SavedRadio(kind: RadioKind.network, address: '127.0.0.1:1', label: 'Wi‑Fi · 127.0.0.1', nodeNum: 7, lastUsed: DateTime(2026))
          .toJson(),
    ]);
    await store.setSetting('radio_kind', 'network');
    await store.setSetting('radio_address', '127.0.0.1:1');
    await store.setSetting('radio_label', 'Wi‑Fi · 127.0.0.1');
    final mesh = MeshController(store: store, bleLinkFactory: (a, n) => _Refusing());
    Object? error;
    await mesh.connectBluetooth('AA:BB:CC', 'C1 Pro').catchError((Object e) => error = e);
    expect('$error', contains('Seules les radios Meshtastic'));
    expect(mesh.state, RadioConnectionState.disconnected, reason: 'nothing keeps retrying the device');
    expect(mesh.savedRadios.map((r) => r.address), ['127.0.0.1:1']);
    expect(mesh.currentRadioId, 'network|127.0.0.1:1', reason: 'the radio reconnected at startup stays the same');
  });

  test('saved radio JSON round trip and bad entries', () {
    final r = SavedRadio(
      kind: RadioKind.bluetooth, address: 'AA:BB', label: 'Bluetooth · Meshtastic_1a2b',
      name: 'Base', nodeNum: 42, lastUsed: DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final back = SavedRadio.fromJson(r.toJson())!;
    expect([back.kind, back.address, back.name, back.nodeNum, back.lastUsed], [r.kind, r.address, 'Base', 42, r.lastUsed]);
    expect(SavedRadio(kind: RadioKind.bluetooth, address: 'x', label: 'Bluetooth · T-Beam').title, 'T-Beam');
    expect(SavedRadio.fromJson({'kind': 'pigeon', 'address': 'x'}), isNull);
    expect(SavedRadio.fromJson('nope'), isNull);
  });

  test('background notification text follows the connection', () {
    ({String title, String text})? n(RadioConnectionState s, {bool on = true, int unread = 0}) =>
        backgroundNotice(enabled: on, state: s, radioName: 'Base', unread: unread);
    expect(n(RadioConnectionState.ready), (title: 'Connectée à Base', text: 'Aucun message non lu'));
    expect(n(RadioConnectionState.ready, unread: 3)!.text, '3 messages non lus');
    expect(n(RadioConnectionState.ready, unread: 1)!.text, '1 message non lu');
    expect(n(RadioConnectionState.failed)!.title, 'Reconnexion à Base…');
    expect(n(RadioConnectionState.connecting)!.title, 'Connexion à Base…');
    expect(n(RadioConnectionState.disconnected), isNull);
    expect(n(RadioConnectionState.ready, on: false), isNull);
  });

  test('the keeper shows, updates and removes the service notification', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('test/platform');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final mesh = MeshController(store: LocalStore.instance);
    final keeper = BackgroundKeeper(mesh, platform: channel, events: const MethodChannel('test/events'));
    await keeper.sync();
    expect(calls, isEmpty, reason: 'not connected: nothing shown');

    final started = mesh.client.stateChanges.firstWhere((s) => s != RadioConnectionState.disconnected);
    final connecting = mesh.connectNetwork('127.0.0.1:1').catchError((_) {});
    await started;
    await keeper.sync();
    expect(calls.map((c) => c.method), contains('backgroundShow'));
    expect((calls.last.arguments as Map)['title'], anyOf(startsWith('Connexion à'), startsWith('Reconnexion à')));
    await connecting;
    await mesh.disconnect();
    await keeper.sync();
    expect(calls.last.method, 'backgroundHide');

    calls.clear();
    await keeper.setEnabled(false);
    final again = mesh.connectNetwork('127.0.0.1:1').catchError((_) {});
    await keeper.sync();
    expect(calls.where((c) => c.method == 'backgroundShow'), isEmpty, reason: 'turned off');
    await again;
    await mesh.disconnect();
  });
}

/// A Bluetooth device that refuses the connection, as Android reports it.
class _Refusing extends RadioLink {
  @override
  String get label => 'Bluetooth · C1 Pro';
  @override
  String get address => 'AA:BB:CC';
  @override
  Stream<Uint8List> get frames => const Stream.empty();
  @override
  Future<void> get done => Completer<void>().future;
  @override
  Future<void> open() async => throw RadioLinkException(bleConnectError('ANDROID_SPECIFIC_ERROR', 133));
  @override
  Future<void> send(Uint8List toRadio) async {}
  @override
  Future<void> close() async {}
}
