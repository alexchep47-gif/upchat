import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../phone_mesh/phone_mesh_controller.dart';
import 'notifications.dart';

/// Where a call is.
enum CallState { idle, calling, ringing, connecting, connected, ended }

/// One voice or video call, phone to phone with WebRTC. No server: the
/// phones find each other on the same Wi‑Fi or hotspot (their local
/// addresses), and the set-up messages go encrypted through the mesh.
class CallSession {
  CallSession({required this.id, required this.peer, required this.video, required this.outgoing, required this.signal});

  final String id;
  final String peer;
  final bool video;
  final bool outgoing;

  /// Sends a set-up message to the other phone.
  final Future<void> Function(Map<String, Object?>) signal;

  RTCPeerConnection? _pc;
  MediaStream? local;
  MediaStream? remote;
  final _pendingIce = <RTCIceCandidate>[];
  bool _remoteSet = false;
  bool closed = false;

  /// Called when the connection or the streams change.
  void Function()? onChange;

  /// Called once the media flows, or when it fails.
  void Function(bool connected)? onConnected;

  RTCPeerConnectionState? connection;

  static const _config = <String, dynamic>{
    // Local addresses only: same Wi‑Fi or hotspot, nothing leaves the network.
    'iceServers': <Map<String, dynamic>>[],
    'sdpSemantics': 'unified-plan',
  };

  Future<void> _open() async {
    local = await navigator.mediaDevices.getUserMedia({
      'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
      'video': video ? {'facingMode': 'user', 'width': 640, 'height': 480, 'frameRate': 24} : false,
    });
    final pc = _pc = await createPeerConnection(_config);
    for (final t in local!.getTracks()) {
      await pc.addTrack(t, local!);
    }
    pc.onIceCandidate = (c) {
      if (c.candidate == null) return;
      unawaited(signal({'t': 'ice', 'cand': c.candidate, 'mid': c.sdpMid, 'idx': c.sdpMLineIndex}));
    };
    pc.onTrack = (e) {
      if (e.streams.isNotEmpty) {
        remote = e.streams.first;
        onChange?.call();
      }
    };
    pc.onConnectionState = (s) {
      connection = s;
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) onConnected?.call(true);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) onConnected?.call(false);
      onChange?.call();
    };
  }

  /// Calls: opens the micro (and camera), sends the offer.
  Future<void> start() async {
    await _open();
    final offer = await _pc!.createOffer({'offerToReceiveAudio': true, 'offerToReceiveVideo': video});
    await _pc!.setLocalDescription(offer);
    await signal({'t': 'offer', 'sdp': offer.sdp, 'video': video});
  }

  /// Answers the [sdp] offer.
  Future<void> accept(String sdp) async {
    await _open();
    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    await _remoteReady();
    final answer = await _pc!.createAnswer({});
    await _pc!.setLocalDescription(answer);
    await signal({'t': 'answer', 'sdp': answer.sdp});
  }

  Future<void> _remoteReady() async {
    _remoteSet = true;
    for (final c in _pendingIce) {
      await _pc!.addCandidate(c);
    }
    _pendingIce.clear();
  }

  /// A set-up message from the other phone.
  Future<void> onSignal(Map<String, Object?> m) async {
    if (closed) return;
    switch (m['t']) {
      case 'answer':
        final sdp = m['sdp'];
        if (sdp is String && _pc != null) {
          await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
          await _remoteReady();
        }
      case 'ice':
        final cand = m['cand'];
        if (cand is! String) return;
        final c = RTCIceCandidate(cand, m['mid'] as String?, m['idx'] as int?);
        if (_remoteSet && _pc != null) {
          await _pc!.addCandidate(c);
        } else {
          _pendingIce.add(c);
        }
    }
  }

  bool muted = false;
  bool cameraOff = false;

  void setMuted(bool on) {
    muted = on;
    for (final t in local?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !on;
    }
    onChange?.call();
  }

  void setCameraOff(bool on) {
    cameraOff = on;
    for (final t in local?.getVideoTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !on;
    }
    onChange?.call();
  }

  Future<void> switchCamera() async {
    final t = local?.getVideoTracks().firstOrNull;
    if (t != null) await Helper.switchCamera(t);
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    for (final t in local?.getTracks() ?? const <MediaStreamTrack>[]) {
      await t.stop();
    }
    await local?.dispose();
    await _pc?.close();
    _pc = null;
  }
}

/// Calls of this phone: one at a time, to or from a phone of the mesh.
class CallController extends ChangeNotifier {
  CallController({required this.phones, this.notifier}) {
    // The mesh is rebuilt when a setting changes: follow it.
    phones.addListener(_follow);
    _follow();
  }

  Object? _attached;
  void _follow() {
    if (phones.mesh != null && !identical(phones.mesh, _attached)) attach();
  }

  static CallController? instance;
  final PhoneMeshController phones;
  final MessageNotifier? notifier;

  CallSession? session;
  CallState state = CallState.idle;
  String? reason;
  DateTime? connectedAt;
  Timer? _ring;
  String? _offer;
  StreamSubscription<(String, Map<String, Object?>)>? _sub;
  bool speaker = false;

  /// Called when a call comes in (the app shows the call screen).
  /// Set by the screen that shows calls (one for the whole app).
  static void Function(CallController)? onIncoming;

  /// Starts listening to the mesh (again after it was rebuilt).
  void attach() {
    _attached = phones.mesh;
    unawaited(_sub?.cancel());
    _sub = phones.mesh?.callSignals.listen((e) => unawaited(_onSignal(e.$1, e.$2)));
  }

  Future<void> _signal(String peer, String id, Map<String, Object?> m) async {
    await phones.mesh?.sendCallSignal(peer, {...m, 'c': id});
  }

  CallSession _session(String id, String peer, {required bool video, required bool outgoing}) {
    final s = CallSession(id: id, peer: peer, video: video, outgoing: outgoing, signal: (m) => _signal(peer, id, m));
    s.onChange = notifyListeners;
    s.onConnected = (ok) {
      if (ok) {
        _ring?.cancel();
        state = CallState.connected;
        connectedAt = DateTime.now();
        notifyListeners();
      } else {
        unawaited(_end('Connexion impossible : les deux téléphones doivent être sur le même Wi‑Fi ou point d’accès.'));
      }
    };
    return s;
  }

  /// Calls [peer] (voice, or video too).
  Future<void> call(String peer, {required bool video}) async {
    if (state != CallState.idle && state != CallState.ended) return;
    final id = _newId();
    reason = null;
    state = CallState.calling;
    final s = session = _session(id, peer, video: video, outgoing: true);
    notifyListeners();
    _ring = Timer(const Duration(seconds: 45), () => unawaited(hangUp(reason: 'Pas de réponse.')));
    try {
      await s.start();
      state = CallState.calling;
      notifyListeners();
    } catch (e) {
      await _end('Micro ou caméra indisponible.');
    }
  }

  Future<void> _onSignal(String from, Map<String, Object?> m) async {
    final id = m['c'];
    if (id is! String) return;
    final s = session;
    switch (m['t']) {
      case 'offer':
        if (s != null && !s.closed && s.id != id) {
          await _signal(from, id, {'t': 'busy'});
          return;
        }
        final sdp = m['sdp'];
        if (sdp is! String) return;
        _offer = sdp;
        reason = null;
        session = _session(id, from, video: m['video'] == true, outgoing: false);
        state = CallState.ringing;
        _ring?.cancel();
        _ring = Timer(const Duration(seconds: 45), () => unawaited(decline()));
        notifyListeners();
        unawaited(notifier?.show(
          conversation: 'call:$id',
          title: '${phones.peerName(from)} t’appelle',
          body: m['video'] == true ? 'Appel vidéo UpChat' : 'Appel vocal UpChat',
        ));
        onIncoming?.call(this);
      case 'answer' || 'ice':
        if (s != null && s.id == id && s.peer == from) {
          if (m['t'] == 'answer') {
            state = CallState.connecting;
            notifyListeners();
          }
          await s.onSignal(m);
        }
      case 'end' || 'decline' || 'busy':
        if (s != null && s.id == id && s.peer == from) {
          await _end(switch (m['t']) {
            'busy' => '${phones.peerName(from)} est déjà en appel.',
            'decline' => '${phones.peerName(from)} a refusé l’appel.',
            _ => 'Appel terminé.',
          }, tell: false);
        }
    }
  }

  /// Answers the call ringing now.
  Future<void> answer() async {
    final s = session;
    final offer = _offer;
    if (s == null || offer == null || state != CallState.ringing) return;
    _ring?.cancel();
    unawaited(notifier?.clear('call:${s.id}'));
    state = CallState.connecting;
    notifyListeners();
    _ring = Timer(const Duration(seconds: 25), () {
      if (state != CallState.connected) {
        unawaited(hangUp(reason: 'Connexion impossible : les deux téléphones doivent être sur le même Wi‑Fi ou point d’accès.'));
      }
    });
    try {
      await s.accept(offer);
    } catch (_) {
      await hangUp(reason: 'Micro ou caméra indisponible.');
    }
  }

  Future<void> decline() async {
    final s = session;
    if (s == null) return;
    unawaited(notifier?.clear('call:${s.id}'));
    await _signal(s.peer, s.id, {'t': 'decline'});
    await _end('Appel refusé.', tell: false);
  }

  Future<void> hangUp({String reason = 'Appel terminé.'}) => _end(reason);

  Future<void> _end(String why, {bool tell = true}) async {
    final s = session;
    _ring?.cancel();
    if (s == null || s.closed) return;
    if (tell) await _signal(s.peer, s.id, {'t': 'end'});
    await s.close();
    unawaited(notifier?.clear('call:${s.id}'));
    reason = why;
    state = CallState.ended;
    connectedAt = null;
    notifyListeners();
  }

  /// Back to no call (after the "ended" screen).
  void reset() {
    if (state != CallState.ended) return;
    state = CallState.idle;
    session = null;
    notifyListeners();
  }

  Future<void> setSpeaker(bool on) async {
    speaker = on;
    try {
      await Helper.setSpeakerphoneOn(on);
    } catch (_) {}
    notifyListeners();
  }

  static String _newId() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  @override
  void dispose() {
    _ring?.cancel();
    phones.removeListener(_follow);
    unawaited(_sub?.cancel());
    super.dispose();
  }
}
