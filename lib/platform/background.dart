import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app/storage.dart';
import '../phone_mesh/phone_mesh_controller.dart';

/// What the "UpChat is on" notification should say, or null when there
/// should be none. Pure, so it is tested without Android.
({String title, String text})? backgroundNotice({required bool enabled, required bool running, required int phones, required int unread}) {
  if (!enabled || !running) return null;
  final unreadText = switch (unread) {
    0 => 'aucun message non lu',
    1 => '1 message non lu',
    _ => '$unread messages non lus',
  };
  final phonesText = switch (phones) {
    0 => 'Aucun téléphone à portée',
    1 => '1 téléphone à portée',
    _ => '$phones téléphones à portée',
  };
  return (title: 'UpChat est actif', text: '$phonesText · $unreadText');
}

/// Keeps the Android foreground service in step with UpChat being on, so
/// the app keeps receiving (and relaying for others) while it is closed.
/// Does nothing off Android.
class BackgroundKeeper {
  BackgroundKeeper(this.phones, {LocalStore? store, MethodChannel? platform, MethodChannel? events})
      : _store = store,
        _platform = platform ?? const MethodChannel('upchat/platform'),
        _events = events ?? const MethodChannel('upchat/background');

  final PhoneMeshController phones;
  final LocalStore? _store;
  final MethodChannel _platform;
  final MethodChannel _events;
  ({String title, String text})? _shown;
  bool _busy = false;
  bool _again = false;

  /// The one the app runs (set in main), for the settings screen.
  static BackgroundKeeper? instance;

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Setting: on by default.
  static const settingKey = 'background_enabled';
  bool get enabled => _store?.setting<bool>(settingKey) ?? true;

  Future<void> setEnabled(bool value) async {
    await _store?.setSetting(settingKey, value);
    await sync();
  }

  void start() {
    if (!supported) return;
    _events.setMethodCallHandler((call) async {
      // "Désactiver" in the notification.
      if (call.method == 'disconnect') await phones.stop();
    });
    phones.addListener(() => unawaited(sync()));
    unawaited(sync());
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
        final want = backgroundNotice(enabled: enabled, running: phones.running, phones: phones.peers.length, unread: phones.unread);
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
