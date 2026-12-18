import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';

import 'bitchat_packet.dart';

/// What a phone tells the others about itself (bitchat "announce" payload):
/// TLV entries 0x01 nickname, 0x02 Noise static key (X25519), 0x03 Ed25519
/// signing key. Unknown entries (capabilities, neighbour lists…) are kept.
class Announcement {
  Announcement({required this.nickname, required this.noiseKey, required this.signingKey, this.extra = const []});

  final String nickname;
  final Uint8List noiseKey;
  final Uint8List signingKey;
  final List<(int, Uint8List)> extra;

  Uint8List? encode() {
    final name = utf8.encode(nickname);
    if (name.length > 255 || noiseKey.length > 255 || signingKey.length > 255) return null;
    final out = BytesBuilder();
    void tlv(int t, List<int> v) => out
      ..addByte(t)
      ..addByte(v.length)
      ..add(v);
    tlv(0x01, name);
    tlv(0x02, noiseKey);
    tlv(0x03, signingKey);
    for (final (t, v) in extra) {
      tlv(t, v);
    }
    return out.toBytes();
  }

  static Announcement? decode(Uint8List data) {
    String? nickname;
    Uint8List? noise;
    Uint8List? signing;
    final extra = <(int, Uint8List)>[];
    var p = 0;
    while (p + 2 <= data.length) {
      final t = data[p];
      final n = data[p + 1];
      p += 2;
      if (p + n > data.length) return null;
      final v = Uint8List.fromList(data.sublist(p, p + n));
      p += n;
      switch (t) {
        case 0x01:
          nickname = utf8.decode(v, allowMalformed: true);
        case 0x02:
          noise = v;
        case 0x03:
          signing = v;
        default:
          extra.add((t, v));
      }
    }
    if (nickname == null || noise == null || signing == null) return null;
    return Announcement(nickname: nickname, noiseKey: noise, signingKey: signing, extra: extra);
  }
}

/// A phone's mesh id: the first 8 bytes of SHA-256 of its Noise static key.
Uint8List peerIdFor(Uint8List noiseKey) => Uint8List.fromList(sha256.convert(noiseKey).bytes.sublist(0, 8));

final _ed25519 = Ed25519();

/// This phone's identity on the phone mesh. The keys are kept by the app
/// (encrypted storage) so the id stays the same across launches.
class MeshIdentity {
  MeshIdentity._(this.nickname, this.noisePublic, this._noiseSeed, this._signing, this.signingPublic);

  String nickname;
  final Uint8List noisePublic;
  final Uint8List _noiseSeed;
  final SimpleKeyPair _signing;
  final Uint8List signingPublic;

  Uint8List get peerId => peerIdFor(noisePublic);
  String get peerHex => hex(peerId);

  /// Seeds for storage (32 bytes each).
  Future<Map<String, String>> toJson() async =>
      {'noise': hex(_noiseSeed), 'signing': hex(await _signing.extractPrivateKeyBytes()), 'nickname': nickname};

  static Future<MeshIdentity> fromSeeds({required Uint8List noiseSeed, required Uint8List signingSeed, required String nickname}) async {
    final noise = await X25519().newKeyPairFromSeed(noiseSeed);
    final noisePub = Uint8List.fromList((await noise.extractPublicKey()).bytes);
    final signing = await _ed25519.newKeyPairFromSeed(signingSeed);
    final signingPub = Uint8List.fromList((await signing.extractPublicKey()).bytes);
    return MeshIdentity._(nickname, noisePub, noiseSeed, signing, signingPub);
  }

  static Future<MeshIdentity> fromJson(Map<dynamic, dynamic> j) => fromSeeds(
        noiseSeed: unhex(j['noise'] as String),
        signingSeed: unhex(j['signing'] as String),
        nickname: j['nickname'] as String? ?? 'UpChat',
      );

  static Future<MeshIdentity> generate(String nickname) async {
    final noise = await X25519().newKeyPair();
    final signing = await _ed25519.newKeyPair();
    return fromSeeds(
      noiseSeed: Uint8List.fromList(await noise.extractPrivateKeyBytes()),
      signingSeed: Uint8List.fromList(await signing.extractPrivateKeyBytes()),
      nickname: nickname,
    );
  }

  /// The Noise key pair, for private sessions.
  Future<SimpleKeyPair> noiseKeyPair() => X25519().newKeyPairFromSeed(_noiseSeed);

  Future<Uint8List> sign(Uint8List data) async =>
      Uint8List.fromList((await _ed25519.sign(data, keyPair: _signing)).bytes);

  Announcement announcement() => Announcement(nickname: nickname, noiseKey: noisePublic, signingKey: signingPublic);

  /// A signed packet from this phone.
  Future<BitchatPacket> signed(BitchatPacket p) async => p..signature = await sign(p.signingBytes());
}

Future<bool> verifySignature(BitchatPacket p, Uint8List signingKey) async {
  final sig = p.signature;
  if (sig == null || signingKey.length != 32) return false;
  try {
    return await _ed25519.verify(
      p.signingBytes(),
      signature: Signature(sig, publicKey: SimplePublicKey(signingKey, type: KeyPairType.ed25519)),
    );
  } catch (_) {
    return false;
  }
}

/// Checks a self-signed announcement the way bitchat does: the sender id
/// must derive from the announced Noise key and the signature must match
/// the announced signing key. Returns the announcement when valid.
Future<Announcement?> verifyAnnouncement(BitchatPacket p, {DateTime? now}) async {
  if (p.type != BitchatType.announce) return null;
  final skew = ((now ?? DateTime.now()).millisecondsSinceEpoch - p.timestamp).abs();
  if (skew > 10 * 60 * 1000) return null;
  final a = Announcement.decode(p.payload);
  if (a == null || a.signingKey.length != 32 || a.noiseKey.length != 32) return null;
  if (hex(peerIdFor(a.noiseKey)) != p.senderHex) return null;
  return await verifySignature(p, a.signingKey) ? a : null;
}
