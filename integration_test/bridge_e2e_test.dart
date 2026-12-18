import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/main.dart' as app;
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/mqtt/mqtt_bridge.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';

/// Drives the real app: its radio (node A, no network of its own) gets the
/// Internet through the phone, set up from the Radio tab. A radio on the
/// other side of the Internet (node C, tool/bridge_lab.sh) gets the message
/// typed in the app, and its answer shows up in the app.
///
///   flutter test integration_test/bridge_e2e_test.dart -d emulator-5554 \
///     --dart-define=MESH_NODE_A=10.0.2.2:4403 --dart-define=MESH_NODE_C=10.0.2.2:4405 \
///     --dart-define=MQTT_BROKER=10.0.2.2:1883
const nodeA = String.fromEnvironment('MESH_NODE_A');
const nodeC = String.fromEnvironment('MESH_NODE_C');
const broker = String.fromEnvironment('MQTT_BROKER');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpUntil(WidgetTester tester, bool Function() ok,
      {Duration timeout = const Duration(seconds: 90), required String what}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.pump();
      if (ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final texts = find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .where((t) => t.trim().isNotEmpty)
        .take(40)
        .join(' | ');
    throw TimeoutException('Pas vu à temps : $what — écran : $texts');
  }

  Future<void> pumpFor(WidgetTester tester, Finder f, {Duration timeout = const Duration(seconds: 90), String? what}) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty, timeout: timeout, what: what ?? '$f');

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await settle(tester);
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    debugPrint('UPCHAT_SHOT screen $name');
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Scrolls the Radio tab until [f] is built (the list is lazy).
  Future<void> scrollTo(WidgetTester tester, Finder f) async {
    final list = find.byType(Scrollable).hitTestable().first;
    await tester.scrollUntilVisible(f, 250, scrollable: list, maxScrolls: 60);
    await settle(tester);
  }

  testWidgets('turn the Internet bridge on from the Radio tab, chat with a radio far away', (tester) async {
    expect(nodeA, isNotEmpty, reason: 'MESH_NODE_A manquant');
    expect(nodeC, isNotEmpty, reason: 'MESH_NODE_C manquant');
    expect(broker, isNotEmpty, reason: 'MQTT_BROKER manquant');
    final tag = Random().nextInt(1 << 30).toRadixString(36);

    if (Platform.isLinux) {
      await LocalStore.instance.initForTest(Directory.systemTemp.createTempSync('upchat-e2e').path);
    }

    // The person far away, on radio C (reached only through the server).
    final carol = MeshClient();
    await carol.connect(() => TcpRadioLink.parse(nodeC)).timeout(const Duration(seconds: 90));
    addTearDown(carol.dispose);

    await app.main();
    await settle(tester);

    // 1. Connect to radio A by its address.
    await tap(tester, find.byKey(const Key('tab-radio')));
    await tap(tester, find.byKey(const Key('radio-connect')));
    await tap(tester, find.byKey(const Key('connect-tab-wifi')));
    await pumpFor(tester, find.byKey(const Key('tcp-host')), what: 'champ adresse');
    await tester.enterText(find.byKey(const Key('tcp-host')), nodeA);
    await tap(tester, find.byKey(const Key('tcp-connect')));
    await pumpFor(tester, find.byKey(const Key('connection-state-ready')), what: 'radio connectée');
    await settle(tester);
    final mesh = tester.element(find.byKey(const Key('tab-radio'))).read<MeshController>();

    // 2. Pont Internet: the switch, then the server of this lab.
    await tap(tester, find.byKey(const Key('tab-radio')));
    await scrollTo(tester, find.byKey(const Key('bridge-switch')));
    expect(mesh.internetBridgeOn, isFalse);
    await shot(tester, 'bridge-1-eteint');
    var down = mesh.client.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    await tap(tester, find.descendant(of: find.byKey(const Key('bridge-switch')), matching: find.byType(Switch)));
    await down.timeout(const Duration(seconds: 60));
    await pumpUntil(tester, () => mesh.isReady && mesh.internetBridgeOn, timeout: const Duration(minutes: 2), what: 'radio redémarrée, pont allumé');
    await settle(tester);

    await scrollTo(tester, find.byKey(const Key('bridge-server')));
    await tap(tester, find.byKey(const Key('bridge-server')));
    await pumpFor(tester, find.byKey(const Key('bridge-address')), what: 'fenêtre serveur');
    await tester.enterText(find.byKey(const Key('bridge-address')), broker);
    await tester.enterText(find.widgetWithText(TextField, 'Groupe (facultatif)'), 'upchat');
    down = mesh.client.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    await tap(tester, find.text('Enregistrer'));
    await down.timeout(const Duration(seconds: 60));
    await pumpUntil(tester, () => mesh.isReady && mesh.bridge.state == BridgeState.connected,
        timeout: const Duration(minutes: 2), what: 'pont relié au serveur du labo');
    await scrollTo(tester, find.byKey(const Key('bridge-status')));
    expect(find.text('Relié au monde'), findsOneWidget);
    expect(mesh.bridge.settings!.address, broker);
    await shot(tester, 'bridge-2-relie');

    // 3. A message typed in the app reaches radio C, over the Internet.
    final outgoing = 'Salut de l’autre bout $tag';
    final carolGets = carol.messages.firstWhere((m) => m.text == outgoing).timeout(const Duration(seconds: 90));
    await tester.drag(find.byType(Scrollable).hitTestable().first, const Offset(0, 4000));
    await settle(tester);
    await tap(tester, find.byKey(const Key('tab-messages')));
    await pumpFor(tester, find.byKey(const Key('conv-ch:0')), what: 'canal principal');
    await tap(tester, find.byKey(const Key('conv-ch:0')));
    await tester.enterText(find.byKey(const Key('chat-input')), outgoing);
    await tap(tester, find.byKey(const Key('chat-send')));
    final got = await carolGets;
    expect(got.from, mesh.client.myNodeNum);
    expect(got.viaInternet, isTrue);

    // 4. Its answer comes back and is shown as arrived by Internet.
    final answer = 'Reçu à la ville $tag';
    await carol.sendText(answer);
    await pumpFor(tester, find.text(answer), what: 'réponse venue d’Internet');
    await pumpFor(tester, find.textContaining('via Internet'), what: 'mention via Internet');
    await shot(tester, 'bridge-3-message');

    // 5. Turn it off again, leaving the radio as it was.
    await tap(tester, find.byKey(const Key('up-back')));
    await tap(tester, find.byKey(const Key('tab-radio')));
    await scrollTo(tester, find.byKey(const Key('bridge-switch')));
    down = mesh.client.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    await tap(tester, find.descendant(of: find.byKey(const Key('bridge-switch')), matching: find.byType(Switch)));
    await down.timeout(const Duration(seconds: 60));
    await pumpUntil(tester, () => mesh.isReady && !mesh.internetBridgeOn && mesh.bridge.state == BridgeState.off,
        timeout: const Duration(minutes: 2), what: 'pont éteint');
  });
}
