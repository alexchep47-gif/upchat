import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../phone_mesh/file_packet.dart';
import 'voice_bytes_io.dart' if (dart.library.js_interop) 'voice_bytes_web.dart';

/// A finished recording.
class Recording {
  const Recording(this.bytes, this.mime, this.durationMs);
  final Uint8List bytes;
  final String mime;
  final int durationMs;
}

/// Records voice messages small enough for the phones around: AAC, mono,
/// 16 kHz, 20 kbit/s (about 2.5 KB a second), at most [maxDuration]. In a
/// browser without AAC, Opus at the same rate.
class VoiceRecorder extends ChangeNotifier {
  VoiceRecorder();

  static const maxDuration = Duration(seconds: 15);

  final _rec = AudioRecorder();
  bool recording = false;
  DateTime? _started;
  String _path = '';
  String _mime = 'audio/mp4';
  Timer? _limit;
  Timer? _tick;
  StreamSubscription<Amplitude>? _amp;

  /// Loudness now, 0 to 1 (for the level shown while recording).
  double level = 0;

  /// Time recorded so far.
  Duration get elapsed => _started == null ? Duration.zero : DateTime.now().difference(_started!);

  /// Called when the limit stops the recording by itself.
  void Function(Recording?)? onLimit;

  Future<bool> hasPermission() => _rec.hasPermission();

  Future<void> start() async {
    if (recording) return;
    var encoder = AudioEncoder.aacLc;
    _mime = 'audio/mp4';
    if (kIsWeb && !await _rec.isEncoderSupported(AudioEncoder.aacLc)) {
      encoder = AudioEncoder.opus;
      _mime = 'audio/webm';
    }
    _path = await recordingPath();
    await _rec.start(
      RecordConfig(encoder: encoder, sampleRate: 16000, bitRate: 20000, numChannels: 1, autoGain: true, noiseSuppress: true),
      path: _path,
    );
    recording = true;
    _started = DateTime.now();
    _amp = _rec.onAmplitudeChanged(const Duration(milliseconds: 120)).listen((a) {
      // dBFS: -45 is quiet, 0 is loudest.
      level = ((a.current + 45) / 45).clamp(0.0, 1.0);
      notifyListeners();
    });
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => notifyListeners());
    _limit = Timer(maxDuration, () async => onLimit?.call(await stop()));
    notifyListeners();
  }

  /// Stops and returns the recording (null if too short or failed).
  Future<Recording?> stop() async {
    if (!recording) return null;
    final ms = elapsed.inMilliseconds;
    _cleanup();
    final where = await _rec.stop();
    final bytes = await takeRecording(where ?? _path);
    notifyListeners();
    if (bytes == null || bytes.isEmpty || ms < 500) return null;
    if (bytes.length > FilePacket.maxContent) return null;
    return Recording(bytes, _mime, ms);
  }

  Future<void> cancel() async {
    if (!recording) return;
    _cleanup();
    final where = await _rec.stop();
    await takeRecording(where ?? _path);
    notifyListeners();
  }

  void _cleanup() {
    recording = false;
    _started = null;
    level = 0;
    _limit?.cancel();
    _tick?.cancel();
    unawaited(_amp?.cancel());
  }

  @override
  void dispose() {
    _cleanup();
    unawaited(_rec.dispose());
    super.dispose();
  }
}

/// Plays one voice message at a time.
class VoicePlayer extends ChangeNotifier {
  VoicePlayer._() {
    _player.onPlayerComplete.listen((_) {
      playing = null;
      position = Duration.zero;
      notifyListeners();
    });
    _player.onPositionChanged.listen((p) {
      position = p;
      notifyListeners();
    });
  }
  static final instance = VoicePlayer._();

  final _player = AudioPlayer();

  /// Id of the message playing.
  String? playing;
  Duration position = Duration.zero;
  String? error;

  Future<void> toggle(String id, Future<Uint8List?> Function() load, String mime) async {
    if (playing == id) {
      await _player.stop();
      playing = null;
      position = Duration.zero;
      notifyListeners();
      return;
    }
    await _player.stop();
    final bytes = await load();
    if (bytes == null) {
      error = 'Son introuvable';
      notifyListeners();
      return;
    }
    error = null;
    playing = id;
    position = Duration.zero;
    notifyListeners();
    try {
      await _player.play(BytesSource(bytes, mimeType: mime));
    } catch (e) {
      playing = null;
      error = 'Lecture impossible';
      notifyListeners();
    }
  }
}
