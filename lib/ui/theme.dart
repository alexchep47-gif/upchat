import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'design/tokens.dart';

export 'design/tokens.dart';

/// UpChat visual identity: calm, content first, one blue signature
/// (#2AABEE), iOS-like structure (inset grouped lists, large titles,
/// slide-in pages with edge swipe back) on top of Material widgets.
class UpTheme {
  static const signal = UpTokens.accent;
  static const warn = UpTokens.warn;
  static const danger = UpTokens.danger;

  static ThemeData light() => _build(UpTokens.light);
  static ThemeData dark({bool oled = false}) => _build(oled ? UpTokens.oledTokens : UpTokens.darkTokens);

  static ThemeData _build(UpTokens t) {
    final b = t.dark ? Brightness.dark : Brightness.light;
    final scheme = ColorScheme.fromSeed(seedColor: UpTokens.accent, brightness: b).copyWith(
      primary: t.dark ? UpTokens.accent : UpTokens.accentDeep,
      onPrimary: Colors.white,
      secondary: UpTokens.accent,
      surface: t.surface,
      onSurface: t.text,
      onSurfaceVariant: t.textSecondary,
      surfaceContainerHighest: t.surfaceElevated,
      surfaceContainerHigh: t.surfaceElevated,
      surfaceContainer: t.surface,
      surfaceContainerLow: t.surface,
      outlineVariant: t.separator,
      error: UpTokens.danger,
    );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: b, fontFamily: 'Roboto');
    final text = base.textTheme.apply(bodyColor: t.text, displayColor: t.text).copyWith(
          // HIG scale: large title 34, title 20–22, body 17, caption 13.
          headlineLarge: const TextStyle(fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.6),
          titleLarge: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -0.3),
          titleMedium: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: -0.2),
          bodyLarge: const TextStyle(fontSize: 17, letterSpacing: -0.2),
          bodyMedium: const TextStyle(fontSize: 15, letterSpacing: -0.1),
          labelSmall: const TextStyle(fontSize: 12),
        );
    return base.copyWith(
      extensions: [t],
      scaffoldBackgroundColor: t.background,
      canvasColor: t.background,
      textTheme: text.apply(bodyColor: t.text, displayColor: t.text),
      splashFactory: NoSplash.splashFactory,
      highlightColor: t.text.withValues(alpha: 0.06),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
      }),
      appBarTheme: AppBarTheme(
        backgroundColor: t.background,
        surfaceTintColor: Colors.transparent,
        foregroundColor: t.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text, letterSpacing: -0.2),
        iconTheme: IconThemeData(color: scheme.primary),
        actionsIconTheme: IconThemeData(color: scheme.primary),
      ),
      cardTheme: CardThemeData(
        color: t.surface,
        elevation: 0,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 10,
        iconColor: scheme.primary,
        textColor: t.text,
        subtitleTextStyle: TextStyle(color: t.textSecondary, fontSize: 14),
        titleTextStyle: TextStyle(color: t.text, fontSize: 17, letterSpacing: -0.2),
      ),
      dividerTheme: DividerThemeData(color: t.separator, thickness: 0.5, space: 0.5),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.dark ? t.surfaceElevated : const Color(0x14767680),
        hintStyle: TextStyle(color: t.textSecondary),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: UpTokens.accent,
          foregroundColor: Colors.white,
          minimumSize: const Size(48, 50),
          textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 17, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.primary,
          minimumSize: const Size(48, 50),
          side: BorderSide(color: scheme.primary.withValues(alpha: 0.4)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: scheme.primary, minimumSize: const Size(44, 44)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: t.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: t.surfaceElevated,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: t.dark ? const Color(0xFF2A3644) : const Color(0xFF1C242E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? UpTokens.accent : null),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: UpTokens.accent),
      cupertinoOverrideTheme: CupertinoThemeData(primaryColor: UpTokens.accent, brightness: b),
    );
  }
}
