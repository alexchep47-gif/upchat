import 'dart:typed_data';

/// Framing used by the radio API over byte streams (TCP, USB serial):
/// `0x94 0xC3 <len MSB> <len LSB> <protobuf>`. Bytes outside frames are
/// debug console output and are ignored.
class StreamFraming {
  static const int start1 = 0x94;
  static const int start2 = 0xC3;
  static const int maxPayload = 512;

  static Uint8List wrap(Uint8List payload) {
    if (payload.length > maxPayload) {
      throw ArgumentError('Trame trop grande (${payload.length} octets)');
    }
    final out = Uint8List(payload.length + 4);
    out[0] = start1;
    out[1] = start2;
    out[2] = (payload.length >> 8) & 0xff;
    out[3] = payload.length & 0xff;
    out.setRange(4, out.length, payload);
    return out;
  }
}

/// Incremental decoder: feed raw bytes, get complete payloads back.
class StreamDeframer {
  final List<int> _buf = <int>[];

  List<Uint8List> add(List<int> chunk) {
    _buf.addAll(chunk);
    final frames = <Uint8List>[];
    while (true) {
      // Resynchronise on the start marker.
      var start = -1;
      for (var i = 0; i + 1 < _buf.length; i++) {
        if (_buf[i] == StreamFraming.start1 && _buf[i + 1] == StreamFraming.start2) {
          start = i;
          break;
        }
      }
      if (start < 0) {
        // Keep a trailing 0x94 that may be the first half of a marker.
        if (_buf.isNotEmpty && _buf.last == StreamFraming.start1) {
          _buf.removeRange(0, _buf.length - 1);
        } else {
          _buf.clear();
        }
        return frames;
      }
      if (start > 0) _buf.removeRange(0, start);
      if (_buf.length < 4) return frames;
      final len = (_buf[2] << 8) | _buf[3];
      if (len > StreamFraming.maxPayload) {
        // Corrupt header: skip this marker and look for the next one.
        _buf.removeRange(0, 2);
        continue;
      }
      if (_buf.length < 4 + len) return frames;
      frames.add(Uint8List.fromList(_buf.sublist(4, 4 + len)));
      _buf.removeRange(0, 4 + len);
    }
  }
}
