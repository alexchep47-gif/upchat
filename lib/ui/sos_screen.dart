import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../app/sos.dart';
import '../app/voice.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../phone_mesh/rich.dart';
import '../platform/permissions.dart';
import 'chat_extras.dart' show showPhoto;
import 'format.dart';
import 'theme.dart';

/// The red SOS button. A tap starts the alert at once (10 s to cancel
/// before the screen locks).
class SosButton extends StatelessWidget {
  const SosButton({super.key, required this.sos, this.size = 64});
  final SosController sos;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: sos,
      builder: (context, _) {
        final on = sos.active != null;
        return Semantics(
          button: true,
          label: on ? 'SOS en cours' : 'Déclencher un SOS',
          child: GestureDetector(
            key: const Key('sos-button'),
            onTap: () => on ? openSosScreen(context, sos) : startSos(context, sos),
            child: Container(
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: UpTokens.danger,
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: [BoxShadow(color: UpTokens.danger.withValues(alpha: on ? 0.7 : 0.35), blurRadius: on ? 22 : 10)],
              ),
              child: Text('SOS', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: size * 0.3)),
            ),
          ),
        );
      },
    );
  }
}

/// Starts the SOS and shows its screen.
Future<void> startSos(BuildContext context, SosController sos) async {
  final nav = Navigator.of(context);
  final granted = await Permissions.sos();
  unawaited(sos.trigger(granted: granted));
  await nav.push(MaterialPageRoute<void>(builder: (_) => SosScreen(sos: sos, countdown: true)));
}

Future<void> openSosScreen(BuildContext context, SosController sos) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SosScreen(sos: sos, countdown: false)));

/// This phone's SOS: countdown before locking, what was done, cancel.
class SosScreen extends StatefulWidget {
  const SosScreen({super.key, required this.sos, required this.countdown});
  final SosController sos;
  final bool countdown;

  @override
  State<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends State<SosScreen> {
  static const lockAfter = 10;
  int _left = lockAfter;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.countdown) {
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        setState(() => _left--);
        if (_left <= 0) {
          t.cancel();
          unawaited(widget.sos.lock());
        }
      });
    } else {
      _left = 0;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _cancel() async {
    _timer?.cancel();
    await widget.sos.cancel();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFB00020),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.sos,
          builder: (context, _) {
            final a = widget.sos.active;
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded, color: Colors.white),
                        tooltip: 'Fermer (le SOS continue)',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text('SOS', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 64, fontWeight: FontWeight.w900)),
                  Text(
                    a == null && widget.sos.log.contains('SOS annulé.')
                        ? 'SOS annulé'
                        : a == null
                            ? 'Envoi de l’alerte…'
                            : 'Alerte envoyée à ${a.time.hour.toString().padLeft(2, '0')}:${a.time.minute.toString().padLeft(2, '0')}',
                    key: const Key('sos-state'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                  if (_left > 0) ...[
                    const SizedBox(height: 16),
                    Text(
                      widget.sos.lockAllowed ? 'Verrouillage dans $_left s' : 'Photo et enregistrement : $_left s',
                      key: const Key('sos-countdown'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Expanded(
                    child: ListView(
                      children: [
                        for (final line in widget.sos.log)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.check_circle_rounded, color: Colors.white70, size: 18),
                                const SizedBox(width: 8),
                                Expanded(child: Text(line, style: const TextStyle(color: Colors.white, fontSize: 16))),
                              ],
                            ),
                          ),
                        if (a != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(a.summary(), style: const TextStyle(color: Colors.white70, fontSize: 14)),
                          ),
                      ],
                    ),
                  ),
                  if (a != null)
                    FilledButton(
                      key: const Key('sos-cancel'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFFB00020),
                        minimumSize: const Size.fromHeight(60),
                        textStyle: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                      ),
                      onPressed: _cancel,
                      child: Text(_left > 0 ? 'Annuler le SOS' : 'Je vais bien — annuler le SOS'),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Someone else's alert: who, where, battery, photo, recording.
class AlertScreen extends StatelessWidget {
  const AlertScreen({super.key, required this.phones, required this.id, this.me});
  final PhoneMeshController phones;
  final String id;
  final LatLng? me;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return ListenableBuilder(
      listenable: phones,
      builder: (context, _) {
        final a = phones.mesh?.alerts[id];
        return Scaffold(
          appBar: AppBar(
            backgroundColor: a?.cancelled ?? false ? null : UpTokens.danger,
            foregroundColor: a?.cancelled ?? false ? null : Colors.white,
            title: Text(a == null ? 'Alerte' : 'SOS de ${phones.aliases[a.from] ?? a.name}'),
          ),
          body: a == null
              ? const Center(child: Text('Alerte introuvable.'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      a.cancelled ? 'Annulé : la personne est en sécurité.' : 'Demande de l’aide depuis ${relativeTime(a.time)}.',
                      key: const Key('alert-state'),
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: a.cancelled ? UpTheme.signal : UpTokens.danger),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        a.summary(),
                        if (me != null && a.hasPosition) 'à ${distanceLabel(haversine(me!.latitude, me!.longitude, a.latitude!, a.longitude!))}',
                        a.viaInternet ? 'reçu par Internet' : (a.hops == 0 ? 'reçu en direct' : 'reçu par ${a.hops} relais'),
                      ].join(' · '),
                      style: TextStyle(color: t.textSecondary),
                    ),
                    if (a.hasPosition) ...[
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: SizedBox(
                          height: 220,
                          child: FlutterMap(
                            options: MapOptions(initialCenter: LatLng(a.latitude!, a.longitude!), initialZoom: 16),
                            children: [
                              TileLayer(
                                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                userAgentPackageName: 'com.upchat.app',
                                tileProvider: NetworkTileProvider(silenceExceptions: true),
                              ),
                              MarkerLayer(markers: [
                                Marker(
                                  point: LatLng(a.latitude!, a.longitude!),
                                  width: 44,
                                  height: 44,
                                  child: const Icon(Icons.sos_rounded, color: UpTokens.danger, size: 40),
                                ),
                              ]),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (a.hasPhoto) ...[
                      const SizedBox(height: 12),
                      FutureBuilder<Uint8List?>(
                        future: phones.media(SosAlert.photoKey(a.id)),
                        builder: (context, snap) => snap.data == null
                            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
                            : GestureDetector(
                                key: const Key('alert-photo'),
                                onTap: () => showPhoto(context, snap.data!),
                                child: ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.memory(snap.data!)),
                              ),
                      ),
                    ],
                    if (a.hasVoice) ...[
                      const SizedBox(height: 12),
                      ListenableBuilder(
                        listenable: VoicePlayer.instance,
                        builder: (context, _) {
                          final playing = VoicePlayer.instance.playing == 'sos:${a.id}';
                          return FilledButton.tonalIcon(
                            key: const Key('alert-voice'),
                            onPressed: () => VoicePlayer.instance.toggle('sos:${a.id}', () => phones.media(SosAlert.voiceKey(a.id)), a.voiceMime),
                            icon: Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded),
                            label: Text(playing ? 'Arrêter' : 'Écouter l’enregistrement (${(a.voiceMs / 1000).round()} s)'),
                          );
                        },
                      ),
                    ],
                    if (!a.hasPhoto || !a.hasVoice)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          'La photo et l’enregistrement arrivent quelques secondes après l’alerte.',
                          style: TextStyle(fontSize: 13, color: t.textSecondary),
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }
}

/// Opens someone's alert (a notification, the banner).
Future<void> openAlert(NavigatorState nav, PhoneMeshController phones, String id) =>
    nav.push(MaterialPageRoute<void>(builder: (_) => AlertScreen(phones: phones, id: id)));

/// The alerts of others still on, on top of the app.
class AlertBanner extends StatelessWidget {
  const AlertBanner({super.key, required this.phones});
  final PhoneMeshController phones;

  @override
  Widget build(BuildContext context) {
    final list = phones.activeAlerts;
    if (list.isEmpty) return const SizedBox.shrink();
    final a = list.first;
    return Material(
      color: UpTokens.danger,
      child: InkWell(
        key: const Key('alert-banner'),
        onTap: () => openAlert(Navigator.of(context), phones, a.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              const Icon(Icons.sos_rounded, color: Colors.white),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${phones.aliases[a.from] ?? a.name} demande de l’aide${list.length > 1 ? ' (+${list.length - 1})' : ''} · toucher pour voir',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
