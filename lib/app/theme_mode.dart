import 'package:flutter/material.dart';

import 'storage.dart';

/// App theme choice, persisted in settings.
final ValueNotifier<ThemeMode> themeMode = ValueNotifier(
  ThemeMode.values.firstWhere(
    (m) => m.name == LocalStore.instance.setting<String>('theme'),
    orElse: () => ThemeMode.system,
  ),
);

Future<void> setThemeMode(ThemeMode m) async {
  themeMode.value = m;
  await LocalStore.instance.setSetting('theme', m.name);
}
