import '../models/ai_edit_action.dart';

/// 100% offline, instant, zero-dependency Smart Command Parser supporting
/// English, Hindi & Hinglish video-editing prompts.
class SmartCommandParser {
  SmartCommandParser._();

  static List<AiEditAction> parse(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return const [];
    final lower = trimmed.toLowerCase();
    final actions = <AiEditAction>[];

    // 1. Canvas aspect ratio
    final canvas = _matchCanvas(lower);
    if (canvas != null) {
      actions.add(AiEditAction.fromJson({'tool': 'set_canvas', 'preset': canvas})!);
    }

    // 2. Color filter
    final filter = _matchFilter(lower);
    if (filter != null) {
      actions.add(AiEditAction.fromJson({'tool': 'set_filter', 'filterId': filter})!);
    }

    // 3. Remove silence / jump cuts
    if (_hasAny(lower, const [
      'remove silence',
      'cut silence',
      'silence hata',
      'silence remove',
      'jump cut',
      'dead air',
      'pause hata',
      'chup',
    ])) {
      actions.add(const AiEditAction(
        tool: AiEditTool.removeSilence,
        summary: 'Auto-cut silent pauses',
      ));
    }

    // 4. Noise reduction
    if (_hasAny(lower, const [
      'remove noise',
      'noise remove',
      'noise clean',
      'noise hata',
      'noise reduction',
      'denoise',
      'clean audio',
      'shor hata',
    ])) {
      actions.add(const AiEditAction(
        tool: AiEditTool.removeNoise,
        summary: 'Remove background noise (GTCRN)',
      ));
    }

    // 5. Auto voice enhance
    if (_hasAny(lower, const [
      'enhance voice',
      'voice enhance',
      'clear voice',
      'voice clear',
      'audio enhance',
      'awaz saaf',
      'awaaz saaf',
      'voice boost',
    ])) {
      actions.add(const AiEditAction(
        tool: AiEditTool.enhanceVoice,
        summary: 'Enhance voice clarity',
      ));
    }

    // 6. Auto-captions (with optional detected text preset & language)
    if (_hasAny(lower, const [
      'caption',
      'subtitle',
      'subtitles',
      'transcribe',
      'likha hua',
    ])) {
      final preset = _matchTextPreset(lower) ?? 'dark_box';
      final lang = lower.contains('hindi') ? 'hi' : 'en';
      actions.add(AiEditAction.fromJson({
        'tool': 'generate_captions',
        'preset': preset,
        'language': lang,
      })!);
    }

    // 7. Voiceover (TTS) — e.g. `voiceover: Hello everyone` or `voiceover "Hello"`
    final voMatch = RegExp(
      r'''(?:voiceover|voice over|tts|speak)\s*(?::|-)?\s*["']?([^"'\n,;]+)["']?''',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (voMatch != null) {
      final text = voMatch.group(1)?.trim() ?? '';
      if (text.isNotEmpty) {
        actions.add(AiEditAction.fromJson({
          'tool': 'generate_voiceover',
          'text': text,
          'speed': 1.0,
        })!);
      }
    }

    // 8. Add text overlay — quoted text preferred
    if (_hasAny(lower, const ['add text', 'text ', 'title ', 'likh'])) {
      final quoted = RegExp(r'''["']([^"']+)["']''').firstMatch(trimmed);
      final text = quoted?.group(1)?.trim();
      if (text != null && text.isNotEmpty) {
        double y = 0.5;
        if (_hasAny(lower, const ['top', 'upar'])) y = 0.16;
        if (_hasAny(lower, const ['bottom', 'neeche', 'niche'])) y = 0.82;
        final preset = _matchTextPreset(lower) ?? 'classic';
        actions.add(AiEditAction.fromJson({
          'tool': 'add_text',
          'text': text,
          'preset': preset,
          'x': 0.5,
          'y': y,
        })!);
      }
    }

    // 9. Speed — e.g. `1.5x`, `speed 2x`, `slow 0.5x`
    final speedMatch = RegExp(r'(\d+(?:\.\d+)?)\s*x\b', caseSensitive: false)
        .firstMatch(lower);
    if (speedMatch != null &&
        (_hasAny(lower, const ['speed', 'fast', 'slow', 'tez', 'dheema']) ||
            lower.trim() == speedMatch.group(0))) {
      final val = double.tryParse(speedMatch.group(1)!);
      if (val != null) {
        final a = AiEditAction.fromJson({'tool': 'set_speed', 'speed': val});
        if (a != null) actions.add(a);
      }
    } else if (_hasAny(lower, const ['slow motion', 'slow mo', 'slomo'])) {
      actions.add(AiEditAction.fromJson({'tool': 'set_speed', 'speed': 0.5})!);
    } else if (_hasAny(lower, const ['double speed', '2x speed'])) {
      actions.add(AiEditAction.fromJson({'tool': 'set_speed', 'speed': 2.0})!);
    }

    // 10. Trim — e.g. `trim 2 to 10`, `trim 2s-10s`
    final trimMatch = RegExp(
      r'trim\s+(\d+(?:\.\d+)?)\s*s?\s*(?:to|-|–)\s*(\d+(?:\.\d+)?)\s*s?',
      caseSensitive: false,
    ).firstMatch(lower);
    if (trimMatch != null) {
      final start = double.tryParse(trimMatch.group(1)!);
      final end = double.tryParse(trimMatch.group(2)!);
      if (start != null && end != null && end > start) {
        final a = AiEditAction.fromJson({
          'tool': 'trim_clip',
          'startSec': start,
          'endSec': end,
        });
        if (a != null) actions.add(a);
      }
    }

    // 11. Split at — e.g. `split at 5s`
    final splitMatch = RegExp(
      r'split\s+(?:at\s+)?(\d+(?:\.\d+)?)\s*s?',
      caseSensitive: false,
    ).firstMatch(lower);
    if (splitMatch != null) {
      final at = double.tryParse(splitMatch.group(1)!);
      if (at != null && at > 0) {
        final a = AiEditAction.fromJson({'tool': 'split_at', 'atSec': at});
        if (a != null) actions.add(a);
      }
    }

    // 12. Mute / unmute original audio
    if (_hasAny(lower, const ['unmute', 'audio on'])) {
      actions.add(AiEditAction.fromJson({'tool': 'mute_original', 'mute': false})!);
    } else if (_hasAny(lower, const ['mute', 'awaz band', 'awaaz band', 'silent video'])) {
      actions.add(AiEditAction.fromJson({'tool': 'mute_original', 'mute': true})!);
    }

    // 13. Sound detection
    if (_hasAny(lower, const ['detect sound', 'sound event', 'audio tag'])) {
      actions.add(const AiEditAction(
        tool: AiEditTool.detectSounds,
        summary: 'Detect sound events in audio',
      ));
    }

    // 14. Export
    if (_hasAny(lower, const ['export', 'save video', 'render video'])) {
      actions.add(const AiEditAction(
        tool: AiEditTool.exportVideo,
        summary: 'Export final video',
      ));
    }

    return actions;
  }

  static bool _hasAny(String input, List<String> keywords) {
    for (final k in keywords) {
      if (input.contains(k)) return true;
    }
    return false;
  }

  static String? _matchCanvas(String lower) {
    if (_hasAny(lower, const ['9:16', 'reel', 'shorts', 'tiktok', 'vertical'])) {
      return 'reel_9_16';
    }
    if (_hasAny(lower, const ['16:9', 'youtube', 'landscape', 'horizontal'])) {
      return 'landscape_16_9';
    }
    if (_hasAny(lower, const ['1:1', 'square'])) return 'square_1_1';
    if (_hasAny(lower, const ['4:5', 'instagram post', 'portrait'])) {
      return 'portrait_4_5';
    }
    if (lower.contains('4:3')) return 'landscape_4_3';
    if (lower.contains('3:4')) return 'portrait_3_4';
    return null;
  }

  static String? _matchFilter(String lower) {
    if (_hasAny(lower, const ['no filter', 'remove filter', 'filter hata'])) {
      return 'none';
    }
    if (lower.contains('warm')) return 'warm';
    if (lower.contains('cool')) return 'cool';
    if (lower.contains('vintage')) return 'vintage';
    if (_hasAny(lower, const ['b&w', 'black and white', 'grayscale', 'mono'])) {
      return 'b&w';
    }
    if (lower.contains('vivid')) return 'vivid';
    return null;
  }

  static String? _matchTextPreset(String lower) {
    if (lower.contains('highlight') || lower.contains('yellow')) return 'highlight';
    if (lower.contains('neon')) return 'neon_pink';
    if (lower.contains('cyber') || lower.contains('cyan')) return 'cyber_cyan';
    if (lower.contains('fire')) return 'fire';
    if (lower.contains('retro')) return 'retro';
    if (lower.contains('emerald') || lower.contains('green')) return 'emerald';
    if (lower.contains('cinema') || lower.contains('gold')) return 'cinema';
    if (lower.contains('studio') || lower.contains('blue')) return 'accent_blue';
    if (lower.contains('dark') || lower.contains('pill') || lower.contains('box')) {
      return 'dark_box';
    }
    if (lower.contains('classic')) return 'classic';
    return null;
  }
}
