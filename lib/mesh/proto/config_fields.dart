import 'dart:convert';
import 'dart:typed_data';

import 'wire.dart';

/// One settings section (a `Config` or `ModuleConfig` member) seen as its raw
/// fields, so that any field can be read or changed without a hand-written
/// codec, and every field this app does not know comes back untouched.
///
/// Values follow proto3: an absent field reads as 0, false or "".
class ConfigFields {
  ConfigFields(Uint8List raw) {
    final reader = ProtoReader(raw);
    var start = 0;
    for (final f in reader.fields()) {
      final end = reader.position;
      _fields.add(_Field(f, Uint8List.fromList(Uint8List.sublistView(raw, start, end))));
      start = end;
    }
  }

  /// Every field in order, each with the exact bytes it arrived as.
  final List<_Field> _fields = [];

  ProtoField? _last(int number) {
    for (var i = _fields.length - 1; i >= 0; i--) {
      if (_fields[i].field.number == number) return _fields[i].field;
    }
    return null;
  }

  bool has(int number) => _last(number) != null;

  bool boolean(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.varint && f.asInt != 0;
  }

  /// uint32 and enum values.
  int uint(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.varint ? f.asUint32 : 0;
  }

  int int32(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.varint ? f.asInt32 : 0;
  }

  double float(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.fixed32 ? f.asFloat : 0;
  }

  String string(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.lengthDelimited ? f.asString : '';
  }

  Uint8List bytes(int number) {
    final f = _last(number);
    return f != null && f.wireType == WireType.lengthDelimited ? f.asBytes : Uint8List(0);
  }

  /// Replaces field [number] (all its occurrences) by [encoded], or removes it
  /// when [encoded] is null (proto3 leaves default values out). A field that
  /// was there keeps its place; a new one goes in field-number order, as the
  /// official encoders write it.
  void _put(int number, ProtoField? field, void Function(BytesBuilder out)? write) {
    var at = _fields.indexWhere((f) => f.field.number == number);
    _fields.removeWhere((f) => f.field.number == number);
    if (field == null || write == null) return;
    final out = BytesBuilder(copy: false);
    writeVarint(out, (number << 3) | field.wireType);
    write(out);
    if (at < 0) {
      at = _fields.indexWhere((f) => f.field.number > number);
      if (at < 0) at = _fields.length;
    }
    _fields.insert(at, _Field(field, out.toBytes()));
  }

  void setBool(int number, bool value) => _put(
        number,
        value ? ProtoField(number, WireType.varint, 1) : null,
        (out) => out.addByte(1),
      );

  void setUint(int number, int value) {
    if (value < 0 || value > 0xFFFFFFFF) throw RangeError.range(value, 0, 0xFFFFFFFF, 'value');
    _put(number, value == 0 ? null : ProtoField(number, WireType.varint, value), (out) => writeVarint(out, value));
  }

  void setInt32(int number, int value) {
    if (value < -0x80000000 || value > 0x7FFFFFFF) {
      throw RangeError.range(value, -0x80000000, 0x7FFFFFFF, 'value');
    }
    _put(
      number,
      // Stored as its low 32 bits: asInt32 turns it back into [value].
      value == 0 ? null : ProtoField(number, WireType.varint, value & 0xFFFFFFFF),
      (out) => value < 0 ? writeNegativeInt32(out, value) : writeVarint(out, value),
    );
  }

  void setFloat(int number, double value) {
    final b = (ByteData(4)..setFloat32(0, value, Endian.little)).buffer.asUint8List();
    _put(
      number,
      value == 0 ? null : ProtoField(number, WireType.fixed32, ByteData.sublistView(b).getUint32(0, Endian.little)),
      (out) => out.add(b),
    );
  }

  void setString(int number, String value) {
    final bytes = Uint8List.fromList(utf8.encode(value));
    _put(
      number,
      value.isEmpty ? null : ProtoField(number, WireType.lengthDelimited, bytes),
      (out) => out
        ..add(_varintBytes(bytes.length))
        ..add(bytes),
    );
  }

  static Uint8List _varintBytes(int v) {
    final out = BytesBuilder(copy: false);
    writeVarint(out, v);
    return out.toBytes();
  }

  Uint8List encode() {
    final out = BytesBuilder(copy: false);
    for (final f in _fields) {
      out.add(f.bytes);
    }
    return out.toBytes();
  }
}

class _Field {
  _Field(this.field, this.bytes);
  final ProtoField field;
  final Uint8List bytes;
}
