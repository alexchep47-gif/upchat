import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'theme.dart';

/// The phone's position, only if already allowed: no question is asked
/// in the middle of an emergency. Null when unknown within a few seconds.
Future<(double, double)?> _phonePosition() async {
  try {
    if (!await Permission.locationWhenInUse.isGranted) return null;
    final p = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 8)),
    ).catchError((Object _) async => (await Geolocator.getLastKnownPosition())!);
    return (p.latitude, p.longitude);
  } catch (_) {
    return null;
  }
}

/// Asks for confirmation, then sends an SOS to conversation [key].
Future<void> confirmAndSendSos(BuildContext context, String key) async {
  final mesh = context.read<MeshController>();
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.sos_rounded, color: UpTokens.danger, size: 40),
      title: const Text('Envoyer un SOS ?'),
      content: Text(
        'Un appel à l’aide part dans « ${mesh.conversationTitle(key)} », avec ta position si elle est connue. '
        'Les téléphones UpChat qui le reçoivent sonnent même en sourdine, '
        'et les radios réglées pour les alertes font retentir leur buzzer.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
        FilledButton(
          key: const Key('sos-confirm'),
          style: FilledButton.styleFrom(backgroundColor: UpTokens.danger),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Envoyer le SOS'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  final pos = await _phonePosition();
  try {
    await mesh.sendSos(key, lat: pos?.$1, lon: pos?.$2);
    messenger.showSnackBar(const SnackBar(content: Text('SOS envoyé.')));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('SOS non envoyé : $e')));
  }
}

String _every(int minutes) => minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h';

String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// One line describing the automatic check-in state.
String checkInSummary(MeshController mesh) {
  final key = mesh.checkInConversation;
  if (key == null) return 'Désactivé';
  final next = mesh.nextCheckIn;
  return 'Toutes les ${_every(mesh.checkInMinutes)} dans « ${mesh.conversationTitle(key)} »'
      '${next == null ? '' : ' · prochain à ${_clock(next)}'}';
}

/// Lets the user pick how often an "I'm fine" message goes to [key].
Future<void> showCheckInPicker(BuildContext context, String key) {
  final mesh = context.read<MeshController>();
  final t = UpTokens.of(context);
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: ListenableBuilder(
          listenable: mesh,
          builder: (c, _) {
            final here = mesh.checkInConversation == key;
            Widget choice(int minutes, String label) {
              final selected = minutes == 0 ? mesh.checkInConversation == null : here && mesh.checkInMinutes == minutes;
              return InsetRow(
                key: Key('checkin-$minutes'),
                icon: minutes == 0 ? Icons.block_rounded : Icons.schedule_rounded,
                iconColor: minutes == 0 ? const Color(0xFF8E8E93) : const Color(0xFF34C759),
                title: label,
                chevron: false,
                trailing: selected ? const Icon(Icons.check_rounded, color: UpTokens.accent) : null,
                onTap: () {
                  Navigator.pop(c);
                  mesh.setCheckIn(key, minutes);
                },
              );
            }

            return Glass(
              key: const Key('checkin-sheet'),
              radius: 20,
              tint: t.surfaceElevated.withValues(alpha: 0.96),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Text(
                        'Check-in automatique',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        'UpChat envoie « va bien » avec la position de ta radio à intervalle régulier, '
                        'tant que l’app tourne et que la radio est connectée. Si tes proches ne reçoivent plus rien, '
                        'ils savent qu’il faut s’inquiéter.',
                        style: TextStyle(color: t.textSecondary, fontSize: 14),
                      ),
                    ),
                    for (final m in MeshController.checkInChoices) choice(m, 'Toutes les ${_every(m)}'),
                    choice(0, 'Désactivé'),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
