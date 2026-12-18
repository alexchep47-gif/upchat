import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/mesh_packet.dart';

void main() {
  MeshPacket sample({Uint8List? to, int size = 20}) => MeshPacket(
        type: PacketType.message,
        ttl: maxTtl,
        timestamp: 1766000000123,
        senderId: Uint8List.fromList(List.generate(8, (i) => i + 1)),
        recipientId: to,
        payload: Uint8List.fromList(utf8.encode('x' * size)),
      );

  test('encodes and decodes, with and without recipient, padded to a block', () {
    for (final to in [null, broadcastId, Uint8List.fromList(List.filled(8, 7))]) {
      final p = sample(to: to);
      final bytes = p.encode()!;
      expect(bytes.length, 256, reason: 'remplissage');
      final back = MeshPacket.decode(bytes)!;
      expect(back.type, p.type);
      expect(back.ttl, p.ttl);
      expect(back.timestamp, p.timestamp);
      expect(back.senderHex, p.senderHex);
      expect(back.recipientId == null ? null : hex(back.recipientId!), to == null ? null : hex(to));
      expect(utf8.decode(back.payload), utf8.decode(p.payload));
    }
  });

  test('a packet too large to pad keeps its size; one write holds 512 bytes', () {
    expect(sample(size: 300).encode()!.length, 512);
    final big = sample(size: 1000).encode(padding: false)!;
    expect(MeshPacket.decode(big)!.payload.length, 1000);
  });

  test('garbage, truncated or other-version bytes are refused', () {
    final bytes = sample().encode(padding: false)!;
    expect(MeshPacket.decode(Uint8List.sublistView(bytes, 0, bytes.length - 3)), isNull);
    expect(MeshPacket.decode(Uint8List.fromList([9, ...bytes.skip(1)])), isNull);
    expect(MeshPacket.decode(Uint8List(40)), isNull);
  });

  test('the signature holds after a relay lowers the TTL, and not after a change', () async {
    final me = await MeshIdentity.generate('Moi');
    final p = await me.signed(sample());
    final relayed = MeshPacket.decode(p.copyWith(ttl: 3).encode()!)!;
    expect(await verifySignature(relayed, me.signingPublic), isTrue);
    final bytes = p.encode()!;
    bytes[30] ^= 1; // In the payload.
    expect(await verifySignature(MeshPacket.decode(bytes)!, me.signingPublic), isFalse);
  });
}
