import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/mesh_packet.dart';
import 'package:upchat/phone_mesh/noise.dart';

/// UpChat's Noise XX against the official test vector of the Noise
/// reference suite (cacophony, test/fixtures/noise_xx_vector.json): same
/// keys in, the same bytes must come out, message after message.
void main() {
  final v = jsonDecode(File('test/fixtures/noise_xx_vector.json').readAsStringSync()) as Map<String, dynamic>;
  Uint8List b(String k) => unhex(v[k] as String);
  final msgs = [for (final m in v['messages'] as List) (unhex(m['payload'] as String), unhex(m['ciphertext'] as String))];

  test('handshake and first transport messages match the reference vector byte for byte', () async {
    final x = X25519();
    final i = await NoiseHandshake.create(
      initiator: true,
      staticKey: await x.newKeyPairFromSeed(b('init_static')),
      prologue: b('init_prologue'),
      ephemeralSeed: b('init_ephemeral'),
    );
    final r = await NoiseHandshake.create(
      initiator: false,
      staticKey: await x.newKeyPairFromSeed(b('resp_static')),
      prologue: b('resp_prologue'),
      ephemeralSeed: b('resp_ephemeral'),
    );

    final m1 = await i.writeMessage1(msgs[0].$1);
    expect(hex(m1), hex(msgs[0].$2));
    expect(hex(await r.readMessage1(m1)), hex(msgs[0].$1));

    final m2 = await r.writeMessage2(msgs[1].$1);
    expect(hex(m2), hex(msgs[1].$2));
    expect(hex(await i.readMessage2(m2)), hex(msgs[1].$1));

    final m3 = await i.writeMessage3(msgs[2].$1);
    expect(hex(m3), hex(msgs[2].$2));
    expect(hex(await r.readMessage3(m3)), hex(msgs[2].$1));

    expect(hex(i.handshakeHash), v['handshake_hash']);
    expect(hex(r.handshakeHash), v['handshake_hash']);

    // Transport: UpChat puts the 4-byte counter in front; the rest is the
    // standard ciphertext. Messages keep alternating: after the initiator's
    // third handshake message, the responder speaks.
    final si = await i.split();
    final sr = await r.split();
    var fromI = false;
    for (final (plain, cipher) in msgs.skip(3).take(6)) {
      final sender = fromI ? si : sr;
      final receiver = fromI ? sr : si;
      final c = await sender.encrypt(plain);
      expect(hex(c.sublist(4)), hex(cipher));
      expect(hex(await receiver.decrypt(c)), hex(plain));
      fromI = !fromI;
    }
  });

  test('a replayed or altered message is refused', () async {
    final x = X25519();
    final i = await NoiseHandshake.create(initiator: true, staticKey: await x.newKeyPair());
    final r = await NoiseHandshake.create(initiator: false, staticKey: await x.newKeyPair());
    await r.readMessage1(await i.writeMessage1());
    await i.readMessage2(await r.writeMessage2());
    await r.readMessage3(await i.writeMessage3());
    final si = await i.split();
    final sr = await r.split();
    final c = await si.encrypt(utf8.encode('secret'));
    expect(utf8.decode(await sr.decrypt(c)), 'secret');
    await expectLater(sr.decrypt(c), throwsA(isA<NoiseException>()), reason: 'rejoué');
    final altered = Uint8List.fromList(await si.encrypt(utf8.encode('autre')));
    altered[6] ^= 1;
    await expectLater(sr.decrypt(altered), throwsA(isA<NoiseException>()), reason: 'altéré');
  });
}
