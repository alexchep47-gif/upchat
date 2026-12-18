import 'dart:convert';
import 'dart:typed_data';

/// Minimal Protocol Buffers wire-format codec (proto3).
///
/// Only the primitives used by the mesh radio API are implemented:
/// varint, zigzag, fixed32, float, length-delimited. Unknown fields are
/// skipped when decoding so newer firmware never breaks the app.
/// On the web Dart ints are JavaScript numbers: bit operations work on 32 bits
/// only. Varints are then read to their low 32 bits, which is all this app
/// needs (node numbers, ids, enums, int32 and uint32 settings).
const bool _onWeb = identical(0, 0.0);

/// Appends [value] (non-negative) as a varint.
void writeVarint(BytesBuilder out, int value) {
  var v = value;
  while (v >= 0x80) {
    out.addByte((v & 0x7f) | 0x80);
    v = _onWeb ? v ~/ 128 : v >>> 7;
  }
  out.addByte(v);
}

/// Appends a negative int32 the way protobuf does: sign-extended to 64 bits,
/// so always 10 bytes. Written byte by byte so it is exact on the web too.
void writeNegativeInt32(BytesBuilder out, int value) {
  assert(value < 0 && value >= -0x80000000);
  final low = value & 0xFFFFFFFF; // the two's complement low 32 bits
  out
    ..addByte((low & 0x7f) | 0x80)
    ..addByte(((low >> 7) & 0x7f) | 0x80)
    ..addByte(((low >> 14) & 0x7f) | 0x80)
    ..addByte(((low >> 21) & 0x7f) | 0x80)
    // bits 28-31 of the low half, then three 1 bits of the high half
    ..addByte(((low >> 28) & 0x0f) | 0x70 | 0x80)
    ..add(const [0xff, 0xff, 0xff, 0xff, 0x01]);
}

class WireType {
  static const int varint = 0;
  static const int fixed64 = 1;
  static const int lengthDelimited = 2;
  static const int fixed32 = 5;
}

class ProtoWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);

  Uint8List toBytes() => _out.toBytes();

  void _rawVarint(int value) {
    if (value < 0 && value >= -0x80000000) {
      writeNegativeInt32(_out, value);
      return;
    }
    if (value < 0) {
      // A 64-bit value with the top bit set (native platforms only).
      var v = value;
      while (true) {
        final byte = v & 0x7f;
        v = v >>> 7;
        if (v == 0) {
          _out.addByte(byte);
          return;
        }
        _out.addByte(byte | 0x80);
      }
    }
    writeVarint(_out, value);
  }

  void _tag(int field, int wireType) => _rawVarint((field << 3) | wireType);

  /// uint32 / uint64 / enum / bool. Skips default values (proto3 semantics).
  void uint(int field, int? value) {
    if (value == null || value == 0) return;
    _tag(field, WireType.varint);
    _rawVarint(value);
  }

  /// int32: negative values are sign-extended to 10 bytes.
  void int32(int field, int? value) {
    if (value == null || value == 0) return;
    _tag(field, WireType.varint);
    _rawVarint(value);
  }

  void sint32(int field, int? value) {
    if (value == null || value == 0) return;
    _tag(field, WireType.varint);
    _rawVarint((value << 1) ^ (value >> 31));
  }

  void boolean(int field, bool? value) {
    if (value != true) return;
    _tag(field, WireType.varint);
    _rawVarint(1);
  }

  void fixed32(int field, int? value, {bool always = false}) {
    if (value == null || (value == 0 && !always)) return;
    _tag(field, WireType.fixed32);
    final b = ByteData(4)..setUint32(0, value.toUnsigned(32), Endian.little);
    _out.add(b.buffer.asUint8List());
  }

  void sfixed32(int field, int? value, {bool always = false}) {
    if (value == null || (value == 0 && !always)) return;
    _tag(field, WireType.fixed32);
    final b = ByteData(4)..setInt32(0, value, Endian.little);
    _out.add(b.buffer.asUint8List());
  }

  void float32(int field, double? value) {
    if (value == null || value == 0) return;
    _tag(field, WireType.fixed32);
    final b = ByteData(4)..setFloat32(0, value, Endian.little);
    _out.add(b.buffer.asUint8List());
  }

  void bytes(int field, List<int>? value, {bool always = false}) {
    if (value == null || (value.isEmpty && !always)) return;
    _tag(field, WireType.lengthDelimited);
    _rawVarint(value.length);
    _out.add(value);
  }

  void string(int field, String? value) {
    if (value == null || value.isEmpty) return;
    bytes(field, utf8.encode(value));
  }

  /// Embedded message. Written even when empty if [always] is set, which is
  /// required for oneof members whose presence carries meaning.
  void message(int field, Uint8List? encoded, {bool always = true}) {
    if (encoded == null) return;
    bytes(field, encoded, always: always);
  }

  /// Field with explicit presence (proto3 `optional`), written even if 0.
  void optionalUint(int field, int? value) {
    if (value == null) return;
    _tag(field, WireType.varint);
    _rawVarint(value);
  }

  void optionalFloat(int field, double? value) {
    if (value == null) return;
    _tag(field, WireType.fixed32);
    final b = ByteData(4)..setFloat32(0, value, Endian.little);
    _out.add(b.buffer.asUint8List());
  }
}

class ProtoFormatException implements Exception {
  ProtoFormatException(this.message);
  final String message;
  @override
  String toString() => 'ProtoFormatException: $message';
}

/// One decoded field. [value] is an int for varint/fixed, Uint8List for
/// length-delimited.
class ProtoField {
  ProtoField(this.number, this.wireType, this.value);
  final int number;
  final int wireType;
  final Object value;

  int get asInt => value as int;
  bool get asBool => (value as int) != 0;
  Uint8List get asBytes => value as Uint8List;
  String get asString => utf8.decode(asBytes, allowMalformed: true);

  int get asInt32 => (value as int).toSigned(32);
  int get asSint32 {
    final v = (value as int).toUnsigned(32);
    return (v >>> 1) ^ -(v & 1);
  }

  int get asSfixed32 => (value as int).toSigned(32);
  int get asUint32 => (value as int).toUnsigned(32);

  double get asFloat {
    final b = ByteData(4)..setUint32(0, (value as int).toUnsigned(32), Endian.little);
    return b.getFloat32(0, Endian.little);
  }
}

class ProtoReader {
  ProtoReader(List<int> data)
      : _data = data is Uint8List ? data : Uint8List.fromList(data);

  final Uint8List _data;
  int _pos = 0;

  int _readVarint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_pos >= _data.length) {
        throw ProtoFormatException('truncated varint');
      }
      final byte = _data[_pos++];
      if (_onWeb) {
        if (shift < 28) {
          result |= (byte & 0x7f) << shift;
        } else if (shift == 28) {
          result = (result | ((byte & 0x0f) << 28)).toUnsigned(32);
        }
      } else if (shift < 64) {
        result |= (byte & 0x7f) << shift;
      }
      if (byte & 0x80 == 0) return result;
      shift += 7;
      if (shift > 70) throw ProtoFormatException('varint too long');
    }
  }

  /// Offset of the next field: right after the field last yielded by [fields].
  int get position => _pos;

  /// Iterates every field in the buffer.
  Iterable<ProtoField> fields() sync* {
    while (_pos < _data.length) {
      final key = _readVarint();
      final number = key >>> 3;
      final wire = key & 7;
      if (number == 0) throw ProtoFormatException('field number 0');
      switch (wire) {
        case WireType.varint:
          yield ProtoField(number, wire, _readVarint());
        case WireType.fixed64:
          if (_pos + 8 > _data.length) throw ProtoFormatException('truncated fixed64');
          final bd = ByteData.sublistView(_data, _pos, _pos + 8);
          final low = bd.getUint32(0, Endian.little);
          // getUint64 does not exist on the web: keep the low half there.
          final v = _onWeb ? low : (bd.getUint32(4, Endian.little) << 32) | low;
          _pos += 8;
          yield ProtoField(number, wire, v);
        case WireType.lengthDelimited:
          final len = _readVarint();
          if (len < 0 || _pos + len > _data.length) {
            throw ProtoFormatException('truncated length-delimited field');
          }
          final v = Uint8List.sublistView(_data, _pos, _pos + len);
          _pos += len;
          yield ProtoField(number, wire, Uint8List.fromList(v));
        case WireType.fixed32:
          if (_pos + 4 > _data.length) throw ProtoFormatException('truncated fixed32');
          final v = ByteData.sublistView(_data, _pos, _pos + 4).getUint32(0, Endian.little);
          _pos += 4;
          yield ProtoField(number, wire, v);
        default:
          throw ProtoFormatException('unsupported wire type $wire');
      }
    }
  }
}

/// Reads packed or unpacked repeated scalar fields.
List<int> readRepeatedFixed32(ProtoField f) {
  if (f.wireType == WireType.fixed32) return [f.asUint32];
  final bytes = f.asBytes;
  final bd = ByteData.sublistView(bytes);
  return [for (var i = 0; i + 4 <= bytes.length; i += 4) bd.getUint32(i, Endian.little)];
}

List<int> readRepeatedInt32(ProtoField f) {
  if (f.wireType == WireType.varint) return [f.asInt32];
  final out = <int>[];
  for (final inner in _PackedVarints(f.asBytes).values()) {
    out.add(inner.toSigned(32));
  }
  return out;
}

class _PackedVarints {
  _PackedVarints(this.data);
  final Uint8List data;
  Iterable<int> values() sync* {
    var pos = 0;
    while (pos < data.length) {
      var result = 0;
      var shift = 0;
      while (true) {
        final b = data[pos++];
        if (shift < 64) result |= (b & 0x7f) << shift;
        if (b & 0x80 == 0) break;
        shift += 7;
        if (pos >= data.length) break;
      }
      yield result;
    }
  }
}
