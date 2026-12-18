import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;

/// The bitchat mesh packet, byte for byte as the bitchat apps send it over
/// Bluetooth (phone to phone, no radio).
///
/// Header (v1: 14 bytes, v2: 16 bytes), all big-endian:
/// version, type, ttl, timestamp (u64 ms), flags, payload length (u16 / u32),
/// then sender id (8), recipient id (8, if flagged), route (v2, if flagged),
/// payload (prefixed by its original size when compressed), signature (64,
/// if flagged), and PKCS-style padding to 256/512/1024/2048 bytes.
class BitchatType {
  static const announce = 0x01;
  static const message = 0x02;
  static const leave = 0x03;
  static const noiseHandshake = 0x10;
  static const noiseEncrypted = 0x11;
  static const fragment = 0x20;
  static const requestSync = 0x21;
  static const fileTransfer = 0x22;
}

class BitchatFlags {
  static const hasRecipient = 0x01;
  static const hasSignature = 0x02;
  static const isCompressed = 0x04;
  static const hasRoute = 0x08;
}

/// Messages travel at most this many hops (bitchat's default).
const bitchatMaxTtl = 7;

/// Recipient id of a message for everyone.
final bitchatBroadcast = Uint8List.fromList(List.filled(8, 0xFF));

const _maxPayload = 10485760;

class BitchatPacket {
  BitchatPacket({
    this.version = 1,
    required this.type,
    required this.ttl,
    required this.timestamp,
    required this.senderId,
    this.recipientId,
    this.route,
    required this.payload,
    this.signature,
    Uint8List? wireCompressed,
  }) : _wireCompressed = wireCompressed;

  final int version;
  final int type;
  int ttl;

  /// Milliseconds since 1970 (UTC).
  final int timestamp;
  final Uint8List senderId;
  final Uint8List? recipientId;
  final List<Uint8List>? route;

  /// The payload, decompressed.
  final Uint8List payload;
  Uint8List? signature;

  /// The compressed bytes as received. Signatures cover the packet as its
  /// author encoded it, so relaying and verifying reuse these bytes.
  final Uint8List? _wireCompressed;

  String get senderHex => hex(senderId);
  bool get isBroadcast => recipientId == null || _allFF(recipientId!);

  BitchatPacket copyWith({int? ttl, Uint8List? signature}) => BitchatPacket(
        version: version,
        type: type,
        ttl: ttl ?? this.ttl,
        timestamp: timestamp,
        senderId: senderId,
        recipientId: recipientId,
        route: route,
        payload: payload,
        signature: signature ?? this.signature,
        wireCompressed: _wireCompressed,
      );

  /// The bytes the author signs: the packet without its signature, with TTL
  /// 0 (relays lower the TTL), padded like any packet.
  Uint8List signingBytes() => BitchatPacket(
        version: version,
        type: type,
        ttl: 0,
        timestamp: timestamp,
        senderId: senderId,
        recipientId: recipientId,
        route: route,
        payload: payload,
        wireCompressed: _wireCompressed,
      ).encode()!;

  /// Encodes the packet. Our own payloads are sent uncompressed (allowed by
  /// every bitchat client); a received compressed payload keeps its bytes.
  Uint8List? encode({bool padding = true}) {
    if (payload.length > _maxPayload) return null;
    final v2 = version >= 2;
    final compressed = _wireCompressed;
    final body = compressed ?? payload;
    final sizeField = compressed == null ? 0 : (v2 ? 4 : 2);
    final dataSize = body.length + sizeField;
    if (!v2 && (dataSize > 0xFFFF || (compressed != null && payload.length > 0xFFFF))) return null;
    final hops = v2 ? (route ?? const <Uint8List>[]) : const <Uint8List>[];
    final routeCount = hops.length > 255 ? 255 : hops.length;
    final routeBytes = routeCount > 0 ? 1 + routeCount * 8 : 0;
    final sig = signature;
    final unpadded = (v2 ? 16 : 14) + 8 + (recipientId != null ? 8 : 0) + routeBytes + dataSize + (sig != null ? 64 : 0);
    var size = unpadded;
    if (padding) {
      final block = optimalBlockSize(unpadded);
      final pad = block - unpadded;
      if (pad >= 1 && pad <= 255) size = block;
    }
    final out = Uint8List(size);
    final b = ByteData.sublistView(out);
    var p = 0;
    out[p++] = version;
    out[p++] = type;
    out[p++] = ttl;
    _putU64(b, p, timestamp);
    p += 8;
    var flags = 0;
    if (recipientId != null) flags |= BitchatFlags.hasRecipient;
    if (sig != null) flags |= BitchatFlags.hasSignature;
    if (compressed != null) flags |= BitchatFlags.isCompressed;
    if (routeCount > 0) flags |= BitchatFlags.hasRoute;
    out[p++] = flags;
    if (v2) {
      b.setUint32(p, dataSize);
      p += 4;
    } else {
      b.setUint16(p, dataSize);
      p += 2;
    }
    out.setRange(p, p + 8, _id8(senderId));
    p += 8;
    if (recipientId != null) {
      out.setRange(p, p + 8, _id8(recipientId!));
      p += 8;
    }
    if (routeCount > 0) {
      out[p++] = routeCount;
      for (var i = 0; i < routeCount; i++) {
        out.setRange(p, p + 8, _id8(hops[i]));
        p += 8;
      }
    }
    if (compressed != null) {
      if (v2) {
        b.setUint32(p, payload.length);
        p += 4;
      } else {
        b.setUint16(p, payload.length);
        p += 2;
      }
    }
    out.setRange(p, p + body.length, body);
    p += body.length;
    if (sig != null) {
      out.setRange(p, p + 64, sig.length >= 64 ? sig.sublist(0, 64) : (Uint8List(64)..setRange(0, sig.length, sig)));
      p += 64;
    }
    if (size > p) out.fillRange(p, size, size - p);
    return out;
  }

  /// Decodes a packet, with or without its padding. Null if malformed.
  static BitchatPacket? decode(Uint8List data) {
    final direct = _decodeCore(data);
    if (direct != null) return direct;
    final unpadded = unpad(data);
    if (identical(unpadded, data)) return null;
    return _decodeCore(unpadded);
  }

  static BitchatPacket? _decodeCore(Uint8List raw) {
    try {
      if (raw.length < 14 + 8) return null;
      final b = ByteData.sublistView(raw);
      var p = 0;
      final version = raw[p++];
      if (version != 1 && version != 2) return null;
      final v2 = version == 2;
      final type = raw[p++];
      final ttl = raw[p++];
      final timestamp = _getU64(b, p);
      p += 8;
      final flags = raw[p++];
      final hasRecipient = flags & BitchatFlags.hasRecipient != 0;
      final hasSignature = flags & BitchatFlags.hasSignature != 0;
      final isCompressed = flags & BitchatFlags.isCompressed != 0;
      final hasRoute = v2 && flags & BitchatFlags.hasRoute != 0;
      final int length;
      if (v2) {
        length = b.getUint32(p);
        p += 4;
      } else {
        length = b.getUint16(p);
        p += 2;
      }
      if (length > _maxPayload) return null;
      var expected = (v2 ? 16 : 14) + 8 + length;
      if (hasRecipient) expected += 8;
      var routeCount = 0;
      if (hasRoute) {
        final at = p + 8 + (hasRecipient ? 8 : 0);
        if (raw.length >= at + 1) routeCount = raw[at];
        expected += 1 + routeCount * 8;
      }
      if (hasSignature) expected += 64;
      if (raw.length < expected) return null;
      final sender = Uint8List.fromList(raw.sublist(p, p + 8));
      p += 8;
      Uint8List? recipient;
      if (hasRecipient) {
        recipient = Uint8List.fromList(raw.sublist(p, p + 8));
        p += 8;
      }
      List<Uint8List>? route;
      if (hasRoute) {
        final n = raw[p++];
        if (n > 0) {
          route = [for (var i = 0; i < n; i++) Uint8List.fromList(raw.sublist(p + i * 8, p + i * 8 + 8))];
        }
        p += n * 8;
      }
      Uint8List payload;
      Uint8List? wire;
      if (isCompressed) {
        final field = v2 ? 4 : 2;
        if (length < field) return null;
        final original = v2 ? b.getUint32(p) : b.getUint16(p);
        p += field;
        final size = length - field;
        if (size == 0 || original <= 0 || original > _maxPayload) return null;
        wire = Uint8List.fromList(raw.sublist(p, p + size));
        p += size;
        final out = _inflate(wire, original);
        if (out == null || out.length != original) return null;
        payload = out;
      } else {
        payload = Uint8List.fromList(raw.sublist(p, p + length));
        p += length;
      }
      Uint8List? signature;
      if (hasSignature) {
        signature = Uint8List.fromList(raw.sublist(p, p + 64));
        p += 64;
      }
      return BitchatPacket(
        version: version,
        type: type,
        ttl: ttl,
        timestamp: timestamp,
        senderId: sender,
        recipientId: recipient,
        route: route,
        payload: payload,
        signature: signature,
        wireCompressed: wire,
      );
    } catch (_) {
      return null;
    }
  }

  /// bitchat tries zlib first, then raw deflate.
  static Uint8List? _inflate(Uint8List data, int size) {
    for (final raw in const [false, true]) {
      try {
        final out = const ZLibDecoder().decodeBytes(data, raw: raw, throwOnError: true, maxOutputSize: size);
        if (out.length == size) return out;
      } catch (_) {}
    }
    return null;
  }

  /// Short id of a packet for duplicate detection (first 16 bytes of
  /// SHA-256 over type, sender, timestamp and payload, as bitchat does).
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

bool _allFF(Uint8List id) => id.every((b) => b == 0xFF);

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
