import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/bitchat_packet.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'dart:async';
import 'dart:math';

/// Interoperability with bitchat, both ways, against bitchat-android's own
/// protocol code (compiled on the JVM by tool/bitchat_interop):
///  - test/fixtures/bitchat_packets.json was written by bitchat's code;
///    UpChat must read and verify it;
///  - UpChat writes build/upchat_packets.json; `bitchat-interop check`
///    (run in CI) must accept it with bitchat's decoder and verifier.
void main() {
  final fixture = jsonDecode(File('test/fixtures/bitchat_packets.json').readAsStringSync()) as Map<String, dynamic>;

  test('UpChat reads and verifies packets made by bitchat', () async {
    final ann = BitchatPacket.decode(unhex(fixture['announce'] as String))!;
    expect(ann.type, BitchatType.announce);
    final a = await verifyAnnouncement(ann, now: DateTime.fromMillisecondsSinceEpoch(ann.timestamp));
    expect(a, isNotNull, reason: 'bitchat’s self-signed announcement is valid');
    expect(a!.nickname, fixture['nickname']);
    expect(ann.senderHex, fixture['peerId']);
    expect(hex(a.signingKey), fixture['signingKey']);
    expect(hex(peerIdFor(a.noiseKey)), fixture['peerId']);

    for (final m in (fixture['messages'] as List).cast<Map<String, dynamic>>()) {
      final p = BitchatPacket.decode(unhex(m['hex'] as String))!;
      expect(p.type, BitchatType.message);
      expect(p.isBroadcast, isTrue);
      expect(utf8.decode(p.payload), m['text']);
      expect(p.ttl, m['ttl']);
      expect(await verifySignature(p, a.signingKey), isTrue, reason: 'signature of “${m['text']}” (ttl ${m['ttl']})');
      // Relaying keeps it valid for bitchat: same bytes but the TTL.
      final relayed = BitchatPacket.decode(p.copyWith(ttl: p.ttl - 1).encode()!)!;
      expect(await verifySignature(relayed, a.signingKey), isTrue);
      if (m['compressed'] == true) {
        final raw = unhex(m['hex'] as String);
        expect(raw[11] & BitchatFlags.isCompressed, isNot(0), reason: 'bitchat sent it compressed');
        expect(relayed.encode()![11] & BitchatFlags.isCompressed, isNot(0), reason: 'relayed as received');
      }
    }
    // A changed byte breaks the signature.
    final bad = unhex((fixture['messages'] as List).first['hex'] as String);
    bad[40] ^= 1;
    final tampered = BitchatPacket.decode(bad);
    expect(tampered == null || !await verifySignature(tampered, a.signingKey), isTrue);
  });

  test('a long message cut in fragments by bitchat arrives whole in UpChat', () async {
    final me = await MeshIdentity.generate('Moi');
    final mesh = PhoneMesh(identity: me, transport: _NoLinks());
    final ann = unhex(fixture['announce'] as String);
    // The announcement is 10 minutes valid: replay it with its own clock.
    final a = BitchatPacket.decode(ann)!;
    expect(await verifyAnnouncement(a, now: DateTime.fromMillisecondsSinceEpoch(a.timestamp)), isNotNull);
    mesh.peers[a.senderHex] = MeshPeer(
      id: a.senderHex, nickname: 'Bob bitchat', signingKey: unhex(fixture['signingKey'] as String), lastSeen: DateTime.now(), direct: true);
    final f = fixture['fragmented'] as Map<String, dynamic>;
    final parts = (f['parts'] as List).cast<String>();
    expect(parts.length, greaterThan(1));
    for (final h in parts.reversed) {
      await mesh.handle('bob', unhex(h));
    }
    expect(mesh.messages.single.text, f['text']);
    expect(mesh.messages.single.nickname, 'Bob bitchat');
  });

  test('UpChat writes packets for bitchat (checked by bitchat’s code in CI)', () async {
    final me = await MeshIdentity.fromSeeds(
      noiseSeed: Uint8List.fromList(List.generate(32, (i) => 200 - i)),
      signingSeed: Uint8List.fromList(List.generate(32, (i) => 50 + i)),
      nickname: 'Alice UpChat',
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final ann = await me.signed(BitchatPacket(
      type: BitchatType.announce,
      ttl: bitchatMaxTtl,
      timestamp: now,
      senderId: me.peerId,
      payload: me.announcement().encode()!,
    ));
    Future<BitchatPacket> msg(String text, int ts) => me.signed(BitchatPacket(
          type: BitchatType.message,
          ttl: bitchatMaxTtl,
          timestamp: ts,
          senderId: me.peerId,
          recipientId: bitchatBroadcast,
          payload: Uint8List.fromList(utf8.encode(text)),
        ));
    final texts = ['Bonjour depuis UpChat 👋', 'Accents : é è à ç — ok', 'Long ' * 60];
    final packets = [for (final (i, t) in texts.indexed) await msg(t, now + i + 1)];
    // Our own checks first.
    expect(await verifyAnnouncement(BitchatPacket.decode(ann.encode()!)!), isNotNull);
    for (final p in packets) {
      final back = BitchatPacket.decode(p.encode()!)!;
      expect(await verifySignature(back, me.signingPublic), isTrue);
      expect(p.encode()!.length % 256, 0, reason: 'padded like bitchat');
    }
    final rnd = Random(7);
    final letters = String.fromCharCodes(List.generate(1500, (_) => 'abcdefghijklmnopqrstuvwxyz '.codeUnitAt(rnd.nextInt(27))));
    final bigText = '$letters fin';
    final big = await msg(bigText, now + 10);
    final parts = fragment(big, Random(1));
    expect(parts.length, greaterThan(1));
    expect(parts.every((p) => p.length <= 512), isTrue, reason: 'each piece fits one Bluetooth write');
    Directory('build').createSync(recursive: true);
    File('build/upchat_packets.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'peerId': me.peerHex,
      'nickname': me.nickname,
      'announce': hex(ann.encode()!),
      'messages': [
        for (final (i, p) in packets.indexed) {'text': texts[i], 'hex': hex(p.encode()!)},
        // Relayed once by UpChat.
        {'text': texts.first, 'hex': hex(packets.first.copyWith(ttl: 6).encode()!)},
      ],
      'fragmented': {'text': bigText, 'parts': [for (final p in parts) hex(p)]},
    }));
  });

  test('padding: sizes and removal match bitchat', () {
    expect(optimalBlockSize(100), 256);
    expect(optimalBlockSize(240), 256);
    expect(optimalBlockSize(241), 512);
    expect(optimalBlockSize(3000), 3000);
    final padded = Uint8List.fromList([1, 2, 3, 4, 4, 4, 4]);
    expect(unpad(padded), [1, 2, 3]);
    final notPadded = Uint8List.fromList([1, 2, 3, 9]);
    expect(identical(unpad(notPadded), notPadded), isTrue);
  });
}

class _NoLinks implements PhoneMeshTransport {
  @override
  Stream<(String, Uint8List)> get incoming => const Stream.empty();
  @override
  Stream<int> get links => const Stream.empty();
  @override
  Future<void> start(Uint8List peerId) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> send(Uint8List packet, {String? except}) async {}
}
