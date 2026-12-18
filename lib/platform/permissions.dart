import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

/// Permissions are asked one at a time, when the user taps the action that
/// needs them, with the reason in one sentence and another way forward if
/// they say no.
class Permissions {
  /// Bluetooth scan + connect (Android 12+), or location on Android ≤ 11
  /// where the system requires it to find Bluetooth devices.
  ///
  /// With [phones], also to be found by other phones (phone-to-phone chat).
  static Future<bool> bluetooth(BuildContext context, {bool phones = false}) async {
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
      title: phones ? 'Discuter avec les téléphones proches' : 'Trouver ta radio en Bluetooth',
      reason: legacy
          ? 'Android demande la localisation pour trouver les appareils Bluetooth proches. UpChat ne l’enregistre pas.'
          : phones
              ? 'UpChat utilise le Bluetooth pour trouver les téléphones proches et se faire trouver par eux.'
              : 'UpChat a besoin du Bluetooth pour trouver ta radio et lui parler.',
      alternative: phones
          ? 'Sans Bluetooth, tu peux discuter à travers une radio.'
          : 'Sans Bluetooth, tu peux relier une radio par Wi‑Fi.',
    );
    if (!go) return false;
    final result = await perms.request();
    if (result.values.every((s) => s.isGranted)) {
      if (!context.mounted) return false;
      return _ready(context, legacy);
    }
    if (context.mounted && result.values.any((s) => s.isPermanentlyDenied)) {
      await _blocked(context, 'Bluetooth', 'Sans Bluetooth, utilise l’onglet Wi‑Fi pour te connecter.');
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

  static Future<bool> camera(BuildContext context) async {
    if (await Permission.camera.isGranted) return true;
    if (!context.mounted) return false;
    final go = await _explain(
      context,
      icon: Icons.qr_code_scanner,
      title: 'Scanner un QR code',
      reason: 'La caméra sert uniquement à lire le QR code d’un canal.',
      alternative: 'Sans caméra, colle le lien du canal à la place.',
    );
    if (!go) return false;
    final s = await Permission.camera.request();
    if (s.isPermanentlyDenied && context.mounted) {
      await _blocked(context, 'Caméra', 'Sans caméra, colle le lien du canal à la place.');
    }
    return s.isGranted;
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
      alternative: 'Tu peux aussi relier une radio par Wi‑Fi.',
    );
    if (open) await Geolocator.openLocationSettings();
    return await Permission.locationWhenInUse.serviceStatus.isEnabled;
  }

  static Future<bool> _adapterOn(BuildContext context) async {
    final state = await FlutterBluePlus.adapterState.first;
    if (state == BluetoothAdapterState.on) return true;
    try {
      await FlutterBluePlus.turnOn();
      final on = await FlutterBluePlus.adapterState
          .firstWhere((s) => s == BluetoothAdapterState.on)
          .timeout(const Duration(seconds: 15));
      return on == BluetoothAdapterState.on;
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Active le Bluetooth pour chercher ta radio.')),
        );
      }
      return false;
    }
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
