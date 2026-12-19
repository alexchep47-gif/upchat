import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/storage.dart';

import 'tokens.dart';

/// A chat background: a gradient for each appearance, with or without the
/// faint wave pattern.
class ChatBackground {
  const ChatBackground(this.name, {this.light, this.dark, this.pattern = true});
  final String name;

  /// Null means the theme's own wallpaper colours.
  final List<Color>? light;
  final List<Color>? dark;
  final bool pattern;

  List<Color> colors(UpTokens t) {
    if (UpTokens.oled.value && t.dark && dark != null) return [Colors.black, dark!.last];
    return (t.dark ? dark : light) ?? t.wallpaper;
  }
}

const chatBackgrounds = <ChatBackground>[
  ChatBackground('Ondes'),
  ChatBackground(
    'Aurore',
    light: [Color(0xFFCBE6F6), Color(0xFFE6D8F4), Color(0xFFF6E2D4)],
    dark: [Color(0xFF13263A), Color(0xFF231A3B), Color(0xFF2B1F2C)],
  ),
  ChatBackground('Océan', light: [Color(0xFFB9E0F3), Color(0xFF8FC6E6)], dark: [Color(0xFF0A2233), Color(0xFF0C3652)]),
  ChatBackground('Sable', light: [Color(0xFFF4E8D4), Color(0xFFE7D4B5)], dark: [Color(0xFF2A241C), Color(0xFF1C1813)]),
  ChatBackground('Forêt de nuit', light: [Color(0xFFD5E4EE), Color(0xFFB9CCDB)], dark: [Color(0xFF101A24), Color(0xFF1A2A3A)]),
  ChatBackground('Uni', light: [Color(0xFFE7ECF1), Color(0xFFE7ECF1)], dark: [Color(0xFF0E1621), Color(0xFF0E1621)], pattern: false),
];

/// The background chosen for the conversations: an index into
/// [chatBackgrounds], or [photoWallpaper] for the user's own picture.
final ValueNotifier<int> chatWallpaper = ValueNotifier(LocalStore.instance.setting<int>('wallpaper') ?? 0);

/// The user's own picture as background (JPEG), when chosen.
final ValueNotifier<Uint8List?> chatWallpaperPhoto = ValueNotifier(null);

const photoWallpaper = -1;
const _photoKey = 'wallpaper:photo';

/// Loads the user's picture, once at start.
Future<void> loadWallpaper() async {
  if (chatWallpaper.value == photoWallpaper) {
    chatWallpaperPhoto.value = await LocalStore.instance.get(_photoKey);
    if (chatWallpaperPhoto.value == null) chatWallpaper.value = 0;
  }
}

Future<void> setChatWallpaper(int index, {Uint8List? photo}) async {
  if (photo != null) {
    await LocalStore.instance.put(_photoKey, photo);
    chatWallpaperPhoto.value = photo;
  }
  chatWallpaper.value = index;
  await LocalStore.instance.setSetting('wallpaper', index);
}

/// Chat background: a soft gradient with a faint pattern of linked phones,
/// or the user's own picture.
class ChatWallpaper extends StatelessWidget {
  const ChatWallpaper({super.key, this.style});

  /// A given style (previews); null follows the user's choice.
  final ChatBackground? style;

  @override
  Widget build(BuildContext context) {
    if (style != null) return _Gradient(style: style!);
    return ListenableBuilder(
      listenable: Listenable.merge([chatWallpaper, chatWallpaperPhoto]),
      builder: (context, _) {
        final i = chatWallpaper.value;
        final photo = chatWallpaperPhoto.value;
        if (i == photoWallpaper && photo != null) {
          final t = UpTokens.of(context);
          return Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(photo, fit: BoxFit.cover, gaplessPlayback: true),
              // Keeps the bubbles readable.
              ColoredBox(color: (t.dark ? Colors.black : Colors.white).withValues(alpha: t.dark ? 0.35 : 0.15)),
            ],
          );
        }
        return _Gradient(style: chatBackgrounds[i.clamp(0, chatBackgrounds.length - 1)]);
      },
    );
  }
}

class _Gradient extends StatelessWidget {
  const _Gradient({required this.style});
  final ChatBackground style;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: style.colors(t)),
        ),
        child: style.pattern ? CustomPaint(painter: _PatternPainter(dark: t.dark), size: Size.infinite) : const SizedBox.expand(),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = (dark ? Colors.white : const Color(0xFF1B4F7A)).withValues(alpha: dark ? 0.045 : 0.07)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final dot = Paint()..color = ink.color;
    const cell = 96.0;
    final rnd = math.Random(7);
    for (var y = -cell / 2; y < size.height + cell; y += cell) {
      for (var x = -cell / 2; x < size.width + cell; x += cell) {
        final cx = x + rnd.nextDouble() * 40;
        final cy = y + rnd.nextDouble() * 40;
        switch (rnd.nextInt(3)) {
          case 0: // a phone
            canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(cx, cy, 11, 19), const Radius.circular(3)), ink);
            canvas.drawCircle(Offset(cx + 5.5, cy + 15.5), 1.2, dot);
          case 1: // three linked phones
            final a = Offset(cx, cy);
            final b = Offset(cx + 16, cy + 6);
            final c = Offset(cx + 6, cy + 18);
            canvas
              ..drawLine(a, b, ink)
              ..drawLine(b, c, ink)
              ..drawLine(c, a, ink);
            for (final p in [a, b, c]) {
              canvas.drawCircle(p, 2.4, dot);
            }
          default: // a speech bubble
            canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(cx, cy, 18, 11), const Radius.circular(5)), ink);
            canvas.drawLine(Offset(cx + 4, cy + 11), Offset(cx + 2, cy + 15), ink);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.dark != dark;
}
