import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// What is inside an encrypted packet: one type byte, then the data
/// (type byte + data).
class NoisePayloadType {
  static const privateMessage = 0x01;
  static const readReceipt = 0x02;
  static const delivered = 0x03;

  /// A voice message (FilePacket with its message id).
  static const fileTransfer = 0x20;

  /// A call's signalling (JSON: offer, answer, network candidates, end).
  static const callSignal = 0x30;
}

/// A private message: TLV fields, id then text. Texts up to 255 bytes use a 1-byte length,
/// longer ones the 2-byte "extended" field.
class PrivateMessageTlv {
  PrivateMessageTlv(this.id, this.text);
  final String id;
  final String text;

  static const _id = 0x00;
  static const _content = 0x01;
  static const _extended = 0x02;
  static const maxTextBytes = 16000;

  Uint8List? encode() {
    final idBytes = utf8.encode(id);
    final textBytes = utf8.encode(text);
    if (idBytes.length > 255 || textBytes.length > maxTextBytes) return null;
    final b = BytesBuilder()
      ..addByte(_id)
      ..addByte(idBytes.length)
      ..add(idBytes);
    if (textBytes.length <= 255) {
      b
        ..addByte(_content)
        ..addByte(textBytes.length);
    } else {
      b
        ..addByte(_extended)
        ..addByte(textBytes.length >> 8)
        ..addByte(textBytes.length & 0xFF);
    }
    b.add(textBytes);
    return b.toBytes();
  }

  static PrivateMessageTlv? decode(Uint8List data) {
    var o = 0;
    String? id;
    String? text;
    while (o + 2 <= data.length) {
      final type = data[o++];
      final lengthBytes = switch (type) { _id || _content => 1, _extended => 2, _ => 0 };
      if (lengthBytes == 0 || o + lengthBytes > data.length) return null;
      var length = 0;
      for (var i = 0; i < lengthBytes; i++) {
        length = length << 8 | data[o++];
      }
      if (o + length > data.length) return null;
      final String value;
      try {
        value = utf8.decode(Uint8List.sublistView(data, o, o + length));
      } on FormatException {
        return null;
      }
      o += length;
      if (type == _id) {
        if (id != null) return null;
        id = value;
      } else {
        if (text != null) return null;
        text = value;
      }
    }
    if (id == null || text == null) return null;
    return PrivateMessageTlv(id, text);
  }
}

/// A random message id in UUID form.
String newMessageId([Random? random]) {
  final r = random ?? Random.secure();
  final b = List.generate(16, (_) => r.nextInt(256));
  b[6] = b[6] & 0x0F | 0x40;
  b[8] = b[8] & 0x3F | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}
