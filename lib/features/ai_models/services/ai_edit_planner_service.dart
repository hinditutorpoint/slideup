import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/ai_edit_action.dart';
import '../models/ai_provider_config.dart';
import 'ai_provider_settings_service.dart';
import 'smart_command_parser.dart';

/// Standalone AI Prompt Planner ("Editor Skill").
///
/// Uses the user-configured LLM provider (Gemini / OpenAI / Custom) when
/// configured in Settings -> AI Models, and cleanly falls back to the offline
/// [SmartCommandParser] whenever unconfigured, offline, or parsing fails.
class AiEditPlannerService {
  AiEditPlannerService._();
  static final AiEditPlannerService instance = AiEditPlannerService._();

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  /// Strict system skill prompt describing SlideUp's exact editing tools.
  static const String editorSkillPrompt = '''
You are the AI Video Editing Planner for SlideUp (an Android Reel & Video Editor).
Translate the user's request (English, Hindi, or Hinglish) into a JSON array of tool calls.

OUTPUT RULES:
- Return ONLY a valid JSON array. No prose, no markdown fences.
- Only use the exact tools and parameter values listed below.
- If a request is ambiguous or unsupported, omit that tool rather than inventing one.

AVAILABLE TOOLS:
1. {"tool":"set_canvas","preset":"reel_9_16|landscape_16_9|square_1_1|portrait_4_5|landscape_4_3|portrait_3_4"}
2. {"tool":"set_filter","filterId":"None|Warm|Cool|Vintage|B&W|Vivid"}
3. {"tool":"remove_silence"}
4. {"tool":"remove_noise"}
5. {"tool":"enhance_voice"}
6. {"tool":"generate_captions","preset":"classic|dark_box|highlight|accent_blue|neon_pink|cyber_cyan|fire|retro|emerald|cinema","language":"en|hi|auto"}
7. {"tool":"generate_voiceover","text":"spoken script","speed":1.0}  (speed 0.7 to 1.5)
8. {"tool":"add_text","text":"caption","preset":"classic|dark_box|highlight|accent_blue|neon_pink|cyber_cyan|fire|retro|emerald|cinema","x":0.5,"y":0.5,"startSec":0,"endSec":5}
9. {"tool":"set_speed","speed":1.5}  (speed 0.25 to 4.0)
10. {"tool":"trim_clip","startSec":0,"endSec":10}
11. {"tool":"split_at","atSec":5}
12. {"tool":"mute_original","mute":true}
13. {"tool":"detect_sounds"}
14. {"tool":"export"}

Example:
User: "Silence hata do, Hindi captions highlight style me, warm filter aur 9:16"
Output:
[{"tool":"set_canvas","preset":"reel_9_16"},{"tool":"remove_silence"},{"tool":"generate_captions","preset":"highlight","language":"hi"},{"tool":"set_filter","filterId":"Warm"}]
''';

  Future<AiEditPlan> planFromPrompt(String prompt) async {
    final cleanPrompt = prompt.trim();
    if (cleanPrompt.isEmpty) {
      return const AiEditPlan(
        actions: [],
        source: AiPlanSource.offlineOnly,
        providerLabel: 'Offline Smart Parser',
        rawPrompt: '',
        note: 'Enter an editing instruction first.',
      );
    }

    final cfg = await AiProviderSettingsService.instance.loadConfig();

    if (!cfg.isCloudReady) {
      final actions = SmartCommandParser.parse(cleanPrompt);
      return AiEditPlan(
        actions: actions,
        source: AiPlanSource.offlineOnly,
        providerLabel: 'Offline Smart Parser',
        rawPrompt: cleanPrompt,
        note: actions.isEmpty
            ? 'No matching commands found. Try e.g. "remove silence, warm filter, 9:16".'
            : null,
      );
    }

    final apiKey = await AiProviderSettingsService.instance.readApiKey();
    if (apiKey == null) {
      final actions = cfg.useSmartFallback
          ? SmartCommandParser.parse(cleanPrompt)
          : const <AiEditAction>[];
      return AiEditPlan(
        actions: actions,
        source: AiPlanSource.offlineFallback,
        providerLabel: 'Offline Smart Parser (fallback)',
        rawPrompt: cleanPrompt,
        note: 'Saved API key could not be read.',
      );
    }

    try {
      final rawText = await _callProvider(cfg, apiKey, cleanPrompt);
      final parsed = parseActionsJson(rawText);
      if (parsed.isNotEmpty) {
        return AiEditPlan(
          actions: parsed,
          source: AiPlanSource.cloud,
          providerLabel: '${cfg.provider.displayName} (${cfg.effectiveModel})',
          rawPrompt: cleanPrompt,
        );
      }
      throw const FormatException('No valid actions in AI response.');
    } catch (e) {
      debugPrint('AiEditPlanner cloud error: $e');
      if (!cfg.useSmartFallback) {
        return AiEditPlan(
          actions: const [],
          source: AiPlanSource.cloud,
          providerLabel: cfg.provider.displayName,
          rawPrompt: cleanPrompt,
          note: 'AI planning failed: $e',
        );
      }
      final fallbackActions = SmartCommandParser.parse(cleanPrompt);
      return AiEditPlan(
        actions: fallbackActions,
        source: AiPlanSource.offlineFallback,
        providerLabel: 'Offline Smart Parser (fallback)',
        rawPrompt: cleanPrompt,
        note: 'Cloud AI unavailable; used Offline Smart Parser.',
      );
    }
  }

  Future<String> _callProvider(
    AiProviderConfig cfg,
    String apiKey,
    String userPrompt,
  ) async {
    final cleanBase = cfg.effectiveBaseUrl.replaceAll(RegExp(r'/+$'), '');
    if (!cleanBase.toLowerCase().startsWith('https://')) {
      throw const FormatException('AI provider base URL must use HTTPS.');
    }
    final model = cfg.effectiveModel;

    if (cfg.provider == AiProviderType.gemini) {
      final url = '$cleanBase/models/$model:generateContent';
      final resp = await _dio.post(
        url,
        options: Options(
          headers: {'x-goog-api-key': apiKey},
        ),
        data: {
          'systemInstruction': {
            'parts': [
              {'text': editorSkillPrompt},
            ],
          },
          'contents': [
            {
              'parts': [
                {'text': userPrompt},
              ],
            },
          ],
          'generationConfig': {
            'temperature': 0.1,
            'responseMimeType': 'application/json',
          },
        },
      );
      final data = resp.data;
      if (data is Map) {
        final candidates = data['candidates'] as List?;
        final content = candidates?.firstOrNull?['content'] as Map?;
        final parts = content?['parts'] as List?;
        final text = parts?.firstOrNull?['text'] as String?;
        if (text != null && text.trim().isNotEmpty) return text;
      }
      throw const FormatException('Empty Gemini response');
    }

    // OpenAI / Custom OpenAI-compatible chat completions.
    final url = '$cleanBase/chat/completions';
    final resp = await _dio.post(
      url,
      options: Options(
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
      ),
      data: {
        'model': model,
        'temperature': 0.1,
        'messages': [
          {'role': 'system', 'content': editorSkillPrompt},
          {'role': 'user', 'content': userPrompt},
        ],
      },
    );
    final data = resp.data;
    if (data is Map) {
      final choices = data['choices'] as List?;
      final message = choices?.firstOrNull?['message'] as Map?;
      final content = message?['content'] as String?;
      if (content != null && content.trim().isNotEmpty) return content;
    }
    throw const FormatException('Empty LLM response');
  }

  /// Extracts and strictly validates a JSON array of [AiEditAction]s from raw
  /// LLM output (tolerates accidental markdown fences or surrounding text).
  static List<AiEditAction> parseActionsJson(String raw) {
    var cleaned = raw.trim();
    cleaned = cleaned
        .replaceAll(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*```$'), '')
        .trim();

    final start = cleaned.indexOf('[');
    final end = cleaned.lastIndexOf(']');
    if (start == -1 || end <= start) return const [];
    final jsonSlice = cleaned.substring(start, end + 1);

    final decoded = jsonDecode(jsonSlice);
    if (decoded is! List) return const [];

    final actions = <AiEditAction>[];
    for (final item in decoded) {
      if (item is Map) {
        final mapped = item.map((k, v) => MapEntry(k.toString(), v));
        final action = AiEditAction.fromJson(mapped);
        if (action != null) actions.add(action);
      }
    }
    return actions;
  }
}
