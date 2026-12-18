import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app/mesh_controller.dart';
import '../mesh/state/connection_machine.dart';
import '../phone_mesh/phone_mesh_controller.dart';

/// What the "radio connected" notification should say, or null when there
/// should be none. Pure, so it is tested without Android.
({String title, String text})? backgroundNotice({
  required bool enabled,
  required RadioConnectionState state,
  required String radioName,
  required int unread,
  int? phones,
}) {
  if (!enabled) return null;
  final unreadText = switch (unread) {
    0 => 'Aucun message non lu',
    1 => '1 message non lu',
    _ => '$unread messages non lus',
  };
  final radio = _radioNotice(state, radioName, unreadText);
  if (phones == null) return radio;
  final phonesText = switch (phones) {
    0 => 'aucun téléphone à portée',
    1 => '1 téléphone à portée',
    _ => '$phones téléphones à portée',
  };
  if (radio == null) return (title: 'Discussion avec les téléphones proches', text: '$unreadText · $phonesText');
  return (title: radio.title, text: '${radio.text} · $phonesText');
}

({String title, String text})? _radioNotice(RadioConnectionState state, String radioName, String unreadText) {
  return switch (state) {
    RadioConnectionState.ready => (title: 'Connectée à $radioName', text: unreadText),
    RadioConnectionState.connecting || RadioConnectionState.configuring => (title: 'Connexion à $radioName…', text: unreadText),
    // The client retries on its own after a lost link: stay alive meanwhile.
    RadioConnectionState.failed => (title: 'Reconnexion à $radioName…', text: 'La radio ne répond plus, nouvel essai automatique.'),
    RadioConnectionState.disconnecting || RadioConnectionState.disconnected => null,
  };
}

/// Keeps the Android foreground service in step with the connection, so the
/// app keeps receiving while it is closed. Does nothing off Android.
class BackgroundKeeper {
  BackgroundKeeper(this.mesh, {MethodChannel? platform, MethodChannel? events})
      : _platform = platform ?? const MethodChannel('upchat/platform'),
        _events = events ?? const MethodChannel('upchat/background');

  final MeshController mesh;
  final MethodChannel _platform;
  final MethodChannel _events;
  ({String title, String text})? _shown;
  bool _busy = false;
  bool _again = false;
  PhoneMeshController? _phones;

  /// The phone mesh also keeps the service while it runs.
  void attachPhones(PhoneMeshController phones) {
    _phones = phones;
    phones.addListener(() => unawaited(sync()));
    unawaited(sync());
  }

  /// The one the app runs (set in main), for the settings screen.
  static BackgroundKeeper? instance;

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Setting: on by default.
  static const settingKey = 'background_enabled';
  bool get enabled => mesh.store?.setting<bool>(settingKey) ?? true;

  Future<void> setEnabled(bool value) async {
    await mesh.store?.setSetting(settingKey, value);
    await sync();
  }

  void start() {
    if (!supported) return;
    _events.setMethodCallHandler((call) async {
      // "Déconnecter" in the notification.
      if (call.method == 'disconnect') {
        await mesh.disconnect();
        await _phones?.stop();
      }
    });
    mesh.addListener(() => unawaited(sync()));
    unawaited(sync());
  }

  String get _radioName {
    final me = mesh.client.myNode;
    if (mesh.isReady && me != null) return me.longName;
    final id = mesh.currentRadioId;
    return mesh.savedRadios.where((r) => r.id == id).firstOrNull?.title ?? 'ta radio';
  }

  /// Shows, updates or removes the notification. Calls never overlap.
  Future<void> sync() async {
    if (!supported) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        final want = backgroundNotice(
          enabled: enabled,
          state: mesh.state,
          radioName: _radioName,
          unread: mesh.totalUnread + (_phones?.unread ?? 0),
          phones: (_phones?.running ?? false) ? _phones!.peers.length : null,
        );
        if (want == _shown) continue;
        if (want == null) {
          await _platform.invokeMethod<void>('backgroundHide');
          _shown = null;
        } else {
          final ok = await _platform.invokeMethod<bool>('backgroundShow', {'title': want.title, 'text': want.text});
          // Refused while in the background: retried on the next change.
          _shown = ok == true ? want : null;
        }
      } while (_again);
    } on PlatformException {
      _shown = null;
    } on MissingPluginException {
      _shown = null;
    } finally {
      _busy = false;
    }
  }

  Future<bool> batteryUnrestricted() async {
    if (!supported) return true;
    try {
      return await _platform.invokeMethod<bool>('batteryUnrestricted') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  Future<void> askBatteryUnrestricted() async {
    if (!supported) return;
    try {
      await _platform.invokeMethod<void>('askBatteryUnrestricted');
    } on PlatformException {
      // Nothing more to offer.
    } on MissingPluginException {
      // Same.
    }
  }
}
