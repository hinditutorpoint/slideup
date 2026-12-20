import 'package:flutter/foundation.dart';

/// Ready-made text design presets for the Reel Editor.
@immutable
class ReelTextPreset {
  final String id;
  final String name;
  final double fontSize;
  final String fontFamily;
  final int color;
  final int bgColor;
  final bool bold;
  final bool italic;
  final double letterSpacing;

  const ReelTextPreset({
    required this.id,
    required this.name,
    this.fontSize = 26,
    this.fontFamily = 'Roboto',
    this.color = 0xFFFFFFFF,
    this.bgColor = 0x00000000,
    this.bold = true,
    this.italic = false,
    this.letterSpacing = 0,
  });

  static const List<ReelTextPreset> all = [
    ReelTextPreset(
      id: 'classic',
      name: 'Classic',
      fontSize: 26,
      color: 0xFFFFFFFF,
      bgColor: 0x00000000,
      bold: true,
    ),
    ReelTextPreset(
      id: 'dark_box',
      name: 'Dark Pill',
      fontSize: 24,
      color: 0xFFFFFFFF,
      bgColor: 0xCC000000,
      bold: true,
    ),
    ReelTextPreset(
      id: 'highlight',
      name: 'Highlight',
      fontSize: 24,
      color: 0xFF111111,
      bgColor: 0xFFFFEB3B,
      bold: true,
    ),
    ReelTextPreset(
      id: 'accent_blue',
      name: 'Studio',
      fontSize: 24,
      color: 0xFFFFFFFF,
      bgColor: 0xFF5B8CFF,
      bold: true,
      letterSpacing: 0.4,
    ),
    ReelTextPreset(
      id: 'neon_pink',
      name: 'Neon Pink',
      fontSize: 28,
      color: 0xFFFF4081,
      bgColor: 0x991A0010,
      bold: true,
      letterSpacing: 0.8,
    ),
    ReelTextPreset(
      id: 'cyber_cyan',
      name: 'Cyber',
      fontSize: 26,
      color: 0xFF00E5FF,
      bgColor: 0xB300141A,
      bold: true,
      letterSpacing: 1.6,
    ),
    ReelTextPreset(
      id: 'fire',
      name: 'Fire',
      fontSize: 28,
      color: 0xFFFF9100,
      bgColor: 0xB32B0A00,
      bold: true,
      letterSpacing: 0.5,
    ),
    ReelTextPreset(
      id: 'retro',
      name: 'Retro',
      fontSize: 24,
      color: 0xFFFFF3E0,
      bgColor: 0xCC6D1B1B,
      bold: true,
      italic: true,
      letterSpacing: 0.6,
    ),
    ReelTextPreset(
      id: 'emerald',
      name: 'Emerald',
      fontSize: 24,
      color: 0xFFE8FFF4,
      bgColor: 0xCC065F46,
      bold: true,
    ),
    ReelTextPreset(
      id: 'cinema',
      name: 'Cinema',
      fontSize: 24,
      color: 0xFFFFD54F,
      bgColor: 0x00000000,
      bold: true,
      letterSpacing: 2.2,
    ),
  ];
}
