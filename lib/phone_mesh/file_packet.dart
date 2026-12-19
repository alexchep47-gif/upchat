import 'dart:convert';
import 'dart:typed_data';

/// A file carried by the mesh (voice messages): TLV fields, each a type
/// byte, a big-endian length and the value.
///
///  - 0x01 name (UTF-8), 2-byte length
///  - 0x02 size (4 bytes), 2-byte length
///  - 0x03 MIME type (UTF-8), 2-byte length
///  - 0x04 content, 4-byte length
///  - 0x05 duration in milliseconds (4 bytes), 2-byte length
///  - 0x06 message id (UTF-8), 2-byte length: private messages, for the
///    delivery and read receipts
///  - 0x07 text (UTF-8), 2-byte length: a photo's caption
///
/// Unknown fields are skipped, so later versions can add some.
class FilePacket {
  FilePacket({required this.name, required this.mime, required this.content, this.durationMs = 0, this.id, this.text});

  final String name;
  final String mime;
  final Uint8List content;
  final int durationMs;
  final String? id;
  final String? text;

  static const _name = 0x01;
  static const _size = 0x02;
  static const _mime = 0x03;
  static const _content = 0x04;
  static const _duration = 0x05;
  static const _id = 0x06;
  static const _text = 0x07;

  /// Largest content sent: about 19 s of voice at 20 kbit/s.
  static const maxContent = 48000;

  Uint8List? encode() {
    if (content.length > maxContent) return null;
    final b = BytesBuilder();
    void short(int type, List<int> value) {
      b
        ..addByte(type)
        ..addByte(value.length >> 8 & 0xFF)
        ..addByte(value.length & 0xFF)
        ..add(value);
    }

    List<int> u32(int v) => [v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF];
    final nameBytes = utf8.encode(name);
    final mimeBytes = utf8.encode(mime);
    if (nameBytes.length > 255 || mimeBytes.length > 255) return null;
    short(_name, nameBytes);
    short(_size, u32(content.length));
    short(_mime, mimeBytes);
    if (durationMs > 0) short(_duration, u32(durationMs));
    if (id != null) short(_id, utf8.encode(id!));
    if (text != null && text!.isNotEmpty) {
      final t = utf8.encode(text!);
      if (t.length > 0xFFFF) return null;
      short(_text, t);
    }
    b
      ..addByte(_content)
      ..add(u32(content.length))
      ..add(content);
    return b.toBytes();
  }

  static FilePacket? decode(Uint8List data) {
    var o = 0;
    String? name;
    String? mime;
    Uint8List? content;
    int? size;
    var duration = 0;
    String? id;
    String? text;
    int u32(Uint8List v, int at) => v[at] << 24 | v[at + 1] << 16 | v[at + 2] << 8 | v[at + 3];
    while (o < data.length) {
      if (data.length - o < 3) return null;
      final type = data[o++];
      final int len;
      if (type == _content) {
        if (data.length - o < 4) return null;
        len = u32(data, o);
        o += 4;
      } else {
        len = data[o] << 8 | data[o + 1];
        o += 2;
      }
      if (len > data.length - o) return null;
      final value = Uint8List.sublistView(data, o, o + len);
      o += len;
      switch (type) {
        case _name:
          name = utf8.decode(value, allowMalformed: true);
        case _size:
          if (len == 4) size = u32(value, 0);
        case _mime:
          mime = utf8.decode(value, allowMalformed: true);
        case _content:
          content = Uint8List.fromList(value);
        case _duration:
          if (len == 4) duration = u32(value, 0);
        case _id:
          id = utf8.decode(value, allowMalformed: true);
        case _text:
          text = utf8.decode(value, allowMalformed: true);
        default:
          break; // A field from a later version.
      }
    }
    if (name == null || mime == null || content == null) return null;
    if (content.length > maxContent) return null;
    if (size != null && size != content.length) return null;
    return FilePacket(name: name, mime: mime, content: content, durationMs: duration, id: id, text: text);
  }
}
