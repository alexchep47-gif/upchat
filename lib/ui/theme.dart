import 'package:flutter/material.dart';

/// UpChat visual identity: 60 % neutral surfaces, 30 % deep navy, 10 %
/// signal blue reserved for the main action and live states.
class UpTheme {
  static const navy = Color(0xFF0B1F33);
  static const signal = Color(0xFF2AABEE);
  static const ok = Color(0xFF2E9E5B);
  static const warn = Color(0xFFE0A100);
  static const danger = Color(0xFFD64545);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final dark = b == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: signal,
      brightness: b,
      primary: dark ? signal : const Color(0xFF0C6FA8),
      surface: dark ? const Color(0xFF0E1620) : const Color(0xFFF6F8FA),
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: dark ? const Color(0xFF0E1620) : navy,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
      ),
      navigationBarTheme: NavigationBarThemeData(
        indicatorColor: signal.withValues(alpha: 0.22),
        labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      ),
      listTileTheme: const ListTileThemeData(minVerticalPadding: 10),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(48, 48), shape: const StadiumBorder()),
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}
