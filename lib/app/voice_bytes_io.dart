import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Where the recorder writes (deleted once read).
Future<String> recordingPath() async => '${(await getTemporaryDirectory()).path}/upchat_voice.m4a';

/// The recording's bytes, and the file removed.
Future<Uint8List?> takeRecording(String path) async {
  final f = File(path);
  if (!await f.exists()) return null;
  final bytes = await f.readAsBytes();
  await f.delete();
  return bytes;
}
