import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

/// Permissions are asked one at a time, when the user taps the action that
/// needs them, with the reason in one sentence and another way forward if
/// they say no.
class Permissions {
  /// Bluetooth scan, connect and advertise (Android 12+), or location on
  /// Android ≤ 11 where the system requires it to find Bluetooth devices:
  /// to find the phones around and be found by them.
  static Future<bool> bluetooth(BuildContext context, {bool phones = true}) async {
    if (kIsWeb || !Platform.isAndroid) return true;
    final perms = <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      if (phones) Permission.bluetoothAdvertise,
    ];
    final legacy = await _isLegacyBluetooth();
    if (legacy) {
      perms
        ..clear()
        ..add(Permission.locationWhenInUse);
    }

    final statuses = await Future.wait(perms.map((p) => p.status));
    if (!context.mounted) return false;
    if (statuses.every((s) => s.isGranted)) return _ready(context, legacy);
    final go = await _explain(
      context,
      icon: Icons.bluetooth_searching,
      title: 'Discuter avec les téléphones proches',
      reason: legacy
          ? 'Android demande la localisation pour trouver les appareils Bluetooth proches. UpChat ne l’enregistre pas.'
          : 'UpChat utilise le Bluetooth pour trouver les téléphones proches et se faire trouver par eux.',
      alternative: 'Sans Bluetooth, UpChat marche quand même avec les téléphones sur le même Wi‑Fi ou le même point d’accès.',
    );
    if (!go) return false;
    final result = await perms.request();
    if (result.values.every((s) => s.isGranted)) {
      if (!context.mounted) return false;
      return _ready(context, legacy);
    }
    if (context.mounted && result.values.any((s) => s.isPermanentlyDenied)) {
      await _blocked(context, 'Bluetooth', 'Sans Bluetooth, UpChat marche avec les téléphones sur le même Wi‑Fi ou point d’accès.');
    }
    return false;
  }

  /// True if Bluetooth permissions are already granted (no prompt).
  static Future<bool> bluetoothAlreadyGranted() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    if (await _isLegacyBluetooth()) return Permission.locationWhenInUse.isGranted;
    return await Permission.bluetoothConnect.isGranted;
  }

  /// True if the phone-to-phone permissions are already granted (no prompt).
  static Future<bool> phonesAlreadyGranted() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (await _isLegacyBluetooth()) return Permission.locationWhenInUse.isGranted;
    return await Permission.bluetoothConnect.isGranted &&
        await Permission.bluetoothScan.isGranted &&
        await Permission.bluetoothAdvertise.isGranted;
  }

  static Future<bool> location(BuildContext context, {required String reason, required String alternative}) async {
    if (await Permission.locationWhenInUse.isGranted) return true;
    if (!context.mounted) return false;
    final go = await _explain(context, icon: Icons.my_location, title: 'Utiliser ta position', reason: reason, alternative: alternative);
    if (!go) return false;
    final s = await Permission.locationWhenInUse.request();
    if (s.isPermanentlyDenied && context.mounted) await _blocked(context, 'Position', alternative);
    return s.isGranted;
  }

  /// The microphone, for voice messages: asked the first time one is
  /// recorded.
  static Future<bool> microphone(BuildContext context) async {
    if (kIsWeb) return true;
    if (await Permission.microphone.isGranted) return true;
    if (!context.mounted) return false;
    final go = await _explain(
      context,
      icon: Icons.mic_rounded,
      title: 'Envoyer des messages vocaux',
      reason: 'Le micro sert seulement pendant que tu enregistres un message vocal.',
      alternative: 'Sans micro, tu peux toujours écrire.',
    );
    if (!go) return false;
    final s = await Permission.microphone.request();
    if (s.isPermanentlyDenied && context.mounted) await _blocked(context, 'Micro', 'Sans micro, tu peux toujours écrire.');
    return s.isGranted;
  }

  /// What the SOS uses: camera (one photo), micro (10 s), position, SMS
  /// (when nobody is in reach). Asked together, with Android's own dialogs
  /// (no explanation first: it may be an emergency). Returns what is
  /// granted.
  static Future<Set<String>> sos() async {
    if (kIsWeb) return const {};
    final want = {
      'camera': Permission.camera,
      'micro': Permission.microphone,
      'position': Permission.locationWhenInUse,
      'sms': Permission.sms,
    };
    final missing = [for (final p in want.values) if (!await p.isGranted) p];
    if (missing.isNotEmpty) {
      try {
        await missing.request();
      } catch (_) {}
    }
    return {for (final e in want.entries) if (await e.value.isGranted) e.key};
  }

  /// The camera, for a video call (Android's own dialog).
  static Future<bool> camera() async {
    if (kIsWeb) return true;
    if (await Permission.camera.isGranted) return true;
    return (await Permission.camera.request()).isGranted;
  }

  static const _platform = MethodChannel('upchat/platform');
  static int? _sdk;

  /// Android before 12 (API 31) has no dedicated Bluetooth permissions and
  /// requires location to scan.
  static Future<bool> _isLegacyBluetooth() async {
    _sdk ??= await _platform.invokeMethod<int>('sdkInt').catchError((_) => 31) ?? 31;
    return _sdk! < 31;
  }

  /// Bluetooth on, and on Android ≤ 11 the location switch on too: without
  /// it the system silently returns no Bluetooth device at all.
  static Future<bool> _ready(BuildContext context, bool legacy) async {
    if (!await _adapterOn(context)) return false;
    if (!legacy) return true;
    if (await Permission.locationWhenInUse.serviceStatus.isEnabled) return true;
    if (!context.mounted) return false;
    final open = await _explain(
      context,
      icon: Icons.location_off_outlined,
      title: 'Active la localisation',
      reason: 'Sur cette version d’Android, la recherche Bluetooth ne trouve aucun appareil tant que la '
          'localisation du téléphone est coupée. UpChat n’enregistre pas ta position.',
      alternative: 'Sans cela, UpChat marche avec les téléphones sur le même Wi‑Fi ou point d’accès.',
    );
    if (open) await Geolocator.openLocationSettings();
    return await Permission.locationWhenInUse.serviceStatus.isEnabled;
  }

  static Future<bool> _adapterOn(BuildContext context) async {
    if (await _platform.invokeMethod<bool>('bluetoothOn').catchError((_) => true) ?? true) return true;
    await _platform.invokeMethod<void>('askBluetoothOn').catchError((_) {});
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await _platform.invokeMethod<bool>('bluetoothOn').catchError((_) => true) ?? true) return true;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bluetooth coupé : seuls les téléphones sur le même Wi‑Fi te verront.')),
      );
    }
    return false;
  }

  static Future<bool> _explain(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String reason,
    required String alternative,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(icon),
        title: Text(title),
        content: Text('$reason\n\n$alternative'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Plus tard')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continuer')),
        ],
      ),
    );
    return ok ?? false;
  }

  static Future<void> _blocked(BuildContext context, String what, String alternative) => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('$what désactivé'),
          content: Text('$alternative\n\nTu pourras l’activer plus tard dans Réglages Android → Applications → UpChat → Autorisations.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Compris')),
            TextButton(
              onPressed: () {
                Navigator.pop(c);
                openAppSettings();
              },
              child: const Text('Ouvrir les réglages'),
            ),
          ],
        ),
      );
}
