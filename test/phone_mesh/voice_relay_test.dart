import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/file_packet.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/mesh_packet.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/sealed.dart';

import 'memory_air.dart';

Uint8List _sound(int n, [int seed = 1]) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  group('file packet', () {
    test('round trip, with duration and id', () {
      final f = FilePacket(name: 'voix.m4a', mime: 'audio/mp4', content: _sound(30000), durationMs: 7300, id: 'abc');
      final back = FilePacket.decode(f.encode()!)!;
      expect(back.name, 'voix.m4a');
      expect(back.mime, 'audio/mp4');
      expect(back.content, f.content);
      expect(back.durationMs, 7300);
      expect(back.id, 'abc');
    });

    test('unknown fields are skipped, truncated data refused, too big refused', () {
      final bytes = FilePacket(name: 'a', mime: 'audio/mp4', content: _sound(10)).encode()!;
      final withExtra = Uint8List.fromList([0x7E, 0, 2, 9, 9, ...bytes]);
      expect(FilePacket.decode(withExtra)!.content, hasLength(10));
      expect(FilePacket.decode(Uint8List.sublistView(bytes, 0, bytes.length - 1)), isNull);
      expect(FilePacket(name: 'a', mime: 'audio/mp4', content: _sound(FilePacket.maxContent + 1)).encode(), isNull);
    });
  });

  group('sealed', () {
    test('only the recipient opens it, and it names the true sender', () async {
      final alice = await X25519().newKeyPair();
      final bob = await X25519().newKeyPair();
      final eve = await X25519().newKeyPair();
      final bobPub = Uint8List.fromList((await bob.extractPublicKey()).bytes);
      final data = await Sealed.seal(sender: alice, recipient: bobPub, plain: [1, 2, 3], ad: [9]);
      final opened = await Sealed.open(me: bob, data: data, ad: [9]);
      expect(opened, isNotNull);
      expect(opened!.$1, (await alice.extractPublicKey()).bytes);
      expect(opened.$2, [1, 2, 3]);
      expect(await Sealed.open(me: eve, data: data, ad: [9]), isNull, reason: 'not for Eve');
      expect(await Sealed.open(me: bob, data: data, ad: [8]), isNull, reason: 'header changed');
      final tampered = Uint8List.fromList(data)..[70] ^= 1;
      expect(await Sealed.open(me: bob, data: tampered, ad: [9]), isNull);
      // Eve cannot pass herself off as Alice: she would need Alice's key.
      final forged = Uint8List.fromList(await Sealed.seal(sender: eve, recipient: bobPub, plain: [1], ad: [9]));
      forged.setRange(33, 65, (await alice.extractPublicKey()).bytes);
      expect(await Sealed.open(me: bob, data: forged, ad: [9]), isNull);
    });
  });

  group('over the mesh (A — B — C)', () {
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

    test('a voice message reaches everyone, in fragments, sound intact', () async {
      final sound = _sound(25000);
      final sent = await a.sendVoice(sound, mime: 'audio/mp4', durationMs: 9800);
      await air.settle();
      final got = c.messages.single;
      expect(got.voice!.durationMs, 9800);
      expect(got.voice!.mime, 'audio/mp4');
      expect(got.hops, 1);
      expect(await c.audio.get(got.id), sound);
      expect(await a.audio.get(sent.id), sound);
      expect(air.largest, lessThanOrEqualTo(512), reason: 'every write fits a Bluetooth packet');
      expect(got.preview, 'Message vocal (0:10)');
    });

    test('a private voice message, encrypted, with delivery receipt', () async {
      final sound = _sound(12000, 2);
      final m = await a.sendPrivateVoice(c.myId, sound, mime: 'audio/mp4', durationMs: 4000);
      await air.settle();
      await air.settle();
      final got = c.messages.singleWhere((x) => x.peer == a.myId);
      expect(got.voice, isNotNull);
      expect(await c.audio.get(got.id), sound);
      expect(b.messages, isEmpty, reason: 'Bruno relays it but cannot read it');
      expect(m.status, PrivateStatus.delivered);
    });

    test('Bruno carries a sealed message to Chloé after Alice has gone', () async {
      await c.stop();
      await air.settle();
      final m = await a.sendPrivate(c.myId, 'je pars, Bruno te le donnera');
      await air.settle();
      await a.stop();
      await air.settle();
      expect(b.stored.where((s) => s.recipient == c.myId), isNotEmpty);
      await c.start();
      await air.settle();
      await air.settle();
      expect(c.messages.where((x) => x.peer == a.myId).map((x) => x.text), ['je pars, Bruno te le donnera']);
      expect(c.peerNameOrNull(a.myId), 'Alice');
      // Chloé's receipt is sealed back for Alice, and Bruno keeps it too.
      expect(b.stored.where((s) => s.recipient == a.myId), isNotEmpty);
      await a.start();
      await air.settle();
      await air.settle();
      expect(m.status, PrivateStatus.delivered);
    });

    test('a forged sealed message is refused', () async {
      // Eve claims to be Alice but seals with her own key.
      final eve = await MeshIdentity.generate('Eve');
      final ts = DateTime.now().millisecondsSinceEpoch;
      final data = await Sealed.seal(
        sender: await eve.noiseKeyPair(),
        recipient: c.identity.noisePublic,
        plain: [0x01, 0, 1, 0x78, 1, 1, 0x68],
        ad: '${a.myId}>${c.myId}@$ts'.codeUnits,
      );
      final p = MeshPacket(
          type: PacketType.sealed, ttl: maxTtl, timestamp: ts, senderId: a.identity.peerId, recipientId: c.identity.peerId, payload: data);
      await c.handle('X', p.encode()!);
      expect(c.messages, isEmpty);
    });

    test('positions shared by choice reach the others', () async {
      await a.sharePosition(PeerPosition(48.8566, 2.3522, 12, DateTime.now()));
      await air.settle();
      final pos = c.peers[a.myId]!.position!;
      expect(pos.latitude, closeTo(48.8566, 1e-6));
      expect(pos.longitude, closeTo(2.3522, 1e-6));
      expect(pos.accuracy, 12);
      expect(b.peers[c.myId]!.position, isNull, reason: 'Chloé shares nothing');
    });

    test('keys remembered from before allow a sealed message without hearing the phone again', () async {
      final known = [for (final p in a.peers.values) MeshPeer.fromJson(p.toJson())!];
      await a.stop();
      a.dispose();
      await c.stop();
      await air.settle();
      a = PhoneMesh(identity: a.identity, transport: air.node('A', ['B']), knownPeers: known);
      await a.start();
      await air.settle();
      expect(a.activePeers.any((p) => p.id == c.myId), isFalse);
      final m = await a.sendPrivate(c.myId, 'tu étais là hier');
      await air.settle();
      expect(m.status, PrivateStatus.sent);
      await c.start();
      await air.settle();
      await air.settle();
      expect(c.messages.map((x) => x.text), contains('tu étais là hier'));
    });

    test('relaying for others can be turned off', () async {
      b.relayEnabled = false;
      await c.stop();
      await air.settle();
      await a.sendPrivate(c.myId, 'personne ne le garde');
      await air.settle();
      expect(b.stored, isEmpty);
    });
  });
}

extension on PhoneMesh {
  String? peerNameOrNull(String id) => peers[id]?.nickname;
}
