@Tags(['live'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/mqtt/broker.dart';
import 'package:upchat/mesh/mqtt/mqtt_bridge.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';

/// Internet bridge against REAL firmware and a REAL MQTT server
/// (tool/mesh_lab.sh + tool/bridge_lab.sh). Node A has no network of its own:
/// the app carries its Internet link. Node C is far away (another network,
/// out of radio reach) and talks to the server directly. A message can only
/// cross between them through the server.
///
///   MESH_NODE_A=127.0.0.1:4403 MESH_NODE_B=127.0.0.1:4404 MESH_NODE_C=127.0.0.1:4405 \
///   MQTT_BROKER=127.0.0.1:1883 flutter test --tags live test/live/mqtt_bridge_live_test.dart
void main() {
  const liveTimeout = Timeout(Duration(minutes: 4));
  final env = Platform.environment;
  final a = env['MESH_NODE_A'];
  final b = env['MESH_NODE_B'];
  final c = env['MESH_NODE_C'];
  final broker = env['MQTT_BROKER'];
  final skip = (a == null || b == null || c == null || broker == null)
      ? 'MESH_NODE_A / MESH_NODE_B / MESH_NODE_C / MQTT_BROKER non définis'
      : null;
  final tag = Random().nextInt(1 << 30).toRadixString(36);

  late MeshController app; // the phone, on radio A
  late MeshClient bob; // radio B, next to A over the air
  late MeshClient carol; // radio C, on the other side of the Internet

  Future<T> waitFor<T>(Stream<T> s, bool Function(T) test, {Duration timeout = const Duration(seconds: 90)}) =>
      s.firstWhere(test).timeout(timeout);

  Future<void> bridgeState(BridgeState want, {Duration timeout = const Duration(seconds: 90)}) async {
    final end = DateTime.now().add(timeout);
    while (app.bridge.state != want) {
      if (DateTime.now().isAfter(end)) {
        fail('pont : ${app.bridge.state} (${app.bridge.error}) au lieu de $want');
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// MQTT settings make the radio restart: wait for it to go and come back.
  Future<void> applyAndWaitReboot(Future<void> Function() change) async {
    final down = app.client.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    await change();
    await down.timeout(const Duration(seconds: 45));
    await app.client.waitUntilReady().timeout(const Duration(seconds: 90));
  }

  setUpAll(() async {
    if (skip != null) return;
    app = MeshController();
    bob = MeshClient();
    carol = MeshClient();
    await app.client.connect(() => TcpRadioLink.parse(a!)).timeout(const Duration(seconds: 60));
    await bob.connect(() => TcpRadioLink.parse(b!)).timeout(const Duration(seconds: 60));
    await carol.connect(() => TcpRadioLink.parse(c!)).timeout(const Duration(seconds: 60));
  });

  tearDownAll(() async {
    if (skip != null) return;
    if (app.internetBridgeOn) {
      await applyAndWaitReboot(() => app.setInternetBridge(false));
    }
    app.dispose();
    await bob.dispose();
    await carol.dispose();
  });

  test('turning the bridge on sets the radio up and reaches the server', () async {
    expect(app.bridge.state, BridgeState.off);
    // The radio restarts to apply MQTT settings; the app reconnects by itself.
    await applyAndWaitReboot(
        () => app.setInternetBridge(true, address: broker!, username: '', password: '', root: 'upchat', tls: false));
    await bridgeState(BridgeState.connected);
    final s = app.bridge.settings!;
    expect(s.enabled, isTrue);
    expect(s.proxyToClient, isTrue, reason: 'the radio sends its MQTT traffic through the phone');
    expect(s.encryption, isTrue, reason: 'the server only sees encrypted packets');
    expect(app.client.channels[0]!.settings.uplinkEnabled, isTrue);
    expect(app.client.channels[0]!.settings.downlinkEnabled, isTrue);
    expect(app.bridge.topics, ['upchat/2/e/LongFast/+', 'upchat/2/e/PKI/+']);
  }, skip: skip, timeout: liveTimeout);

  test('a message from the phone reaches a radio that is only reachable over the Internet', () async {
    final text = 'Bonjour de la brousse $tag';
    final carolGets = waitFor(carol.messages, (m) => m.text == text);
    final before = app.bridge.sent;
    final sent = await app.send(ConversationKey.channel(0), text);
    final got = await carolGets;
    expect(got.from, app.client.myNodeNum);
    expect(got.packetId, sent.packetId);
    expect(got.viaInternet, isTrue, reason: 'it came over the server, not over the air');
    expect(app.bridge.sent, greaterThan(before));
  }, skip: skip, timeout: liveTimeout);

  test('an answer from the far radio comes back to the phone, and to radios around it', () async {
    final text = 'Bien reçu, ici la ville $tag';
    final appGets = waitFor(app.client.messages, (m) => m.text == text);
    // Radios drop what crossed the Internet unless told otherwise: B's owner
    // allows it in UpChat (this restarts B).
    final bobApp = MeshController(client: bob); // not disposed: would close bob
    if (!bobApp.acceptsInternetMessages) {
      final bobDown = bob.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
      await bobApp.setAcceptInternetMessages(true);
      await bobDown.timeout(const Duration(seconds: 45));
      await bob.waitUntilReady().timeout(const Duration(seconds: 90));
    }
    expect(bobApp.acceptsInternetMessages, isTrue);
    final bobGets = waitFor(bob.messages, (m) => m.text == text, timeout: const Duration(seconds: 120));
    final before = app.bridge.received;
    await carol.sendText(text);
    final got = await appGets;
    expect(got.from, carol.myNodeNum);
    expect(got.viaInternet, isTrue);
    expect(app.bridge.received, greaterThan(before));
    // Radio A puts it on the air too: B, which has no Internet, gets it.
    final b2 = await bobGets;
    expect(b2.from, carol.myNodeNum);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(app.thread(ConversationKey.channel(0)).any((m) => m.text == text && m.viaInternet), isTrue);
  }, skip: skip, timeout: liveTimeout);

  test('the server only ever sees encrypted packets', () async {
    final (host, port) = BrokerSettings.parseAddress(broker!);
    final spy = await connectBroker(BrokerSettings(host: host, port: port, clientId: 'spy-$tag'));
    addTearDown(spy.close);
    spy.subscribe('upchat/#');
    final secret = 'Code secret $tag';
    final seen = <List<int>>[];
    final sub = spy.messages.listen((m) => seen.add(m.data));
    final carolGets = waitFor(carol.messages, (m) => m.text == secret);
    await app.send(ConversationKey.channel(0), secret);
    await carolGets;
    await Future<void>.delayed(const Duration(seconds: 1));
    await sub.cancel();
    expect(seen, isNotEmpty);
    final needle = secret.codeUnits;
    bool contains(List<int> hay) {
      for (var i = 0; i + needle.length <= hay.length; i++) {
        var ok = true;
        for (var j = 0; j < needle.length && ok; j++) {
          ok = hay[i + j] == needle[j];
        }
        if (ok) return true;
      }
      return false;
    }

    expect(seen.where(contains), isEmpty, reason: 'the text never travels in clear');
  }, skip: skip, timeout: liveTimeout);

  test('when the server goes away the bridge says so, then comes back on its own', () async {
    final down = await Process.run('docker', ['stop', 'upchat-broker']);
    expect(down.exitCode, 0, reason: '${down.stderr}');
    await bridgeState(BridgeState.retrying, timeout: const Duration(seconds: 120));
    expect(app.bridge.error, isNotNull);
    final up = await Process.run('docker', ['start', 'upchat-broker']);
    expect(up.exitCode, 0, reason: '${up.stderr}');
    await bridgeState(BridgeState.connected, timeout: const Duration(seconds: 150));
    // Node C reconnects by itself too; then traffic flows again.
    final text = 'De retour $tag';
    final end = DateTime.now().add(const Duration(seconds: 120));
    while (true) {
      final carolGets = waitFor(carol.messages, (m) => m.text == text, timeout: const Duration(seconds: 15));
      await app.send(ConversationKey.channel(0), text);
      try {
        await carolGets;
        break;
      } on TimeoutException {
        if (DateTime.now().isAfter(end)) rethrow;
      }
    }
  }, skip: skip, timeout: liveTimeout);

  test('turning the bridge off stops it and gives the radio its settings back', () async {
    await applyAndWaitReboot(() => app.setInternetBridge(false));
    await bridgeState(BridgeState.off);
    expect(app.internetBridgeOn, isFalse);
    expect(app.client.channels[0]!.settings.uplinkEnabled, isFalse);
  }, skip: skip, timeout: liveTimeout);
}
