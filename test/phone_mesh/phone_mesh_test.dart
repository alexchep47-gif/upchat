import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/mesh_packet.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';

import 'memory_air.dart';

/// The mesh logic over three phones in a line, A — B — C (A and C out of
/// each other's range). The links here are in memory; the Bluetooth link
/// itself is the platform code, checked on real phones.
void main() {
  late MemoryAir air;
  late PhoneMesh a, b, c;

  setUp(() async {
    air = MemoryAir();
    a = PhoneMesh(identity: await MeshIdentity.generate('Alice'), transport: air.node('A', ['B']));
    b = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: air.node('B', ['A', 'C']));
    c = PhoneMesh(identity: await MeshIdentity.generate('Chloé'), transport: air.node('C', ['B']));
    for (final m in [a, b, c]) {
      await m.start();
    }
    await air.settle();
  });

  tearDown(() async {
    for (final m in [a, b, c]) {
      await m.stop();
    }
  });

  test('phones learn each other, even two hops away', () async {
    expect(a.peers.values.map((p) => p.nickname), containsAll(['Bruno', 'Chloé']));
    expect(c.peers.values.map((p) => p.nickname), containsAll(['Alice', 'Bruno']));
    expect(a.peers[b.myId]!.direct, isTrue);
    expect(a.peers[c.myId]!.direct, isFalse, reason: 'Chloé is heard through Bruno');
  });

  test('a message reaches the phone two hops away once, relayed by the middle one', () async {
    await a.send('Bonjour à tous 👋');
    await air.settle();
    expect(c.messages.where((m) => m.text == 'Bonjour à tous 👋'), hasLength(1));
    final got = c.messages.single;
    expect(got.nickname, 'Alice');
    expect(got.hops, 1);
    expect(b.messages.single.hops, 0);
    expect(a.messages.single.mine, isTrue);
    expect(a.messages, hasLength(1), reason: 'its own message does not come back as received');
  });

  test('a long message goes through in fragments', () async {
    final long = List.generate(300, (i) => 'mot$i').join(' ');
    await c.send(long);
    await air.settle();
    expect(a.messages.single.text, long);
    expect(air.largest, lessThanOrEqualTo(512));
  });

  test('forged and unknown messages are refused', () async {
    final stranger = await MeshIdentity.generate('Inconnu');
    final p = await stranger.signed(MeshPacket(
      type: PacketType.message,
      ttl: 7,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      senderId: stranger.peerId,
      recipientId: broadcastId,
      payload: Uint8List.fromList(utf8.encode('sans annonce')),
    ));
    await b.handle('X', p.encode()!);
    expect(b.messages, isEmpty, reason: 'never announced: signing key unknown');

    // Pretends to be Alice, signed with another key.
    final fake = await stranger.signed(MeshPacket(
      type: PacketType.message,
      ttl: 7,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      senderId: a.identity.peerId,
      recipientId: broadcastId,
      payload: Uint8List.fromList(utf8.encode('faux')),
    ));
    await b.handle('X', fake.encode()!);
    expect(b.messages, isEmpty);
  });

  test('leaving removes the phone from the others’ lists (but its keys are kept)', () async {
    await c.stop();
    await air.settle();
    expect(a.activePeers.any((p) => p.id == c.myId), isFalse);
    expect(b.activePeers.any((p) => p.id == c.myId), isFalse);
    expect(a.peers[c.myId]!.noiseKey, isNotNull, reason: 'for sealed private messages while it is away');
  });

  group('private messages', () {
    bool leaked(String text) {
      final needle = utf8.encode(text);
      for (final pkt in air.log) {
        for (var i = 0; i + needle.length <= pkt.length; i++) {
          var same = true;
          for (var j = 0; j < needle.length && same; j++) {
            same = pkt[i + j] == needle[j];
          }
          if (same) return true;
        }
      }
      return false;
    }

    test('reach the phone two hops away, encrypted, with delivery and read receipts', () async {
      final sent = await a.sendPrivate(c.myId, 'Rendez-vous au refuge, seul toi le sais');
      await air.settle();
      final got = c.messages.where((m) => m.peer == a.myId).toList();
      expect(got.map((m) => m.text), ['Rendez-vous au refuge, seul toi le sais']);
      expect(got.single.hops, 1, reason: 'relayé par Bruno');
      expect(b.messages.where((m) => m.isPrivate), isEmpty, reason: 'Bruno relaie sans pouvoir lire');
      expect(leaked('Rendez-vous'), isFalse, reason: 'jamais en clair sur les ondes');
      expect(sent.status, PrivateStatus.delivered);
      expect(a.hasSession(c.myId) && c.hasSession(a.myId), isTrue);
      expect(a.fingerprint(c.myId), c.myFingerprint);

      await c.markPrivateRead(a.myId);
      await air.settle();
      expect(sent.status, PrivateStatus.read);

      final back = await c.sendPrivate(a.myId, 'Bien reçu');
      await air.settle();
      expect(a.messages.where((m) => m.peer == c.myId && !m.mine).map((m) => m.text), ['Bien reçu']);
      expect(back.status, PrivateStatus.delivered);
    });

    test('both phones starting at once still end with one session', () async {
      final x = a.sendPrivate(c.myId, 'de A');
      final y = c.sendPrivate(a.myId, 'de C');
      await Future.wait([x, y]);
      await air.settle();
      await air.settle();
      expect(c.messages.where((m) => m.peer == a.myId && !m.mine).map((m) => m.text), ['de A']);
      expect(a.messages.where((m) => m.peer == c.myId && !m.mine).map((m) => m.text), ['de C']);
    });

    test('a phone that restarted (session lost) gets the next messages', () async {
      await a.sendPrivate(c.myId, 'avant');
      await air.settle();
      // Chloé restarts: same identity, no session in memory.
      await c.stop();
      c.dispose();
      c = PhoneMesh(identity: c.identity, transport: air.node('C', ['B']));
      await c.start();
      await air.settle();
      final m = await a.sendPrivate(c.myId, 'après redémarrage');
      await air.settle();
      await air.settle();
      expect(c.messages.where((x) => x.peer == a.myId).map((x) => x.text), contains('après redémarrage'));
      expect(m.status, PrivateStatus.delivered);
    });

    test('a message to a phone out of range waits and goes when it is back', () async {
      await c.stop();
      await air.settle();
      final m = await a.sendPrivate(c.myId, 'quand tu reviens');
      await air.settle();
      expect(m.status, PrivateStatus.sent, reason: 'sealed to its key, carried by the others');
      expect(b.stored.where((s) => s.recipient == c.myId), isNotEmpty, reason: 'Bruno keeps it for Chloé');
      await c.start();
      await air.settle();
      await air.settle();
      expect(c.messages.where((x) => x.peer == a.myId).map((x) => x.text), ['quand tu reviens']);
      expect(m.status, PrivateStatus.delivered);
    });
  });
}
