import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../app/calls.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/permissions.dart';
import 'chat_extras.dart';

/// Starts a call to [peer] and shows it.
Future<void> startCall(BuildContext context, PhoneMeshController phones, String peer, {required bool video}) async {
  final calls = CallController.instance;
  if (calls == null) return;
  final nav = Navigator.of(context);
  if (!await Permissions.microphone(context)) return;
  if (video && !await Permissions.camera()) return;
  unawaited(calls.call(peer, video: video));
  await nav.push(MaterialPageRoute<void>(builder: (_) => CallScreen(calls: calls, phones: phones)));
}

/// Shows the call ringing or going on.
Future<void> showCallScreen(NavigatorState nav, CallController calls, PhoneMeshController phones) =>
    nav.push(MaterialPageRoute<void>(builder: (_) => CallScreen(calls: calls, phones: phones)));

class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.calls, required this.phones});
  final CallController calls;
  final PhoneMeshController phones;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  final _remote = RTCVideoRenderer();
  final _local = RTCVideoRenderer();
  bool _ready = false;
  Timer? _tick;
  Timer? _close;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
    widget.calls.addListener(_changed);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
  }

  Future<void> _init() async {
    await _remote.initialize();
    await _local.initialize();
    if (mounted) setState(() => _ready = true);
    _changed();
  }

  void _changed() {
    if (!mounted) return;
    final s = widget.calls.session;
    if (_ready) {
      if (_remote.srcObject != s?.remote) _remote.srcObject = s?.remote;
      if (_local.srcObject != s?.local) _local.srcObject = s?.local;
    }
    if (widget.calls.state == CallState.ended && _close == null) {
      _close = Timer(const Duration(seconds: 2), () {
        widget.calls.reset();
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.calls.removeListener(_changed);
    _tick?.cancel();
    _close?.cancel();
    _remote.srcObject = null;
    _local.srcObject = null;
    unawaited(_remote.dispose());
    unawaited(_local.dispose());
    super.dispose();
  }

  String _status(CallController c) {
    switch (c.state) {
      case CallState.calling:
        return 'Appel en cours…';
      case CallState.ringing:
        return c.session?.video == true ? 'Appel vidéo entrant' : 'Appel vocal entrant';
      case CallState.connecting:
        return 'Connexion…';
      case CallState.connected:
        final d = DateTime.now().difference(c.connectedAt ?? DateTime.now());
        return '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
      case CallState.ended:
        return c.reason ?? 'Appel terminé';
      case CallState.idle:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.calls;
    final s = c.session;
    final peer = s?.peer ?? '';
    final name = peer.isEmpty ? '' : widget.phones.peerName(peer);
    final video = s?.video == true;
    final showRemote = video && _ready && s?.remote != null && c.state == CallState.connected;
    return PopScope(
      canPop: c.state == CallState.ended || c.state == CallState.idle,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B1F33),
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (showRemote) RTCVideoView(_remote, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
            if (video && _ready && s?.local != null && !(s?.cameraOff ?? false))
              Positioned(
                right: 16,
                top: MediaQuery.paddingOf(context).top + 16,
                width: 110,
                height: 150,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: RTCVideoView(_local, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                ),
              ),
            SafeArea(
              child: Column(
                children: [
                  const SizedBox(height: 40),
                  if (!showRemote) PeerAvatar(phones: widget.phones, peer: peer, name: name, size: 110),
                  const SizedBox(height: 16),
                  Text(name, style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(_status(c), key: const Key('call-status'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 17)),
                  const Spacer(),
                  if (c.state == CallState.ringing)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _RoundButton(key: const Key('call-decline'), icon: Icons.call_end_rounded, color: Colors.red, label: 'Refuser', onTap: c.decline),
                        _RoundButton(
                          key: const Key('call-answer'),
                          icon: video ? Icons.videocam_rounded : Icons.call_rounded,
                          color: const Color(0xFF34C759),
                          label: 'Répondre',
                          onTap: () async {
                            if (!await Permissions.microphone(context)) return;
                            if (video) await Permissions.camera();
                            await c.answer();
                          },
                        ),
                      ],
                    )
                  else if (c.state != CallState.ended)
                    Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _RoundButton(
                              key: const Key('call-mute'),
                              icon: (s?.muted ?? false) ? Icons.mic_off_rounded : Icons.mic_rounded,
                              color: (s?.muted ?? false) ? Colors.white : Colors.white24,
                              iconColor: (s?.muted ?? false) ? Colors.black : Colors.white,
                              label: 'Muet',
                              onTap: () => s?.setMuted(!(s.muted)),
                            ),
                            _RoundButton(
                              key: const Key('call-speaker'),
                              icon: Icons.volume_up_rounded,
                              color: c.speaker ? Colors.white : Colors.white24,
                              iconColor: c.speaker ? Colors.black : Colors.white,
                              label: 'Haut‑parleur',
                              onTap: () => c.setSpeaker(!c.speaker),
                            ),
                            if (video)
                              _RoundButton(
                                key: const Key('call-switch'),
                                icon: Icons.cameraswitch_rounded,
                                color: Colors.white24,
                                label: 'Caméra',
                                onTap: () => s?.switchCamera(),
                              ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        _RoundButton(key: const Key('call-hangup'), icon: Icons.call_end_rounded, color: Colors.red, label: 'Raccrocher', onTap: c.hangUp),
                      ],
                    ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({super.key, required this.icon, required this.color, required this.label, required this.onTap, this.iconColor = Colors.white});
  final IconData icon;
  final Color color;
  final Color iconColor;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(width: 68, height: 68, child: Icon(icon, color: iconColor, size: 30)),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
      ],
    );
  }
}
