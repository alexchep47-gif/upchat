@Tags(['live'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/notifications.dart';
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/proto/config_fields.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/state/message_status.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';

/// End-to-end tests against two REAL radio firmware nodes meshing with each
/// other (see tool/mesh_lab.sh). No mock: every byte goes through the
/// firmware's API server, router, encryption and mesh transport.
///
///   MESH_NODE_A=127.0.0.1:4403 MESH_NODE_B=127.0.0.1:4404 flutter test test/live
void main() {
  // Real radio timings (reboots, LoRa airtime) exceed the 30 s default.
  const liveTimeout = Timeout(Duration(minutes: 3));
  final a = Platform.environment['MESH_NODE_A'];
  final b = Platform.environment['MESH_NODE_B'];
  final skip = (a == null || b == null) ? 'MESH_NODE_A / MESH_NODE_B non définis' : null;
  final tag = Random().nextInt(1 << 30).toRadixString(36);

  late MeshClient alice;
  late MeshClient bob;

  setUpAll(() async {
    if (skip != null) return;
    alice = MeshClient();
    bob = MeshClient();
    await alice.connect(() => TcpRadioLink.parse(a!)).timeout(const Duration(seconds: 60));
    await bob.connect(() => TcpRadioLink.parse(b!)).timeout(const Duration(seconds: 60));
  });

  tearDownAll(() async {
    if (skip != null) return;
    await alice.dispose();
    await bob.dispose();
  });

  Future<T> waitFor<T>(Stream<T> s, bool Function(T) test, {Duration timeout = const Duration(seconds: 90)}) =>
      s.firstWhere(test).timeout(timeout);

  test('handshake gives node number, channels and radio config', () {
    for (final c in [alice, bob]) {
      expect(c.state, RadioConnectionState.ready);
      expect(c.myNodeNum, isNot(0));
      expect(c.myNode, isNotNull);
      expect(c.activeChannels.first.role, ChannelRole.primary);
      expect(c.configs[ConfigSection.lora]!.lora.region, 3);
      expect(c.metadata?.firmwareVersion, isNotEmpty);
    }
    expect(alice.myNodeNum, isNot(bob.myNodeNum));
  }, skip: skip, timeout: liveTimeout);

  test('rename the radio, survive its reboot, read the name back', () async {
    // The firmware reboots ~7 s after an owner change: the client must
    // notice the lost link and reconnect by itself.
    final aliceDown = alice.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    final bobDown = bob.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
    await alice.setOwner(longName: 'UpChat Alice $tag', shortName: 'ALI');
    await bob.setOwner(longName: 'UpChat Bob $tag', shortName: 'BOB');
    await aliceDown.timeout(const Duration(seconds: 40));
    await bobDown.timeout(const Duration(seconds: 40));
    expect(alice.rebootExpected, isTrue);
    await alice.waitUntilReady();
    await bob.waitUntilReady();
    final owner = await alice.fetchOwner();
    expect(owner.longName, 'UpChat Alice $tag');
    expect(owner.shortName, 'ALI');
    expect(alice.myNode!.user!.shortName, 'ALI');
  }, skip: skip, timeout: liveTimeout);

  test('nodes discover each other over the mesh', () async {
    // Ask each other for node info so names propagate quickly.
    await alice.requestNodeInfo(broadcastAddr);
    await bob.requestNodeInfo(broadcastAddr);
    await waitFor<void>(alice.changes, (_) => alice.nodes[bob.myNodeNum]?.user?.shortName == 'BOB');
    await waitFor<void>(bob.changes, (_) => bob.nodes[alice.myNodeNum]?.user?.shortName == 'ALI');
  }, skip: skip, timeout: liveTimeout);

  test('channel message reaches the other node', () async {
    final text = 'Bonjour le maillage $tag 👋';
    final received = waitFor(bob.messages, (m) => m.text == text);
    final sent = await alice.sendText(text);
    expect(sent.outgoing, isTrue);
    final got = await received;
    expect(got.from, alice.myNodeNum);
    expect(got.isDirect, isFalse);
    expect(got.channel, 0);
    expect(got.outgoing, isFalse);
    expect(got.conversation(bob.myNodeNum), ConversationKey.channel(0));
    // The radio accepted it into its queue. The other radio can hear the
    // message before this one reports its queue, so wait for that report.
    if (sent.status == MessageStatus.queued) {
      await waitFor(alice.statusUpdates, (m) => m.key == sent.key && m.status != MessageStatus.queued);
    }
    expect(sent.status, isNot(MessageStatus.queued));
  }, skip: skip, timeout: liveTimeout);

  test('direct message gets a definitive answer from the recipient radio', () async {
    // On real LoRa radios direct messages are end-to-end encrypted with the
    // recipient's public key and acknowledged by it. The simulated firmware
    // used in this lab answers NO_CHANNEL to direct messages once both nodes
    // know each other's key (the official Python client gets the same NAK).
    // What we verify here: UpChat sends the DM, the recipient radio answers,
    // and UpChat turns that answer into a final status with the radio's
    // reason, instead of leaving the message pending forever.
    final text = 'Message privé $tag';
    final bobGot = Completer<MeshMessage>();
    final sub = bob.messages.where((m) => m.text == text).listen(bobGot.complete);
    final sent = await alice.sendText(text, to: bob.myNodeNum);
    expect(sent.isDirect, isTrue);
    if (sent.status != MessageStatus.delivered && sent.status != MessageStatus.failed) {
      await waitFor(
        alice.statusUpdates,
        (m) => m.packetId == sent.packetId &&
            (m.status == MessageStatus.delivered || m.status == MessageStatus.failed),
      );
    }
    if (sent.status == MessageStatus.delivered) {
      final got = await bobGot.future.timeout(const Duration(seconds: 30));
      expect(got.to, bob.myNodeNum);
      expect(got.conversation(bob.myNodeNum), ConversationKey.direct(alice.myNodeNum));
      expect(sent.error, isNull);
    } else {
      expect(sent.error, RoutingError.describe(RoutingError.noChannel));
    }
    await sub.cancel();
    print('DM result in lab: ${sent.status.name} ${sent.error ?? ''}');
  }, skip: skip, timeout: liveTimeout);

  test('channel reply in the other direction', () async {
    final text = 'Bien reçu $tag';
    final received = waitFor(alice.messages, (m) => m.text == text);
    await bob.sendText(text);
    final got = await received;
    expect(got.from, bob.myNodeNum);
    expect(alice.nodes[bob.myNodeNum]!.lastHeard, greaterThan(0));
  }, skip: skip, timeout: liveTimeout);

  test('quoted reply and emoji reaction cross the mesh and attach to their message', () async {
    final app = MeshController(client: alice);
    final original = await app.send(ConversationKey.channel(0), 'On se retrouve au refuge ? $tag');
    final bobSees = await waitFor(bob.messages, (m) => m.packetId == original.packetId);

    final replyText = 'Oui, vers 18 h $tag';
    final replyArrives = waitFor(alice.messages, (m) => m.text == replyText);
    await bob.sendText(replyText, replyId: bobSees.packetId);
    final reply = await replyArrives;
    expect(reply.replyId, original.packetId);
    expect(reply.isReaction, isFalse);

    final reactionArrives = waitFor(alice.messages, (m) => m.from == bob.myNodeNum && m.emoji != 0);
    await bob.sendText('👍', replyId: bobSees.packetId, reaction: true);
    final reaction = await reactionArrives;
    expect(reaction.isReaction, isTrue);
    expect(reaction.replyId, original.packetId);
    expect(reaction.text, '👍');

    // The app shows the reaction on the message, not as a bubble, and
    // finds the quoted message for the reply.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final key = ConversationKey.channel(0);
    expect(app.thread(key).where((m) => m.isReaction), isEmpty);
    expect(app.reactions(key)[original.packetId]?['👍'], contains(bob.myNodeNum));
    expect(app.messageById(key, reply.replyId)?.text, original.text);
    final transcript = app.exportConversation(key);
    expect(transcript, contains('(en réponse à « ${original.text} ») $replyText'));
    expect(transcript, contains('${original.text}  👍'));
  }, skip: skip, timeout: liveTimeout);

  test('SOS reaches the other node as an alert, even in a muted channel; check-in goes out at once', () async {
    final sender = MeshController(client: alice);
    final alerts = _AlertSpy();
    final receiver = MeshController(client: bob, notifier: alerts);
    // Not disposed: that would also close the shared radio clients.
    addTearDown(() => sender.setCheckIn(ConversationKey.channel(0), 0));
    final key = ConversationKey.channel(0);
    await receiver.setMuted(key, true);

    final sosArrives = waitFor(bob.messages, (m) => m.from == alice.myNodeNum && m.isAlert);
    final sent = await sender.sendSos(key, lat: 3.86671, lon: 11.51667);
    expect(sent.isAlert, isTrue);
    final got = await sosArrives;
    expect(got.text.startsWith(alertBell), isTrue, reason: 'the bell character crosses the mesh');
    expect(got.display, 'SOS — UpChat Alice $tag a besoin d’aide\nPosition : 3.86671, 11.51667'.replaceFirst('SOS', '🆘 SOS'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(alerts.alerts, hasLength(1), reason: 'an SOS rings even in a muted conversation');
    expect(alerts.alerts.single.$1, '🆘 Alerte de UpChat Alice $tag');
    expect(alerts.shown, isEmpty);

    final checkInArrives = waitFor(bob.messages, (m) => m.from == alice.myNodeNum && m.text.startsWith('✅ Check-in'));
    await sender.setCheckIn(key, 30);
    final checkIn = await checkInArrives;
    expect(checkIn.text, startsWith('✅ Check-in — UpChat Alice $tag va bien'));
    expect(checkIn.isAlert, isFalse);
    expect(sender.checkInConversation, key);
    expect(sender.lastCheckIn, isNotNull);
    final next = sender.nextCheckIn!.difference(DateTime.now());
    expect(next.inMinutes, inInclusiveRange(29, 30));
  }, skip: skip, timeout: liveTimeout);

  test('shared map point reaches the other node, then its deletion too', () async {
    final app = MeshController(client: alice);
    final arrives = waitFor(bob.waypointUpdates, (w) => w.name == 'Refuge $tag');
    final sent = await app.saveWaypoint(
      latitude: 3.8667,
      longitude: 11.5167,
      name: 'Refuge $tag',
      description: 'Point d’eau à 200 m',
      emoji: '🏕',
      lifetime: const Duration(days: 2),
    );
    final got = await arrives;
    expect(got.id, sent.id);
    expect(got.latitude, closeTo(3.8667, 1e-6));
    expect(got.longitude, closeTo(11.5167, 1e-6));
    expect(got.description, 'Point d’eau à 200 m');
    expect(got.emoji, '🏕');
    expect(bob.waypoints[sent.id]?.name, 'Refuge $tag');
    expect(bob.waypointAuthors[sent.id], alice.myNodeNum);
    expect(app.waypoints().map((w) => w.id), contains(sent.id));

    final gone = waitFor(bob.waypointUpdates, (w) => w.id == sent.id && w.expire == 1);
    await Future<void>.delayed(const Duration(seconds: 2));
    await app.deleteWaypoint(sent.id);
    await gone;
    expect(bob.waypoints.containsKey(sent.id), isFalse);
    expect(app.waypoints().map((w) => w.id), isNot(contains(sent.id)));
  }, skip: skip, timeout: liveTimeout);

  test('asking a node for its position brings back its position and signal', () async {
    await bob.setFixedPosition(3.8480, 11.5021);
    addTearDown(() => bob.removeFixedPosition());
    await Future<void>.delayed(const Duration(seconds: 2));
    final answer = waitFor(alice.heard, (h) => h.node == bob.myNodeNum && h.port == PortNum.position);
    await alice.requestPosition(bob.myNodeNum);
    final h = await answer;
    expect(h.at.difference(DateTime.now()).inSeconds.abs(), lessThan(120));
    final pos = alice.nodes[bob.myNodeNum]?.position;
    expect(pos?.isValid, isTrue);
    // The primary channel shares positions rounded (precision bits), ~600 m.
    expect(pos!.latitude, closeTo(3.8480, 0.02));
    expect(pos.longitude, closeTo(11.5021, 0.02));
  }, skip: skip, timeout: liveTimeout);

  test('asking a node for its measurements fills its history', () async {
    final before = alice.nodes[bob.myNodeNum]!.history.length;
    // The firmware ignores requests that come too close together: ask
    // again every 20 s until it answers.
    final answer = waitFor(alice.heard, (h) => h.node == bob.myNodeNum && h.port == PortNum.telemetry);
    final retry = Timer.periodic(const Duration(seconds: 20), (_) => alice.requestTelemetry(bob.myNodeNum));
    try {
      await alice.requestTelemetry(bob.myNodeNum);
      await answer;
    } finally {
      retry.cancel();
    }
    final node = alice.nodes[bob.myNodeNum]!;
    expect(node.deviceMetrics, isNotNull);
    expect(node.history.length, greaterThan(before));
    final last = node.history.last;
    expect(last.at.difference(DateTime.now()).inSeconds.abs(), lessThan(120));
    expect(last.channelUtil ?? last.battery?.toDouble() ?? last.voltage, isNotNull);
    // Kept across a restart of the app.
    final restored = MeshNode.fromJson(node.toJson());
    expect(restored.history.map((s) => s.time), node.history.map((s) => s.time));
  }, skip: skip, timeout: liveTimeout);

  test('burst of messages is paced so the firmware accepts all of them', () async {
    final texts = [for (var i = 0; i < 3; i++) 'Rafale $i $tag'];
    final got = <String>{};
    final sub = bob.messages.where((m) => texts.contains(m.text)).listen((m) => got.add(m.text));
    for (final t in texts) {
      await alice.sendText(t);
    }
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (got.length < texts.length && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await sub.cancel();
    expect(got, texts.toSet());
  }, skip: skip, timeout: liveTimeout);

  test('traceroute finds the other node', () async {
    final r = await alice.traceRoute(bob.myNodeNum);
    expect(r.destination, bob.myNodeNum);
    expect(r.towards, isEmpty); // direct neighbours
  }, skip: skip, timeout: liveTimeout);

  test('add a private channel, read it back, then remove it', () async {
    final psk = List<int>.generate(32, (i) => Random.secure().nextInt(256));
    final ch = MeshChannel(
      index: 1,
      role: ChannelRole.secondary,
      settings: ChannelSettings(name: 'T${tag.padLeft(9, '0')}'.substring(0, 10), psk: Uint8ListCompat.from(psk)),
    );
    await alice.setChannel(ch);
    final back = await alice.fetchChannel(1);
    expect(back.role, ChannelRole.secondary);
    expect(back.settings.name, ch.settings.name);
    expect(back.settings.psk, psk);
    expect(alice.exportChannelSet().settings, hasLength(2));

    await alice.setChannel(MeshChannel(index: 1, role: ChannelRole.disabled));
    final removed = await alice.fetchChannel(1);
    expect(removed.isEnabled, isFalse);
  }, skip: skip, timeout: liveTimeout);

  test('message size limit is enforced before reaching the radio', () {
    expect(MeshClient.validateText('é' * 101), contains('trop long'));
    expect(MeshClient.validateText('   '), isNotNull);
    expect(() => alice.sendText('x' * 201), throwsArgumentError);
  }, skip: skip, timeout: liveTimeout);

  test('module and radio settings: change, survive the reboot, read back, restore', () async {
    // The handshake brings the module settings too.
    expect(alice.moduleConfigs.keys, containsAll([1, 6, 10]), reason: 'MQTT, telemetry, neighbor info');

    final telemetry = await alice.fetchModuleConfig(6);
    final position = await alice.fetchConfig(2);
    final t = ConfigFields(telemetry.raw);
    final p = ConfigFields(position.raw);
    final interval = 1800 + Random().nextInt(600);
    final broadcast = 3600 + Random().nextInt(600);
    t.setUint(1, interval); // device metrics interval
    p.setUint(1, broadcast); // position broadcast interval

    Future<void> applyAndWait(List<MeshConfig> configs, List<MeshConfig> modules) async {
      final down = alice.stateChanges.firstWhere((s) => s == RadioConnectionState.failed);
      await alice.applySettings(configs: configs, moduleConfigs: modules);
      // The firmware may restart to apply them: wait for it, then for the reconnection.
      await down.timeout(const Duration(seconds: 25), onTimeout: () => RadioConnectionState.ready);
      await alice.waitUntilReady();
    }

    await applyAndWait([MeshConfig(2, p.encode())], [MeshConfig(6, t.encode())]);

    final t2 = ConfigFields((await alice.fetchModuleConfig(6)).raw);
    final p2 = ConfigFields((await alice.fetchConfig(2)).raw);
    expect(t2.uint(1), interval);
    expect(p2.uint(1), broadcast);
    // Everything else came back exactly as it was.
    t2.setUint(1, ConfigFields(telemetry.raw).uint(1));
    p2.setUint(1, ConfigFields(position.raw).uint(1));
    expect(t2.encode(), ConfigFields(telemetry.raw).encode());
    expect(p2.encode(), ConfigFields(position.raw).encode());
    expect(alice.moduleConfigs[6]!.raw, isNotEmpty);

    await applyAndWait([position], [telemetry]);
    expect(ConfigFields((await alice.fetchModuleConfig(6)).raw).uint(1), ConfigFields(telemetry.raw).uint(1));
  }, skip: skip, timeout: liveTimeout);

  test('clean disconnect then reconnect', () async {
    await bob.disconnect();
    expect(bob.state, RadioConnectionState.disconnected);
    await bob.connect(() => TcpRadioLink.parse(b!)).timeout(const Duration(seconds: 60));
    expect(bob.state, RadioConnectionState.ready);
    expect(bob.nodes.containsKey(alice.myNodeNum), isTrue);
  }, skip: skip, timeout: liveTimeout);

  test('unreachable radio fails with a readable error', () async {
    final c = MeshClient(autoReconnect: false);
    await expectLater(
      c.connect(() => TcpRadioLink('127.0.0.1', port: 1, connectTimeout: const Duration(seconds: 2))),
      throwsA(predicate((e) => e.toString().contains('127.0.0.1'))),
    );
    expect(c.state, RadioConnectionState.failed);
    await c.dispose();
  }, skip: skip, timeout: liveTimeout);
}

class Uint8ListCompat {
  static Uint8List from(List<int> l) => Uint8List.fromList(l);
}

/// Records notifications instead of showing them.
class _AlertSpy extends MessageNotifier {
  final alerts = <(String, String)>[];
  final shown = <(String, String)>[];

  @override
  Future<void> alert({required String conversation, required String title, required String body}) async =>
      alerts.add((title, body));

  @override
  Future<void> show({required String conversation, required String title, required String body}) async =>
      shown.add((title, body));
}
