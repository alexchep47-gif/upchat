import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/bitchat_packet.dart';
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
    final p = await stranger.signed(BitchatPacket(
      type: BitchatType.message,
      ttl: 7,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      senderId: stranger.peerId,
      recipientId: bitchatBroadcast,
      payload: Uint8List.fromList(utf8.encode('sans annonce')),
    ));
    await b.handle('X', p.encode()!);
    expect(b.messages, isEmpty, reason: 'never announced: signing key unknown');

    // Pretends to be Alice, signed with another key.
    final fake = await stranger.signed(BitchatPacket(
      type: BitchatType.message,
      ttl: 7,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      senderId: a.identity.peerId,
      recipientId: bitchatBroadcast,
      payload: Uint8List.fromList(utf8.encode('faux')),
    ));
    await b.handle('X', fake.encode()!);
    expect(b.messages, isEmpty);
  });

  test('leaving removes the phone from the others’ lists', () async {
    await c.stop();
    await air.settle();
    expect(a.peers.containsKey(c.myId), isFalse);
    expect(b.peers.containsKey(c.myId), isFalse);
  });
}

/// In-memory links between named phones.
