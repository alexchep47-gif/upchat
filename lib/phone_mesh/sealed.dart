import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// A message sealed for one phone that may be out of reach: any phone can
/// carry it and hand it over later, only the recipient can open it, and
/// only the sender could have written it.
///
/// Both static-key and ephemeral-key Diffie-Hellman go into the key (as in
/// the one-way Noise pattern X): a fresh ephemeral key per message, and the
/// sender's static key proves who wrote it.
///
/// Bytes: version (1), ephemeral key (32), sender's static key (32), then
/// ChaCha20-Poly1305 ciphertext and its 16-byte tag.
class Sealed {
  static const version = 1;
  static const overhead = 1 + 32 + 32 + 16;

  static final _x25519 = X25519();
  static final _aead = Chacha20.poly1305Aead();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _salt = utf8.encode('upchat-sealed-v1');

  static Future<SecretKey> _key(List<int> dh1, List<int> dh2, List<int> eph, List<int> sender, List<int> recipient) =>
      _hkdf.deriveKey(secretKey: SecretKey([...dh1, ...dh2]), nonce: _salt, info: [...eph, ...sender, ...recipient]);

  static Future<List<int>> _dh(SimpleKeyPair mine, List<int> theirs) async =>
      (await _x25519.sharedSecretKey(keyPair: mine, remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519)))
          .extractBytes();

  /// Seals [plain] for the phone whose static key is [recipient]. [ad] is
  /// bound to the message (the packet's header) but not hidden.
  static Future<Uint8List> seal({
    required SimpleKeyPair sender,
    required Uint8List recipient,
    required List<int> plain,
    List<int> ad = const [],
  }) async {
    final eph = await _x25519.newKeyPair();
    final ephPub = (await eph.extractPublicKey()).bytes;
    final senderPub = (await sender.extractPublicKey()).bytes;
    final key = await _key(await _dh(eph, recipient), await _dh(sender, recipient), ephPub, senderPub, recipient);
    final box = await _aead.encrypt(plain, secretKey: key, nonce: List.filled(12, 0), aad: ad);
    return Uint8List.fromList([version, ...ephPub, ...senderPub, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Opens a message sealed for [me]: the sender's static key and the
  /// content, or null if it is not for this phone or was altered.
  static Future<(Uint8List, Uint8List)?> open({
    required SimpleKeyPair me,
    required Uint8List data,
    List<int> ad = const [],
  }) async {
    if (data.length < overhead || data[0] != version) return null;
    final ephPub = Uint8List.sublistView(data, 1, 33);
    final senderPub = Uint8List.fromList(data.sublist(33, 65));
    final myPub = (await me.extractPublicKey()).bytes;
    try {
      final key = await _key(await _dh(me, ephPub), await _dh(me, senderPub), ephPub, senderPub, myPub);
      final plain = await _aead.decrypt(
        SecretBox(data.sublist(65, data.length - 16), nonce: List.filled(12, 0), mac: Mac(data.sublist(data.length - 16))),
        secretKey: key,
        aad: ad,
      );
      return (senderPub, Uint8List.fromList(plain));
    } on SecretBoxAuthenticationError {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}
