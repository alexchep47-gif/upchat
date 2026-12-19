import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// The browser recorder keeps the sound in memory: no path.
Future<String> recordingPath() async => '';

/// The recording's bytes, from the blob address the recorder gave.
Future<Uint8List?> takeRecording(String url) async {
  if (url.isEmpty) return null;
  try {
    final res = await web.window.fetch(url.toJS).toDart;
    final buf = await res.arrayBuffer().toDart;
    web.URL.revokeObjectURL(url);
    return buf.toDart.asUint8List();
  } catch (_) {
    return null;
  }
}
