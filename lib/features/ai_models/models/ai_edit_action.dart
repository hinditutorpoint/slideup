import 'package:flutter/foundation.dart';

/// Whitelisted tool identifiers matching SlideUp's Reel Editor capabilities.
enum AiEditTool {
  setCanvas,
  setFilter,
  removeSilence,
  removeNoise,
  enhanceVoice,
  generateCaptions,
  generateVoiceover,
  addText,
  setSpeed,
  trimClip,
  splitAt,
  muteOriginal,
  detectSounds,
  exportVideo,
}

extension AiEditToolX on AiEditTool {
  String get wireName => switch (this) {
        AiEditTool.setCanvas => 'set_canvas',
        AiEditTool.setFilter => 'set_filter',
        AiEditTool.removeSilence => 'remove_silence',
        AiEditTool.removeNoise => 'remove_noise',
        AiEditTool.enhanceVoice => 'enhance_voice',
        AiEditTool.generateCaptions => 'generate_captions',
        AiEditTool.generateVoiceover => 'generate_voiceover',
        AiEditTool.addText => 'add_text',
        AiEditTool.setSpeed => 'set_speed',
        AiEditTool.trimClip => 'trim_clip',
        AiEditTool.splitAt => 'split_at',
        AiEditTool.muteOriginal => 'mute_original',
        AiEditTool.detectSounds => 'detect_sounds',
        AiEditTool.exportVideo => 'export',
      };

  static AiEditTool? fromWireName(String? raw) {
    if (raw == null) return null;
    final key = raw.trim().toLowerCase();
    for (final t in AiEditTool.values) {
      if (t.wireName == key) return t;
    }
    return null;
  }
}

/// A single validated editing step produced by the AI planner or offline parser.
@immutable
class AiEditAction {
  final AiEditTool tool;
  final Map<String, dynamic> params;
  final String summary;

  const AiEditAction({
    required this.tool,
    this.params = const {},
    required this.summary,
  });

  static const allowedCanvasPresets = <String>{
    'reel_9_16',
    'landscape_16_9',
    'square_1_1',
    'portrait_4_5',
    'landscape_4_3',
    'portrait_3_4',
  };

  static const allowedFilters = <String, String>{
    'none': 'None',
    'warm': 'Warm',
    'cool': 'Cool',
    'vintage': 'Vintage',
    'b&w': 'B&W',
    'bw': 'B&W',
    'black and white': 'B&W',
    'vivid': 'Vivid',
  };

  static const allowedTextPresets = <String>{
    'classic',
    'dark_box',
    'highlight',
    'accent_blue',
    'neon_pink',
    'cyber_cyan',
    'fire',
    'retro',
    'emerald',
    'cinema',
  };

  static double? _toFiniteDouble(dynamic v) {
    if (v is num) {
      final d = v.toDouble();
      return d.isFinite ? d : null;
    }
    if (v is String) {
      final d = double.tryParse(v.trim());
      return (d != null && d.isFinite) ? d : null;
    }
    return null;
  }

  /// Strictly validates & sanitizes a JSON action object.
  /// Returns `null` if the tool is unknown or required parameters are invalid.
  static AiEditAction? fromJson(Map<String, dynamic> raw) {
    final tool = AiEditToolX.fromWireName(raw['tool'] as String?);
    if (tool == null) return null;

    switch (tool) {
      case AiEditTool.setCanvas:
        final preset = (raw['preset'] as String?)?.trim().toLowerCase() ?? '';
        if (!allowedCanvasPresets.contains(preset)) return null;
        return AiEditAction(
          tool: tool,
          params: {'preset': preset},
          summary: 'Set canvas ratio to ${_canvasLabel(preset)}',
        );

      case AiEditTool.setFilter:
        final fRaw = (raw['filterId'] as String?)?.trim().toLowerCase() ?? '';
        final normalized = allowedFilters[fRaw];
        if (normalized == null) return null;
        return AiEditAction(
          tool: tool,
          params: {'filterId': normalized},
          summary: normalized == 'None'
              ? 'Remove color filter'
              : 'Apply $normalized filter',
        );

      case AiEditTool.removeSilence:
        return const AiEditAction(
          tool: AiEditTool.removeSilence,
          summary: 'Auto-cut silent pauses',
        );

      case AiEditTool.removeNoise:
        return const AiEditAction(
          tool: AiEditTool.removeNoise,
          summary: 'Remove background noise (GTCRN)',
        );

      case AiEditTool.enhanceVoice:
        return const AiEditAction(
          tool: AiEditTool.enhanceVoice,
          summary: 'Enhance voice clarity',
        );

      case AiEditTool.generateCaptions:
        final presetRaw = (raw['preset'] as String?)?.trim().toLowerCase();
        final preset =
            (presetRaw != null && allowedTextPresets.contains(presetRaw))
                ? presetRaw
                : 'dark_box';
        final lang = (raw['language'] as String?)?.trim().toLowerCase() ?? 'auto';
        return AiEditAction(
          tool: tool,
          params: {'preset': preset, 'language': lang},
          summary: 'Generate auto-captions ($preset)',
        );

      case AiEditTool.generateVoiceover:
        final text = (raw['text'] as String?)?.trim() ?? '';
        if (text.isEmpty) return null;
        final speed = (_toFiniteDouble(raw['speed']) ?? 1.0).clamp(0.7, 1.5);
        return AiEditAction(
          tool: tool,
          params: {'text': text, 'speed': speed},
          summary: 'Generate voiceover (${speed.toStringAsFixed(1)}×)',
        );

      case AiEditTool.addText:
        final text = (raw['text'] as String?)?.trim() ?? '';
        if (text.isEmpty) return null;
        final presetRaw = (raw['preset'] as String?)?.trim().toLowerCase();
        final preset =
            (presetRaw != null && allowedTextPresets.contains(presetRaw))
                ? presetRaw
                : 'classic';
        final x = (_toFiniteDouble(raw['x']) ?? 0.5).clamp(0.1, 0.9);
        final y = (_toFiniteDouble(raw['y']) ?? 0.5).clamp(0.1, 0.9);
        final startSec = (_toFiniteDouble(raw['startSec']) ?? 0.0).clamp(0.0, 3600.0);
        final endSecRaw = _toFiniteDouble(raw['endSec']);
        final endSec = endSecRaw != null
            ? endSecRaw.clamp(startSec + 0.5, 3600.0)
            : startSec + 5.0;
        return AiEditAction(
          tool: tool,
          params: {
            'text': text,
            'preset': preset,
            'x': x,
            'y': y,
            'startSec': startSec,
            'endSec': endSec,
          },
          summary: 'Add text "$text" ($preset)',
        );

      case AiEditTool.setSpeed:
        final speed = _toFiniteDouble(raw['speed']);
        if (speed == null) return null;
        final safe = speed.clamp(0.25, 4.0);
        return AiEditAction(
          tool: tool,
          params: {'speed': safe},
          summary: 'Set clip speed to ${safe.toStringAsFixed(2)}×',
        );

      case AiEditTool.trimClip:
        final start = _toFiniteDouble(raw['startSec']);
        final end = _toFiniteDouble(raw['endSec']);
        if (start == null || end == null || end <= start || start < 0) {
          return null;
        }
        return AiEditAction(
          tool: tool,
          params: {'startSec': start, 'endSec': end},
          summary: 'Trim clip ${start.toStringAsFixed(1)}s → ${end.toStringAsFixed(1)}s',
        );

      case AiEditTool.splitAt:
        final at = _toFiniteDouble(raw['atSec']);
        if (at == null || at <= 0) return null;
        return AiEditAction(
          tool: tool,
          params: {'atSec': at},
          summary: 'Split clip at ${at.toStringAsFixed(1)}s',
        );

      case AiEditTool.muteOriginal:
        final mute = raw['mute'] is bool ? raw['mute'] as bool : true;
        return AiEditAction(
          tool: tool,
          params: {'mute': mute},
          summary: mute ? 'Mute original audio' : 'Unmute original audio',
        );

      case AiEditTool.detectSounds:
        return const AiEditAction(
          tool: AiEditTool.detectSounds,
          summary: 'Detect sound events in audio',
        );

      case AiEditTool.exportVideo:
        return const AiEditAction(
          tool: AiEditTool.exportVideo,
          summary: 'Export final video',
        );
    }
  }

  static String _canvasLabel(String preset) => switch (preset) {
        'reel_9_16' => '9:16',
        'landscape_16_9' => '16:9',
        'square_1_1' => '1:1',
        'portrait_4_5' => '4:5',
        'landscape_4_3' => '4:3',
        'portrait_3_4' => '3:4',
        _ => preset,
      };
}

enum AiPlanSource { cloud, offlineFallback, offlineOnly }

@immutable
class AiEditPlan {
  final List<AiEditAction> actions;
  final AiPlanSource source;
  final String providerLabel;
  final String rawPrompt;
  final String? note;

  const AiEditPlan({
    required this.actions,
    required this.source,
    required this.providerLabel,
    required this.rawPrompt,
    this.note,
  });

  bool get isEmpty => actions.isEmpty;
}
