import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Noise_XX_25519_ChaChaPoly_SHA256, for private messages between two
/// phones (https://noiseprotocol.org/noise.html).
///
///   -> e
///   <- e, ee, s, es
///   -> s, se
///
/// After the third message both phones hold two keys (one per direction)
/// and each knows the other's static key, which is the key their mesh id
/// is derived from: a phone cannot pretend to be another.
const noiseProtocolName = 'Noise_XX_25519_ChaChaPoly_SHA256';

final _x25519 = X25519();
final _aead = Chacha20.poly1305Aead();
final _sha256 = Sha256();
final _hmac = Hmac.sha256();

class NoiseException implements Exception {
  NoiseException(this.message);
  final String message;
  @override
  String toString() => 'Noise: $message';
}

Future<Uint8List> _hash(List<int> data) async => Uint8List.fromList((await _sha256.hash(data)).bytes);

Future<Uint8List> _hmacOf(List<int> key, List<int> data) async =>
    Uint8List.fromList((await _hmac.calculateMac(data, secretKey: SecretKey(key))).bytes);

/// HKDF from the Noise spec (two outputs).
Future<(Uint8List, Uint8List)> _hkdf(List<int> chainingKey, List<int> ikm) async {
  final temp = await _hmacOf(chainingKey, ikm);
  final out1 = await _hmacOf(temp, [1]);
  final out2 = await _hmacOf(temp, [...out1, 2]);
  return (out1, out2);
}

/// Noise nonce for ChaChaPoly: 4 zero bytes then the counter, little-endian.
Uint8List _nonce(int n) {
  final b = Uint8List(12);
  final d = ByteData.sublistView(b);
  d.setUint32(4, n & 0xFFFFFFFF, Endian.little);
  d.setUint32(8, (n ~/ 0x100000000) & 0xFFFFFFFF, Endian.little);
  return b;
}

Future<Uint8List> _encrypt(Uint8List key, int n, List<int> ad, List<int> plain) async {
  final box = await _aead.encrypt(plain, secretKey: SecretKey(key), nonce: _nonce(n), aad: ad);
  return Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
}

Future<Uint8List> _decrypt(Uint8List key, int n, List<int> ad, Uint8List data) async {
  if (data.length < 16) throw NoiseException('message trop court');
  final box = SecretBox(
    Uint8List.sublistView(data, 0, data.length - 16),
    nonce: _nonce(n),
    mac: Mac(Uint8List.sublistView(data, data.length - 16)),
  );
  try {
    return Uint8List.fromList(await _aead.decrypt(box, secretKey: SecretKey(key), aad: ad));
  } on SecretBoxAuthenticationError {
    throw NoiseException('message altéré ou mauvaise clé');
  }
}

Future<Uint8List> _dh(SimpleKeyPair mine, Uint8List theirs) async {
  final shared = await _x25519.sharedSecretKey(keyPair: mine, remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519));
  return Uint8List.fromList(await shared.extractBytes());
}

/// One side of the XX handshake.
class NoiseHandshake {
  NoiseHandshake._(this.initiator, this._static, this._staticPublic);

  /// [staticKey] is this phone's Noise key pair (the one announced).
  /// [ephemeralSeed] fixes the ephemeral key: for test vectors only.
  static Future<NoiseHandshake> create({
    required bool initiator,
    required SimpleKeyPair staticKey,
    List<int> prologue = const [],
    Uint8List? ephemeralSeed,
  }) async {
    final pub = Uint8List.fromList((await staticKey.extractPublicKey()).bytes);
    final h = NoiseHandshake._(initiator, staticKey, pub).._ephemeralSeed = ephemeralSeed;
    // The name is exactly 32 bytes long: it is the initial hash as is.
    final name = utf8.encode(noiseProtocolName);
    h._h = name.length == 32 ? Uint8List.fromList(name) : await _hash(name);
    h._ck = Uint8List.fromList(h._h);
    await h._mixHash(prologue);
    return h;
  }

  final bool initiator;
  final SimpleKeyPair _static;
  final Uint8List _staticPublic;
  Uint8List? _ephemeralSeed;
  late Uint8List _h;
  late Uint8List _ck;
  Uint8List? _k;
  int _n = 0;
  SimpleKeyPair? _e;
  Uint8List? _re;
  Uint8List? remoteStatic;
  int _step = 0;
  final started = DateTime.now();

  bool get complete => _step >= 3;

  /// The handshake hash (the same on both sides once complete).
  Uint8List get handshakeHash => _h;

  Future<void> _mixHash(List<int> data) async => _h = await _hash([..._h, ...data]);

  Future<void> _mixKey(List<int> ikm) async {
    final (ck, k) = await _hkdf(_ck, ikm);
    _ck = ck;
    _k = k;
    _n = 0;
  }

  Future<Uint8List> _encryptAndHash(List<int> plain) async {
    final k = _k;
    final out = k == null ? Uint8List.fromList(plain) : await _encrypt(k, _n++, _h, plain);
    await _mixHash(out);
    return out;
  }

  Future<Uint8List> _decryptAndHash(Uint8List data) async {
    final k = _k;
    final out = k == null ? Uint8List.fromList(data) : await _decrypt(k, _n++, _h, data);
    await _mixHash(data);
    return out;
  }

  Future<Uint8List> _newEphemeral() async {
    final seed = _ephemeralSeed;
    final e = seed != null ? await _x25519.newKeyPairFromSeed(seed) : await _x25519.newKeyPair();
    _e = e;
    return Uint8List.fromList((await e.extractPublicKey()).bytes);
  }

  void _expect(bool asInitiator, int step) {
    if (initiator != asInitiator || _step != step) throw NoiseException('ordre de la poignée de main');
  }

  /// -> e (initiator). 32 bytes plus the payload.
  Future<Uint8List> writeMessage1([List<int> payload = const []]) async {
    _expect(true, 0);
    final e = await _newEphemeral();
    await _mixHash(e);
    final p = await _encryptAndHash(payload);
    _step = 1;
    return Uint8List.fromList([...e, ...p]);
  }

  /// Responder: reads message 1, returns its payload.
  Future<Uint8List> readMessage1(Uint8List m1) async {
    _expect(false, 0);
    if (m1.length < 32) throw NoiseException('message 1 invalide');
    _re = Uint8List.fromList(m1.sublist(0, 32));
    await _mixHash(_re!);
    final p = await _decryptAndHash(Uint8List.sublistView(m1, 32));
    _step = 1;
    return p;
  }

  /// <- e, ee, s, es (responder). 96 bytes plus the payload.
  Future<Uint8List> writeMessage2([List<int> payload = const []]) async {
    _expect(false, 1);
    final e = await _newEphemeral();
    await _mixHash(e);
    await _mixKey(await _dh(_e!, _re!)); // ee
    final s = await _encryptAndHash(_staticPublic);
    await _mixKey(await _dh(_static, _re!)); // es
    final p = await _encryptAndHash(payload);
    _step = 2;
    return Uint8List.fromList([...e, ...s, ...p]);
  }

  /// Initiator: reads message 2 (learns the other's static key), returns
  /// its payload.
  Future<Uint8List> readMessage2(Uint8List m2) async {
    _expect(true, 1);
    if (m2.length < 32 + 48 + 16) throw NoiseException('message 2 invalide');
    _re = Uint8List.fromList(m2.sublist(0, 32));
    await _mixHash(_re!);
    await _mixKey(await _dh(_e!, _re!)); // ee
    remoteStatic = await _decryptAndHash(Uint8List.sublistView(m2, 32, 80));
    await _mixKey(await _dh(_e!, remoteStatic!)); // es
    final p = await _decryptAndHash(Uint8List.sublistView(m2, 80));
    _step = 2;
    return p;
  }

  /// -> s, se (initiator). 64 bytes plus the payload; done.
  Future<Uint8List> writeMessage3([List<int> payload = const []]) async {
    _expect(true, 2);
    final s = await _encryptAndHash(_staticPublic);
    await _mixKey(await _dh(_static, _re!)); // se
    final p = await _encryptAndHash(payload);
    _step = 3;
    return Uint8List.fromList([...s, ...p]);
  }

  /// Responder: reads message 3 (learns the other's static key); done.
  Future<Uint8List> readMessage3(Uint8List m3) async {
    _expect(false, 2);
    if (m3.length < 48 + 16) throw NoiseException('message 3 invalide');
    remoteStatic = await _decryptAndHash(Uint8List.sublistView(m3, 0, 48));
    await _mixKey(await _dh(_e!, remoteStatic!)); // se
    final p = await _decryptAndHash(Uint8List.sublistView(m3, 48));
    _step = 3;
    return p;
  }

  /// The two transport keys, once the handshake is complete.
  Future<NoiseSession> split() async {
    if (!complete || remoteStatic == null) throw NoiseException('poignée de main incomplète');
    final (k1, k2) = await _hkdf(_ck, const []);
    return NoiseSession(
      send: initiator ? k1 : k2,
      receive: initiator ? k2 : k1,
      remoteStatic: remoteStatic!,
      handshakeHash: _h,
    );
  }
}

/// An established session: encrypts with an explicit 4-byte counter in
/// front (so messages may arrive out of order, after relays), and
/// refuses replays within a 1024-message window.
class NoiseSession {
  NoiseSession({required Uint8List send, required Uint8List receive, required this.remoteStatic, required this.handshakeHash})
      : _send = send,
        _receive = receive;

  final Uint8List _send;
  final Uint8List _receive;
  final Uint8List remoteStatic;
  final Uint8List handshakeHash;
  final established = DateTime.now();
  int _sent = 0;
  int _highest = -1;
  final _window = <int>{};

  Future<Uint8List> encrypt(List<int> plain) async {
    if (_sent >= 0xFFFFFFFF) throw NoiseException('session usée');
    final n = _sent++;
    final c = await _encrypt(_send, n, const [], plain);
    return Uint8List.fromList([n >> 24 & 0xFF, n >> 16 & 0xFF, n >> 8 & 0xFF, n & 0xFF, ...c]);
  }

  Future<Uint8List> decrypt(Uint8List data) async {
    if (data.length < 4 + 16) throw NoiseException('message trop court');
    final n = data[0] << 24 | data[1] << 16 | data[2] << 8 | data[3];
    if (n + 1024 <= _highest || _window.contains(n)) throw NoiseException('message rejoué');
    final plain = await _decrypt(_receive, n, const [], Uint8List.sublistView(data, 4));
    _window.add(n);
    if (n > _highest) _highest = n;
    _window.removeWhere((x) => x + 1024 <= _highest);
    return plain;
  }
}
