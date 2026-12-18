@Tags(['live'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/state/message_status.dart';
import 'package:upchat/meshcore/links.dart';
import 'package:upchat/meshcore/meshcore_client.dart';
import 'package:upchat/meshcore/meshcore_controller.dart';
import 'package:upchat/meshcore/protocol.dart';
import 'package:upchat/platform/network_discovery.dart';
import 'package:upchat/platform/radio_family.dart';

/// End-to-end tests against two MeshCore companion radios running the
/// official MeshCore firmware (tool/meshcore_lab.sh). The firmware does the
/// real work: identities, adverts, encryption, routing, acknowledgements.
///
///   MESHCORE_NODE_A=127.0.0.1:5000 MESHCORE_NODE_B=127.0.0.1:5001 flutter test test/live/meshcore_live_test.dart
void main() {
  const liveTimeout = Timeout(Duration(minutes: 3));
  final a = Platform.environment['MESHCORE_NODE_A'];
  final b = Platform.environment['MESHCORE_NODE_B'];
  final skip = (a == null || b == null) ? 'MESHCORE_NODE_A / MESHCORE_NODE_B non définis' : null;
  final tag = Random().nextInt(1 << 30).toRadixString(36);

  late MeshCoreClient alice;
  late MeshCoreClient bob;

  setUpAll(() async {
    if (skip != null) return;
    alice = MeshCoreClient();
    bob = MeshCoreClient();
    await alice.connect(MeshCoreTcpLink.parse(a!));
    await bob.connect(MeshCoreTcpLink.parse(b!));
  });

  tearDownAll(() async {
    if (skip != null) return;
    await alice.dispose();
    await bob.dispose();
  });

  Future<T> waitFor<T>(Stream<T> s, bool Function(T) test, {Duration timeout = const Duration(seconds: 60)}) =>
      s.firstWhere(test).timeout(timeout);

  /// Makes [from] known to [to] under its current name (an advert over the
  /// air), and returns the contact [to] now holds for it.
  Future<McContact> introduce(MeshCoreClient from, MeshCoreClient to) async {
    final id = mcHex(from.self!.publicKey);
    bool known() => to.contacts[id]?.name == from.myName;
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    do {
      if (DateTime.now().isAfter(deadline)) fail('${to.myName} n’a pas reçu l’annonce de ${from.myName}');
      await from.advertise();
      await to.changes.firstWhere((_) => known()).timeout(const Duration(seconds: 8), onTimeout: () {});
      if (!known()) await to.refreshContacts();
    } while (!known());
    return to.contacts[id]!;
  }

  test('handshake with the real firmware', () async {
    expect(alice.isReady, isTrue);
    expect(bob.isReady, isTrue);
    expect(alice.self!.publicKey, hasLength(mcPubKeySize));
    expect(alice.self!.publicKey, isNot(equals(bob.self!.publicKey)));
    expect(alice.device!.firmwareVersion, startsWith('v1.'));
    expect(alice.device!.maxChannels, greaterThan(1));
    expect(alice.batteryMillivolts ?? 4100, greaterThan(0));
    // The firmware creates the public channel itself, with the well-known key.
    final pub = alice.channel(0);
    expect(pub, isNotNull);
    expect(pub!.isPublic, isTrue);
  }, skip: skip, timeout: liveTimeout);

  test('rename and position reach the radio and come back in its identity', () async {
    await alice.rename('Alpha $tag');
    expect(alice.myName, 'Alpha $tag');
    await alice.setPosition(4.0511, 9.7679);
    expect(alice.self!.latitude, closeTo(4.0511, 1e-5));
    expect(alice.self!.longitude, closeTo(9.7679, 1e-5));
    await alice.setShareLocation(true);
    expect(alice.self!.sharesLocation, isTrue);
    await bob.rename('Bravo $tag');
    expect(bob.myName, 'Bravo $tag');
  }, skip: skip, timeout: liveTimeout);

  test('adverts over the air make each radio a contact of the other', () async {
    final aliceAtBob = await introduce(alice, bob);
    expect(aliceAtBob.name, 'Alpha $tag');
    expect(aliceAtBob.latitude, closeTo(4.0511, 1e-4));
    final bobAtAlice = await introduce(bob, alice);
    expect(bobAtAlice.name, 'Bravo $tag');
  }, skip: skip, timeout: liveTimeout);

  test('public channel message goes from one radio to the other', () async {
    final text = 'canal $tag ${DateTime.now().millisecondsSinceEpoch}';
    final received = waitFor(bob.messages, (m) => !m.outgoing && m.text == text);
    final sent = await alice.sendChannel(0, text);
    expect(sent.status, MessageStatus.sent);
    final m = await received;
    expect(m.conversation, 'ch:0');
    expect(m.senderName, 'Alpha $tag');
  }, skip: skip, timeout: liveTimeout);

  test('direct message is delivered and confirmed by the recipient radio', () async {
    final bobContact = alice.contacts[mcHex(bob.self!.publicKey)]!;
    final text = 'privé $tag ${DateTime.now().millisecondsSinceEpoch}';
    final received = waitFor(bob.messages, (m) => !m.outgoing && m.text == text);
    final sent = await alice.sendDirect(bobContact, text);
    final delivered = waitFor(alice.statusUpdates, (m) => identical(m, sent) && m.status != MessageStatus.sent);
    final m = await received;
    expect(m.conversation, McMessage.directKey(mcHex(alice.self!.publicKey).substring(0, 12)));
    expect(m.senderName, 'Alpha $tag');
    final s = await delivered;
    expect(s.status, MessageStatus.delivered, reason: s.error);
    expect(s.roundTripMs, greaterThan(0));
  }, skip: skip, timeout: liveTimeout);

  test('the other radio answers in the same conversation', () async {
    final aliceContact = bob.contacts[mcHex(alice.self!.publicKey)]!;
    final text = 'réponse $tag';
    final received = waitFor(alice.messages, (m) => !m.outgoing && m.text == text);
    final sent = await bob.sendDirect(aliceContact, text);
    final m = await received;
    expect(m.conversation, McMessage.directKey(mcHex(bob.self!.publicKey).substring(0, 12)));
    await waitFor(bob.statusUpdates, (x) => identical(x, sent) && x.status == MessageStatus.delivered);
  }, skip: skip, timeout: liveTimeout);

  test('messages received while the app was away are kept by the radio', () async {
    await bob.disconnect();
    final text = 'hors ligne $tag';
    await alice.sendChannel(0, text);
    await Future<void>.delayed(const Duration(seconds: 3));
    final received = waitFor(bob.messages, (m) => m.text == text);
    await bob.connect(MeshCoreTcpLink.parse(b!));
    expect((await received).conversation, 'ch:0');
  }, skip: skip, timeout: liveTimeout);

  test('a hashtag channel joined by name on both radios carries messages', () async {
    // Controllers on top of the same clients (not disposed: they would close them).
    final ca = MeshCoreController(client: alice);
    final cb = MeshCoreController(client: bob);
    final name = '#upchat-$tag';
    final chA = await ca.addChannel(name);
    final chB = await cb.addChannel(name);
    try {
      expect(chA.secret, MeshCoreController.hashtagSecret(name));
      expect(chB.secret, chA.secret);
      final convB = McMessage.channelKey(chB.index);
      expect(cb.conversations.map((c) => c.key), contains(convB));
      expect(cb.titleOf(convB), name);
      final text = 'hashtag $tag';
      final received = waitFor(bob.messages, (m) => m.text == text);
      final sent = await ca.send(McMessage.channelKey(chA.index), text);
      expect(sent.status, MessageStatus.sent);
      final m = await received;
      expect(m.conversation, convB);
      await Future<void>.delayed(Duration.zero);
      expect(cb.unread[convB], 1);
      expect(cb.thread(convB).single.text, text);
      expect(ca.thread(McMessage.channelKey(chA.index)).single.outgoing, isTrue);
      cb.markRead(convB);
      expect(cb.totalUnread, 0);
      // It is a channel of its own, not the public one.
      expect(alice.channel(chA.index)!.isPublic, isFalse);
    } finally {
      await ca.removeChannel(chA);
      await cb.removeChannel(chB);
    }
    expect(alice.channel(chA.index), isNull);
  }, skip: skip, timeout: liveTimeout);

  test('a direct message through the controller lands in the contact conversation', () async {
    final ca = MeshCoreController(client: alice);
    final cb = MeshCoreController(client: bob);
    final convA = McMessage.directKey(mcHex(bob.self!.publicKey));
    final convB = McMessage.directKey(mcHex(alice.self!.publicKey));
    expect(ca.titleOf(convA), 'Bravo $tag');
    final text = 'contrôleur $tag';
    final received = waitFor(bob.messages, (m) => m.text == text);
    final sent = await ca.send(convA, text);
    await received;
    await waitFor(alice.statusUpdates, (m) => identical(m, sent) && m.status == MessageStatus.delivered);
    expect(cb.conversations.firstWhere((c) => c.key == convB).title, 'Alpha $tag');
    expect(() => ca.send('dm:000000000000', 'x'), throwsA(isA<McCommandException>()));
  }, skip: skip, timeout: liveTimeout);

  test('Wi-Fi search recognises a real MeshCore companion', () async {
    final host = MeshCoreTcpLink.parse(b!);
    // Bob's app is connected: the probe takes the radio over, as on the
    // real firmware, so the app reconnects afterwards.
    final finder = NetworkRadioFinder(answerTimeout: const Duration(seconds: 3));
    expect(await finder.probeMeshCore(host.host, host.port), isTrue);
    expect(await finder.probe(host.host, host.port), isFalse, reason: 'not a Meshtastic radio');
    await bob.connect(MeshCoreTcpLink.parse(b));
    expect(bob.isReady, isTrue);
    expect(RadioFamily.meshcore.label, 'MeshCore');
  }, skip: skip, timeout: liveTimeout);
}
