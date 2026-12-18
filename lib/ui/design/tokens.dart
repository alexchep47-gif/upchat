import 'package:flutter/material.dart';

import '../../app/storage.dart';

/// UpChat design tokens (docs/skills/upchat-telegram-design). Blue signature
/// #2AABEE, never green; light, dark and OLED.
class UpTokens extends ThemeExtension<UpTokens> {
  const UpTokens({
    required this.dark,
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.glass,
    required this.text,
    required this.textSecondary,
    required this.separator,
    required this.bubbleMine,
    required this.bubbleMineText,
    required this.bubbleOther,
    required this.bubbleOtherText,
    required this.wallpaper,
  });

  static const accent = Color(0xFF2AABEE);
  static const accentDark = Color(0xFF229ED9);
  static const accentDeep = Color(0xFF1071CC);
  static const indigo = Color(0xFF17155F);
  static const warn = Color(0xFFF0A020);
  static const danger = Color(0xFFE5484D);

  /// Spring-like curve used for UI motion (fast start, soft landing).
  static const ease = Cubic(0.2, 0.9, 0.25, 1);
  static const fast = Duration(milliseconds: 180);
  static const medium = Duration(milliseconds: 260);

  /// Blur on glass surfaces. Off = opaque surfaces (cheaper, more legible).
  static final ValueNotifier<bool> blurEnabled = ValueNotifier(LocalStore.instance.setting<bool>('glass_blur') ?? true);

  static Future<void> setBlur(bool on) async {
    blurEnabled.value = on;
    await LocalStore.instance.setSetting('glass_blur', on);
  }

  /// Pure black backgrounds in dark mode (OLED screens).
  static final ValueNotifier<bool> oled = ValueNotifier(LocalStore.instance.setting<bool>('oled') ?? false);

  /// Red night vision: everything drawn in shades of red on black, so the
  /// eyes stay used to the dark (astronomy, night walks, boats).
  static final ValueNotifier<bool> nightRed = ValueNotifier(LocalStore.instance.setting<bool>('night_red') ?? false);

  static Future<void> setNightRed(bool on) async {
    nightRed.value = on;
    await LocalStore.instance.setSetting('night_red', on);
  }

  /// Keeps the brightness of each pixel and turns it to red.
  static const nightRedFilter = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 0, 0,
    0, 0, 0, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  /// Node list with one short line per node, to see many at once.
  static final ValueNotifier<bool> compactList = ValueNotifier(LocalStore.instance.setting<bool>('compact_list') ?? false);

  static Future<void> setCompactList(bool on) async {
    compactList.value = on;
    await LocalStore.instance.setSetting('compact_list', on);
  }

  static Future<void> setOled(bool on) async {
    oled.value = on;
    await LocalStore.instance.setSetting('oled', on);
  }

  final bool dark;
  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color glass;
  final Color text;
  final Color textSecondary;
  final Color separator;
  final Color bubbleMine;
  final Color bubbleMineText;
  final Color bubbleOther;
  final Color bubbleOtherText;

  /// Two colours of the chat wallpaper gradient.
  final List<Color> wallpaper;

  static const light = UpTokens(
    dark: false,
    background: Color(0xFFF2F2F7),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFFFFFF),
    glass: Color(0xCCFFFFFF),
    text: Color(0xFF0B0F14),
    textSecondary: Color(0xFF6D7885),
    separator: Color(0x1F3C3C43),
    bubbleMine: Color(0xFFDFF3FF),
    bubbleMineText: Color(0xFF0B0F14),
    bubbleOther: Color(0xFFFFFFFF),
    bubbleOtherText: Color(0xFF0B0F14),
    wallpaper: [Color(0xFFBFE3F5), Color(0xFFD9D5F5)],
  );

  static const darkTokens = UpTokens(
    dark: true,
    background: Color(0xFF0E1621),
    surface: Color(0xFF17212B),
    surfaceElevated: Color(0xFF232E3C),
    glass: Color(0x9917212B),
    text: Color(0xFFF5F7FA),
    textSecondary: Color(0xFF8A9AAB),
    separator: Color(0x26FFFFFF),
    bubbleMine: Color(0xFF2B5278),
    bubbleMineText: Color(0xFFFFFFFF),
    bubbleOther: Color(0xFF182533),
    bubbleOtherText: Color(0xFFF5F7FA),
    wallpaper: [Color(0xFF0F2236), Color(0xFF16153F)],
  );

  static const oledTokens = UpTokens(
    dark: true,
    background: Color(0xFF000000),
    surface: Color(0xFF0C0F14),
    surfaceElevated: Color(0xFF161B22),
    glass: Color(0xA00C0F14),
    text: Color(0xFFF5F7FA),
    textSecondary: Color(0xFF8A9AAB),
    separator: Color(0x22FFFFFF),
    bubbleMine: Color(0xFF234466),
    bubbleMineText: Color(0xFFFFFFFF),
    bubbleOther: Color(0xFF12181F),
    bubbleOtherText: Color(0xFFF5F7FA),
    wallpaper: [Color(0xFF000000), Color(0xFF070B1A)],
  );

  static UpTokens of(BuildContext context) => Theme.of(context).extension<UpTokens>() ?? light;

  @override
  UpTokens copyWith() => this;

  @override
  UpTokens lerp(UpTokens? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return UpTokens(
      dark: t < 0.5 ? dark : other.dark,
      background: c(background, other.background),
      surface: c(surface, other.surface),
      surfaceElevated: c(surfaceElevated, other.surfaceElevated),
      glass: c(glass, other.glass),
      text: c(text, other.text),
      textSecondary: c(textSecondary, other.textSecondary),
      separator: c(separator, other.separator),
      bubbleMine: c(bubbleMine, other.bubbleMine),
      bubbleMineText: c(bubbleMineText, other.bubbleMineText),
      bubbleOther: c(bubbleOther, other.bubbleOther),
      bubbleOtherText: c(bubbleOtherText, other.bubbleOtherText),
      wallpaper: [c(wallpaper[0], other.wallpaper[0]), c(wallpaper[1], other.wallpaper[1])],
    );
  }
}
