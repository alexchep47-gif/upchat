import 'package:flutter/material.dart';

import 'tokens.dart';

/// A chat background: a gradient for each appearance, with or without the
/// faint radio pattern.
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
