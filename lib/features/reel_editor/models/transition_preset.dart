import 'package:flutter/material.dart';

/// Ready-made transition presets for any Reel Editor object (text, sticker,
/// image overlay, or video clip).
@immutable
class ReelTransitionPreset {
  final String id;
  final String name;
  final IconData icon;
  final Color accent;
  final int defaultDurationMs;

  const ReelTransitionPreset({
    required this.id,
    required this.name,
    required this.icon,
    required this.accent,
    this.defaultDurationMs = 600,
  });

  static const List<ReelTransitionPreset> all = [
    ReelTransitionPreset(
      id: 'none',
      name: 'None',
      icon: Icons.block_rounded,
      accent: Colors.white54,
      defaultDurationMs: 0,
    ),
    ReelTransitionPreset(
      id: 'fade',
      name: 'Fade',
      icon: Icons.gradient_rounded,
      accent: Color(0xFF5B8CFF),
      defaultDurationMs: 600,
    ),
    ReelTransitionPreset(
      id: 'slide_left',
      name: 'Slide L',
      icon: Icons.arrow_back_rounded,
      accent: Color(0xFF06B6D4),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'slide_right',
      name: 'Slide R',
      icon: Icons.arrow_forward_rounded,
      accent: Color(0xFF06B6D4),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'slide_up',
      name: 'Slide Up',
      icon: Icons.arrow_upward_rounded,
      accent: Color(0xFF10B981),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'slide_down',
      name: 'Slide Dn',
      icon: Icons.arrow_downward_rounded,
      accent: Color(0xFF10B981),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'zoom_in',
      name: 'Zoom In',
      icon: Icons.zoom_in_rounded,
      accent: Color(0xFF8B5CF6),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'zoom_out',
      name: 'Zoom Out',
      icon: Icons.zoom_out_rounded,
      accent: Color(0xFF8B5CF6),
      defaultDurationMs: 550,
    ),
    ReelTransitionPreset(
      id: 'pop',
      name: 'Pop',
      icon: Icons.auto_awesome_rounded,
      accent: Color(0xFFF59E0B),
      defaultDurationMs: 500,
    ),
    ReelTransitionPreset(
      id: 'spin',
      name: 'Spin',
      icon: Icons.rotate_right_rounded,
      accent: Color(0xFFEC4899),
      defaultDurationMs: 700,
    ),
  ];

  static ReelTransitionPreset byId(String id) {
    for (final p in all) {
      if (p.id == id) return p;
    }
    return all.first;
  }
}
