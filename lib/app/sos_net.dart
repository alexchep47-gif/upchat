import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../phone_mesh/identity.dart';
import '../phone_mesh/rich.dart';

/// Distress alerts by Internet, for the UpChat users out of reach: a public
/// ntfy.sh topic every UpChat listens to. An alert is a JSON message signed
/// with the phone's key (anyone can read it, nobody can change it); its
/// photo and recording follow as attachments.
class SosNet {
  SosNet({http.Client? client, this.server = 'https://ntfy.sh', this.topic = defaultTopic}) : _http = client ?? http.Client();

  static const defaultTopic = 'upchat-sos-alerts-v1';
  final http.Client _http;
  final String server;
  final String topic;

  /// ntfy id of the last message read (polls continue from there).
  String? since;

  Uri get _topicUri => Uri.parse('$server/$topic');

  // ---- sending -------------------------------------------------------------------

  /// Publishes an alert (or its cancellation), signed by [me].
  Future<void> publish(SosAlert a, MeshIdentity me) async {
    final body = await signedEnvelope(a, me);
    final r = await _http
        .post(_topicUri, headers: {'Title': 'SOS UpChat', 'Tags': 'sos'}, body: body)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode >= 300) throw SosNetException('ntfy ${r.statusCode}');
  }

  /// Publishes the photo or the recording of alert [id].
  Future<void> publishMedia(String id, {required bool photo, required Uint8List bytes, String mime = 'audio/mp4', int durationMs = 0}) async {
    final note = jsonEncode({'upchat': 1, 'media': id, 'kind': photo ? 'photo' : 'voice', if (!photo) 'mime': mime, if (!photo) 'ms': durationMs});
    final r = await _http
        .put(_topicUri,
            headers: {'Filename': photo ? 'sos-$id.jpg' : 'sos-$id.m4a', 'Message': note, 'Tags': 'sos'}, body: bytes)
        .timeout(const Duration(seconds: 60));
    if (r.statusCode >= 300) throw SosNetException('ntfy ${r.statusCode}');
  }

  static Future<String> signedEnvelope(SosAlert a, MeshIdentity me) async {
    final content = jsonEncode({...a.toWire(), 'from': a.from, 'name': a.name, 't': a.time.millisecondsSinceEpoch});
    final sig = await me.sign(Uint8List.fromList(utf8.encode(content)));
    return jsonEncode({'upchat': 1, 'sos': content, 'sig': base64Encode(sig), 'pk': base64Encode(me.signingPublic)});
  }

  // ---- receiving -----------------------------------------------------------------

  /// Reads the messages since the last poll (the last 12 hours the first
  /// time): the alerts with a valid signature, and the photos and
  /// recordings that came with them.
  Future<List<SosNetEvent>> poll() async {
    final uri = Uri.parse('$server/$topic/json?poll=1&since=${since ?? '12h'}');
    final r = await _http.get(uri).timeout(const Duration(seconds: 30));
    if (r.statusCode >= 300) throw SosNetException('ntfy ${r.statusCode}');
    final events = <SosNetEvent>[];
    for (final line in const LineSplitter().convert(utf8.decode(r.bodyBytes, allowMalformed: true))) {
      if (line.trim().isEmpty) continue;
      Map<String, Object?> m;
      try {
        m = jsonDecode(line) as Map<String, Object?>;
      } catch (_) {
        continue;
      }
      if (m['event'] != 'message') continue;
      if (m['id'] is String) since = m['id'] as String;
      final e = await parse(m);
      if (e != null) events.add(e);
    }
    return events;
  }

  /// One ntfy message: an alert, a media of an alert, or nothing of ours.
  static Future<SosNetEvent?> parse(Map<String, Object?> m) async {
    final text = m['message'];
    if (text is! String) return null;
    Map<String, Object?> j;
    try {
      j = jsonDecode(text) as Map<String, Object?>;
    } catch (_) {
      return null;
    }
    if (j['upchat'] != 1) return null;
    if (j['media'] is String) {
      final att = m['attachment'];
      final url = att is Map ? att['url'] : null;
      if (url is! String) return null;
      return SosNetEvent.media(
        id: j['media'] as String,
        photo: j['kind'] == 'photo',
        url: url,
        mime: j['mime'] as String? ?? 'audio/mp4',
        durationMs: j['ms'] as int? ?? 0,
      );
    }
    final content = j['sos'];
    final sig = j['sig'];
    final pk = j['pk'];
    if (content is! String || sig is! String || pk is! String) return null;
    try {
      final ok = await Ed25519().verify(
        utf8.encode(content),
        signature: Signature(base64Decode(sig), publicKey: SimplePublicKey(base64Decode(pk), type: KeyPairType.ed25519)),
      );
      if (!ok) return null;
      final w = jsonDecode(content) as Map<String, Object?>;
      final from = w['from'];
      final t = w['t'];
      if (from is! String || t is! int) return null;
      final a = SosAlert.fromWire(w, from: from, name: w['name'] as String? ?? from, time: DateTime.fromMillisecondsSinceEpoch(t));
      if (a == null) return null;
      return SosNetEvent.alert(a..viaInternet = true, signingKey: base64Decode(pk));
    } catch (_) {
      return null;
    }
  }

  /// Downloads a photo or recording (at most 2 MB).
  Future<Uint8List?> download(String url) async {
    final uri = Uri.tryParse(url);
    // Only from the server itself.
    if (uri == null || uri.host != Uri.parse(server).host) return null;
    final r = await _http.get(uri).timeout(const Duration(seconds: 60));
    if (r.statusCode >= 300 || r.bodyBytes.length > 2000000) return null;
    return r.bodyBytes;
  }
}

class SosNetEvent {
  SosNetEvent.alert(SosAlert this.alert, {required this.signingKey})
      : mediaId = null,
        photo = false,
        url = null,
        mime = '',
        durationMs = 0;
  SosNetEvent.media({required String id, required this.photo, required String this.url, required this.mime, required this.durationMs})
      : alert = null,
        signingKey = null,
        mediaId = id;

  final SosAlert? alert;
  final List<int>? signingKey;
  final String? mediaId;
  final bool photo;
  final String? url;
  final String mime;
  final int durationMs;
}

class SosNetException implements Exception {
  SosNetException(this.message);
  final String message;
  @override
  String toString() => message;
}
