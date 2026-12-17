import 'dart:convert';
import 'dart:typed_data';

/// Minimal Protocol Buffers wire-format codec (proto3).
///
/// Only the primitives used by the mesh radio API are implemented:
/// varint, zigzag, fixed32, float, length-delimited. Unknown fields are
/// skipped when decoding so newer firmware never breaks the app.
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
    // Dart ints are 64-bit; treat as unsigned 64-bit for encoding.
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
    _rawVarint(value < 0 ? value.toUnsigned(64) : value);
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
      if (shift < 64) {
        result |= (byte & 0x7f) << shift;
      }
      if (byte & 0x80 == 0) return result;
      shift += 7;
      if (shift > 70) throw ProtoFormatException('varint too long');
    }
  }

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
          final v = ByteData.sublistView(_data, _pos, _pos + 8).getUint64(0, Endian.little);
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
