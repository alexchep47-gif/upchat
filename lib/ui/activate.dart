import 'package:flutter/material.dart';

import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/permissions.dart';

/// Switches UpChat on: asks for Bluetooth when it is used (Wi‑Fi works
/// even if the user says no), then starts.
Future<void> activatePhones(BuildContext context, PhoneMeshController p) async {
  if (p.useBluetooth && PhoneMeshController.hasBluetooth) {
    final ok = await Permissions.bluetooth(context);
    if (!ok && !p.useWifi) return;
  }
  await p.start();
}
