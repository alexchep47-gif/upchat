import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../phone_mesh/phone_mesh_controller.dart';
import '../phone_mesh/rich.dart';
import '../platform/safety.dart';
import '../platform/sos_camera.dart';
import '../ui/photo_tools.dart' show preparePhoto;
import 'sos_net.dart';
import 'storage.dart';
import 'voice.dart';

/// The SOS: alerts every phone around at once (in clear, relayed by all),
/// takes a photo and records 10 s, locks the screen after 10 s, and can be
/// cancelled. With nobody in reach it goes by SMS to the emergency numbers;
/// with Internet, to the UpChat users out of reach too.
class SosController extends ChangeNotifier {
  SosController({
    required this.phones,
    this.store,
    SosNet? net,
    this.takePhoto = takeSosPhoto,
    Future<({double lat, double lon, int acc})?> Function()? locate,
    Future<int?> Function()? battery,
    this.recordFor = const Duration(seconds: 10),
  })  : net = net ?? SosNet(),
        _locate = locate ?? _defaultLocate,
        _battery = battery ?? Safety.battery;

  static SosController? instance;

  static const numbersKey = 'sos_numbers';
  static const internetKey = 'sos_internet';

  final PhoneMeshController phones;
  final LocalStore? store;
  final SosNet net;
  final Future<Uint8List?> Function() takePhoto;
  final Future<({double lat, double lon, int acc})?> Function() _locate;
  final Future<int?> Function() _battery;
  final Duration recordFor;

  /// What happened during the last SOS, for the screen.
  final List<String> log = [];
  bool lockAllowed = false;
  bool _smsSent = false;
  VoiceRecorder? _recorder;
  Timer? _follow;
  Timer? _poll;

  List<String> get numbers => [for (final n in store?.setting<List<dynamic>>(numbersKey) ?? const []) '$n'];
  bool get internet => store?.setting<bool>(internetKey) ?? true;
  SosAlert? get active => phones.myActiveAlert;

  Future<void> addNumber(String n) async {
    final clean = n.replaceAll(RegExp(r'[^0-9+*#]'), '');
    if (clean.length < 3) return;
    await store?.setSetting(numbersKey, {...numbers, clean}.toList());
    notifyListeners();
  }

  Future<void> removeNumber(String n) async {
    await store?.setSetting(numbersKey, [for (final x in numbers) if (x != n) x]);
    notifyListeners();
  }

  Future<void> setInternet(bool on) async {
    await store?.setSetting(internetKey, on);
    _syncPoll();
    notifyListeners();
  }

  Future<void> refreshLock() async {
    lockAllowed = await Safety.lockAllowed();
    notifyListeners();
  }

  Future<void> allowLock() async {
    lockAllowed = await Safety.allowLock();
    notifyListeners();
  }

  void _note(String s) {
    log.add(s);
    notifyListeners();
  }

  /// Starts the SOS. [granted]: the permissions the user gave (camera,
  /// micro, position, sms).
  Future<SosAlert?> trigger({Set<String> granted = const {'camera', 'micro', 'position', 'sms'}}) async {
    if (active != null) return active;
    log.clear();
    _smsSent = false;
    if (!phones.running) {
      try {
        await phones.start();
      } catch (_) {}
    }
    final pos = granted.contains('position') ? await _locate() : null;
    final bat = await _battery();
    final mesh = phones.mesh;
    if (mesh == null) return null;
    final a = await mesh.sendSos(latitude: pos?.lat, longitude: pos?.lon, accuracy: pos?.acc, battery: bat);
    final around = phones.peers.length;
    _note(around > 0
        ? 'Alerte envoyée à $around téléphone${around > 1 ? 's' : ''} à portée (et relayée plus loin).'
        : 'Aucun téléphone à portée : l’alerte attend le prochain qui passe.');
    if (around == 0) unawaited(_sms(a, granted.contains('sms')));
    if (internet) unawaited(_publish(a));
    // Photo and recording at the same time.
    unawaited(Future.wait([
      if (granted.contains('camera')) _photo(a),
      if (granted.contains('micro')) _record(a),
    ]));
    // Newer position and battery every minute for an hour.
    _follow?.cancel();
    var rounds = 0;
    _follow = Timer.periodic(const Duration(minutes: 1), (t) async {
      if (++rounds > 60 || !a.active) {
        t.cancel();
        return;
      }
      final p = granted.contains('position') ? await _locate() : null;
      await mesh.updateSos(a, latitude: p?.lat, longitude: p?.lon, accuracy: p?.acc, battery: await _battery());
      if (internet) unawaited(_publish(a, quiet: true));
    });
    notifyListeners();
    return a;
  }

  /// Locks the screen (end of the countdown), if allowed.
  Future<bool> lock() async {
    final ok = await Safety.lockNow();
    if (ok) _note('Écran verrouillé.');
    return ok;
  }

  Future<void> _sms(SosAlert a, bool allowed) async {
    final list = numbers;
    if (list.isEmpty) {
      _note('Aucun numéro d’urgence défini : pas de SMS.');
      return;
    }
    if (!allowed) {
      _note('SMS non autorisés : pas de SMS.');
      return;
    }
    final r = await Safety.sendSms(list, smsText(a));
    _smsSent = r.sent > 0;
    _note(r.sent > 0 ? 'SMS envoyé à ${r.sent} numéro${r.sent > 1 ? 's' : ''} d’urgence.' : 'SMS impossibles${r.errors.isEmpty ? '' : ' : ${r.errors.first}'}.');
  }

  /// The SMS sent to the emergency numbers.
  static String smsText(SosAlert a) {
    final when = '${a.time.hour.toString().padLeft(2, '0')}:${a.time.minute.toString().padLeft(2, '0')}';
    return [
      'SOS UpChat : ${a.name} a besoin d’aide ($when).',
      if (a.mapLink != null) 'Position : ${a.mapLink}${a.accuracy != null ? ' (±${a.accuracy} m)' : ''}',
      if (a.mapLink == null) 'Position inconnue.',
      if (a.battery != null) 'Batterie : ${a.battery} %',
    ].join('\n');
  }

  Future<void> _publish(SosAlert a, {bool quiet = false}) async {
    final me = phones.mesh?.identity;
    if (me == null) return;
    try {
      await net.publish(a, me);
      if (!quiet) _note('Alerte envoyée par Internet aux utilisateurs d’UpChat hors de portée.');
    } catch (_) {
      if (!quiet) _note('Pas d’Internet : alerte lointaine impossible pour l’instant.');
    }
  }

  Future<void> _photo(SosAlert a) async {
    final raw = await takePhoto();
    if (raw == null) {
      _note('Photo impossible.');
      return;
    }
    final small = await preparePhoto(raw, maxBytes: 40000, maxSide: 900);
    if (small != null) await phones.mesh?.sendSosPhoto(a, small.jpeg);
    _note('Photo prise et envoyée.');
    if (internet) {
      final big = await preparePhoto(raw, maxBytes: 300000, maxSide: 1600) ?? small;
      if (big != null) {
        try {
          await net.publishMedia(a.id, photo: true, bytes: big.jpeg);
        } catch (_) {}
      }
    }
  }

  Future<void> _record(SosAlert a) async {
    final r = _recorder = VoiceRecorder();
    try {
      await r.start();
      _note('Enregistrement en cours…');
      await Future<void>.delayed(recordFor);
      final rec = await r.stop();
      if (rec == null) {
        _note('Enregistrement impossible.');
        return;
      }
      if (!a.cancelled) {
        await phones.mesh?.sendSosVoice(a, rec.bytes, mime: rec.mime, durationMs: rec.durationMs);
        _note('Enregistrement de ${(rec.durationMs / 1000).round()} s envoyé.');
        if (internet) {
          try {
            await net.publishMedia(a.id, photo: false, bytes: rec.bytes, mime: rec.mime, durationMs: rec.durationMs);
          } catch (_) {}
        }
      }
    } catch (_) {
      _note('Micro indisponible.');
    } finally {
      r.dispose();
      _recorder = null;
    }
  }

  /// "I'm safe": cancels for everyone (mesh, Internet, SMS if one went).
  Future<void> cancel() async {
    final a = active;
    _follow?.cancel();
    await _recorder?.cancel();
    if (a == null) return;
    await phones.mesh?.cancelSos(a);
    if (internet) unawaited(_publish(a, quiet: true));
    if (_smsSent) {
      unawaited(Safety.sendSms(numbers, 'UpChat : ${a.name} a annulé son SOS. Tout va bien.'));
    }
    _note('SOS annulé.');
    notifyListeners();
  }

  // ---- alerts from far away ---------------------------------------------------

  /// Reads the alerts sent by Internet every minute while UpChat runs.
  void startListening() {
    _syncPoll();
  }

  void _syncPoll() {
    _poll?.cancel();
    if (!internet) return;
    unawaited(pollOnce());
    _poll = Timer.periodic(const Duration(minutes: 1), (_) => unawaited(pollOnce()));
  }

  final _pendingMedia = <String, List<SosNetEvent>>{};

  Future<void> pollOnce() async {
    final mesh = phones.mesh;
    if (mesh == null) return;
    try {
      for (final e in await net.poll()) {
        final alert = e.alert;
        if (alert != null) {
          if (alert.from == phones.myId) continue;
          if (DateTime.now().difference(alert.time) > const Duration(hours: 6)) continue;
          // A phone known here must sign with its own key.
          final known = mesh.peers[alert.from]?.signingKey;
          if (known != null && !listEquals(known, e.signingKey)) continue;
          final old = mesh.alerts[alert.id];
          if (old != null && old.cancelled == alert.cancelled && old.battery == alert.battery && old.latitude == alert.latitude) continue;
          await mesh.addAlertFromElsewhere(alert);
          for (final m in _pendingMedia.remove(alert.id) ?? const <SosNetEvent>[]) {
            await _media(m);
          }
        } else if (e.mediaId != null) {
          if (mesh.alerts.containsKey(e.mediaId)) {
            await _media(e);
          } else {
            _pendingMedia.putIfAbsent(e.mediaId!, () => []).add(e);
          }
        }
      }
    } catch (_) {
      // No Internet now: next minute.
    }
  }

  Future<void> _media(SosNetEvent e) async {
    final mesh = phones.mesh;
    final a = mesh?.alerts[e.mediaId];
    if (mesh == null || a == null || a.from == phones.myId) return;
    if (e.photo ? a.hasPhoto : a.hasVoice) return;
    final bytes = await net.download(e.url!);
    if (bytes == null) return;
    final copy = SosAlert.fromJson(a.toJson())!;
    if (!e.photo) {
      copy
        ..voiceMs = e.durationMs
        ..voiceMime = e.mime;
    }
    await mesh.addAlertFromElsewhere(copy, photo: e.photo ? bytes : null, voice: e.photo ? null : bytes);
  }

  @override
  void dispose() {
    _follow?.cancel();
    _poll?.cancel();
    super.dispose();
  }
}

Future<({double lat, double lon, int acc})?> _defaultLocate() async {
  try {
    final p = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 8)),
    );
    return (lat: p.latitude, lon: p.longitude, acc: p.accuracy.round());
  } catch (_) {
    try {
      final p = await Geolocator.getLastKnownPosition();
      return p == null ? null : (lat: p.latitude, lon: p.longitude, acc: p.accuracy.round());
    } catch (_) {
      return null;
    }
  }
}
