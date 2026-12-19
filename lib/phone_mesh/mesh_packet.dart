import 'dart:typed_data';

/// A packet of UpChat's phone mesh (phone to phone over Bluetooth or Wi-Fi).
///
/// Header (14 bytes, big-endian): version, type, ttl, timestamp (u64 ms),
/// flags, payload length (u16); then sender id (8), recipient id (8, if
/// flagged), payload, signature (64, if flagged). Padded to 256/512/1024/2048
/// bytes so the length on the air says little about the content.
class PacketType {
  static const announce = 0x01;
  static const message = 0x02;
  static const leave = 0x03;
  static const noiseHandshake = 0x10;
  static const noiseEncrypted = 0x11;
  static const fragment = 0x20;

  /// A file for everyone (voice message), signed.
  static const fileTransfer = 0x22;

  /// A private payload sealed for a phone that may be out of reach (see
  /// Sealed): carried and handed over later by the phones in between.
  static const sealed = 0x40;

  /// Where a phone is, shared by choice with the phones around.
  static const location = 0x41;
}

class PacketFlags {
  static const hasRecipient = 0x01;
  static const hasSignature = 0x02;
}

/// Messages travel at most this many hops.
const maxTtl = 7;

/// Recipient id of a message for everyone.
final broadcastId = Uint8List.fromList(List.filled(8, 0xFF));

const _version = 1;
const _header = 14;

class MeshPacket {
  MeshPacket({
    required this.type,
    required this.ttl,
    required this.timestamp,
    required this.senderId,
    this.recipientId,
    required this.payload,
    this.signature,
  });

  final int type;
  int ttl;

  /// Milliseconds since 1970 (UTC).
  final int timestamp;
  final Uint8List senderId;
  final Uint8List? recipientId;
  final Uint8List payload;
  Uint8List? signature;

  String get senderHex => hex(senderId);
  bool get isBroadcast => recipientId == null || recipientId!.every((b) => b == 0xFF);

  MeshPacket copyWith({int? ttl, Uint8List? signature}) => MeshPacket(
        type: type,
        ttl: ttl ?? this.ttl,
        timestamp: timestamp,
        senderId: senderId,
        recipientId: recipientId,
        payload: payload,
        signature: signature ?? this.signature,
      );

  /// The bytes the author signs: the packet without its signature, with TTL
  /// 0 (relays lower the TTL), padded like any packet.
  Uint8List signingBytes() => MeshPacket(
        type: type,
        ttl: 0,
        timestamp: timestamp,
        senderId: senderId,
        recipientId: recipientId,
        payload: payload,
      ).encode()!;

  Uint8List? encode({bool padding = true}) {
    if (payload.length > 0xFFFF) return null;
    final sig = signature;
    final unpadded = _header + 8 + (recipientId != null ? 8 : 0) + payload.length + (sig != null ? 64 : 0);
    var size = unpadded;
    if (padding) {
      final block = optimalBlockSize(unpadded);
      final pad = block - unpadded;
      if (pad >= 1 && pad <= 255) size = block;
    }
    final out = Uint8List(size);
    final b = ByteData.sublistView(out);
    var p = 0;
    out[p++] = _version;
    out[p++] = type;
    out[p++] = ttl;
    _putU64(b, p, timestamp);
    p += 8;
    out[p++] = (recipientId != null ? PacketFlags.hasRecipient : 0) | (sig != null ? PacketFlags.hasSignature : 0);
    b.setUint16(p, payload.length);
    p += 2;
    out.setRange(p, p + 8, _id8(senderId));
    p += 8;
    if (recipientId != null) {
      out.setRange(p, p + 8, _id8(recipientId!));
      p += 8;
    }
    out.setRange(p, p + payload.length, payload);
    p += payload.length;
    if (sig != null) {
      out.setRange(p, p + 64, sig.length >= 64 ? sig.sublist(0, 64) : (Uint8List(64)..setRange(0, sig.length, sig)));
      p += 64;
    }
    if (size > p) out.fillRange(p, size, size - p);
    return out;
  }

  /// Decodes a packet, with or without its padding. Null if malformed.
  static MeshPacket? decode(Uint8List data) {
    final direct = _decodeCore(data);
    if (direct != null) return direct;
    final unpadded = unpad(data);
    if (identical(unpadded, data)) return null;
    return _decodeCore(unpadded);
  }

  static MeshPacket? _decodeCore(Uint8List raw) {
    if (raw.length < _header + 8 || raw[0] != _version) return null;
    final b = ByteData.sublistView(raw);
    final type = raw[1];
    final ttl = raw[2];
    final timestamp = _getU64(b, 3);
    final flags = raw[11];
    final hasRecipient = flags & PacketFlags.hasRecipient != 0;
    final hasSignature = flags & PacketFlags.hasSignature != 0;
    final length = b.getUint16(12);
    final expected = _header + 8 + (hasRecipient ? 8 : 0) + length + (hasSignature ? 64 : 0);
    // Exactly the size announced (padding is removed by [decode]).
    if (raw.length != expected) return null;
    var p = _header;
    final sender = Uint8List.fromList(raw.sublist(p, p + 8));
    p += 8;
    Uint8List? recipient;
    if (hasRecipient) {
      recipient = Uint8List.fromList(raw.sublist(p, p + 8));
      p += 8;
    }
    final payload = Uint8List.fromList(raw.sublist(p, p + length));
    p += length;
    final signature = hasSignature ? Uint8List.fromList(raw.sublist(p, p + 64)) : null;
    return MeshPacket(
      type: type,
      ttl: ttl,
      timestamp: timestamp,
      senderId: sender,
      recipientId: recipient,
      payload: payload,
      signature: signature,
    );
  }

  /// What identifies a packet for duplicate detection (type, sender,
  /// timestamp, payload; hashed by the mesh).
  List<int> idPreimage() {
    final ts = Uint8List(8);
    _putU64(ByteData.sublistView(ts), 0, timestamp);
    return [type, ...senderId, ...ts, ...payload];
  }
}

int optimalBlockSize(int dataSize) {
  final total = dataSize + 16;
  for (final block in const [256, 512, 1024, 2048]) {
    if (total <= block) return block;
  }
  return dataSize;
}

Uint8List unpad(Uint8List data) {
  if (data.isEmpty) return data;
  final last = data.last;
  if (last <= 0 || last > data.length) return data;
  for (var i = data.length - last; i < data.length; i++) {
    if (data[i] != last) return data;
  }
  return Uint8List.sublistView(data, 0, data.length - last);
}

String hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List unhex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Uint8List _id8(Uint8List id) {
  if (id.length == 8) return id;
  final out = Uint8List(8);
  out.setRange(0, id.length < 8 ? id.length : 8, id);
  return out;
}

// 64-bit values as two 32-bit halves: also correct on the web, where ints
// are doubles (timestamps in ms stay below 2^53).
void _putU64(ByteData b, int at, int v) {
  b.setUint32(at, (v / 4294967296).floor() & 0xFFFFFFFF);
  b.setUint32(at + 4, v % 4294967296);
}

int _getU64(ByteData b, int at) => b.getUint32(at) * 4294967296 + b.getUint32(at + 4);
