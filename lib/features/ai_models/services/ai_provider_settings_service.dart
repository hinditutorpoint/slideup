import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/ai_provider_config.dart';

/// Persists AI provider preferences in Hive (`settings` box) and the API key
/// encrypted inside [FlutterSecureStorage]. No API keys are ever hardcoded.
class AiProviderSettingsService {
  AiProviderSettingsService._();
  static final AiProviderSettingsService instance =
      AiProviderSettingsService._();

  static const _settingsBoxName = 'settings';
  static const _kProvider = 'ai_provider_type';
  static const _kModel = 'ai_provider_model';
  static const _kBaseUrl = 'ai_provider_base_url';
  static const _kFallback = 'ai_provider_smart_fallback';
  static const _kSecureApiKey = 'slideup_ai_provider_api_key';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  Box? _boxOrNull() {
    if (Hive.isBoxOpen(_settingsBoxName)) return Hive.box(_settingsBoxName);
    return null;
  }

  Future<Box> _openBox() async {
    return _boxOrNull() ?? await Hive.openBox(_settingsBoxName);
  }

  Future<AiProviderConfig> loadConfig() async {
    final box = await _openBox();
    final provider = AiProviderTypeX.fromId(box.get(_kProvider) as String?);
    final model = (box.get(_kModel) as String?) ?? provider.defaultModel;
    final baseUrl = (box.get(_kBaseUrl) as String?) ?? provider.defaultBaseUrl;
    final fallback = (box.get(_kFallback) as bool?) ?? true;
    String? apiKey;
    try {
      apiKey = await _secure.read(key: _kSecureApiKey);
    } catch (e) {
      debugPrint('Secure storage read error: $e');
    }
    return AiProviderConfig(
      provider: provider,
      model: model,
      baseUrl: baseUrl,
      hasApiKey: apiKey != null && apiKey.trim().isNotEmpty,
      useSmartFallback: fallback,
    );
  }

  Future<String?> readApiKey() async {
    try {
      final k = await _secure.read(key: _kSecureApiKey);
      return (k != null && k.trim().isNotEmpty) ? k.trim() : null;
    } catch (e) {
      debugPrint('Secure storage read error: $e');
      return null;
    }
  }

  Future<void> saveConfig({
    required AiProviderType provider,
    required String model,
    required String baseUrl,
    required bool useSmartFallback,
    String? apiKey,
  }) async {
    final box = await _openBox();
    await box.put(_kProvider, provider.id);
    await box.put(_kModel, model.trim());
    await box.put(_kBaseUrl, baseUrl.trim());
    await box.put(_kFallback, useSmartFallback);

    if (apiKey != null && apiKey.trim().isNotEmpty) {
      await _secure.write(key: _kSecureApiKey, value: apiKey.trim());
    }
  }

  Future<void> clearApiKey() async {
    try {
      await _secure.delete(key: _kSecureApiKey);
    } catch (e) {
      debugPrint('Secure storage delete error: $e');
    }
    final box = await _openBox();
    await box.put(_kProvider, AiProviderType.offline.id);
  }

  /// Fetches the live list of available model IDs from the configured provider
  /// (`GET /models`). Returns an empty list with an error message on failure.
  Future<({bool ok, List<String> models, String? error})> fetchModels({
    required AiProviderType provider,
    required String baseUrl,
    required String apiKey,
  }) async {
    if (provider == AiProviderType.offline) {
      return (ok: true, models: const <String>[], error: null);
    }
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      return (ok: false, models: const <String>[], error: 'Enter an API key first.');
    }
    final cleanBase = (baseUrl.trim().isNotEmpty
            ? baseUrl.trim()
            : provider.defaultBaseUrl)
        .replaceAll(RegExp(r'/+$'), '');
    if (!cleanBase.toLowerCase().startsWith('https://')) {
      return (
        ok: false,
        models: const <String>[],
        error: 'Base URL must use HTTPS.',
      );
    }

    try {
      final ids = <String>{};
      if (provider == AiProviderType.gemini) {
        final resp = await _dio.get(
          '$cleanBase/models',
          options: Options(
            headers: {'x-goog-api-key': trimmedKey},
          ),
        );
        final list = (resp.data is Map) ? resp.data['models'] as List? : null;
        if (list != null) {
          for (final item in list) {
            if (item is! Map) continue;
            final methods = (item['supportedGenerationMethods'] as List?)
                ?.map((e) => e.toString())
                .toList();
            if (methods != null &&
                methods.isNotEmpty &&
                !methods.contains('generateContent')) {
              continue;
            }
            final rawName = item['name']?.toString() ?? '';
            if (rawName.isNotEmpty) {
              ids.add(rawName.replaceFirst(RegExp(r'^models/'), ''));
            }
          }
        }
      } else {
        final resp = await _dio.get(
          '$cleanBase/models',
          options: Options(
            headers: {'Authorization': 'Bearer $trimmedKey'},
          ),
        );
        final list = (resp.data is Map) ? resp.data['data'] as List? : null;
        if (list != null) {
          for (final item in list) {
            if (item is! Map) continue;
            final id = item['id']?.toString().trim() ?? '';
            if (id.isNotEmpty) ids.add(id);
          }
        }
      }

      final sorted = ids.toList()..sort();
      if (sorted.isEmpty) {
        return (
          ok: false,
          models: const <String>[],
          error: 'No models returned by provider.',
        );
      }
      return (ok: true, models: sorted, error: null);
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      return (
        ok: false,
        models: const <String>[],
        error: code != null
            ? 'Failed to fetch models (HTTP $code)'
            : (e.message ?? 'Failed to fetch models'),
      );
    } catch (e) {
      return (ok: false, models: const <String>[], error: 'Error: $e');
    }
  }

  /// Sends a tiny lightweight ping to verify credentials & endpoint.
  Future<({bool ok, String message})> testConnection({
    required AiProviderType provider,
    required String model,
    required String baseUrl,
    required String apiKey,
  }) async {
    if (provider == AiProviderType.offline) {
      return (ok: true, message: 'Offline Smart Parser is ready.');
    }
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      return (ok: false, message: 'Enter an API key first.');
    }
    final effectiveModel =
        model.trim().isNotEmpty ? model.trim() : provider.defaultModel;
    final cleanBase = (baseUrl.trim().isNotEmpty
            ? baseUrl.trim()
            : provider.defaultBaseUrl)
        .replaceAll(RegExp(r'/+$'), '');
    if (!cleanBase.toLowerCase().startsWith('https://')) {
      return (ok: false, message: 'Base URL must use HTTPS.');
    }

    try {
      if (provider == AiProviderType.gemini) {
        final url = '$cleanBase/models/$effectiveModel:generateContent';
        final resp = await _dio.post(
          url,
          options: Options(
            headers: {'x-goog-api-key': trimmedKey},
          ),
          data: {
            'contents': [
              {
                'parts': [
                  {'text': 'Reply with OK'},
                ],
              },
            ],
          },
        );
        if (resp.statusCode != null && resp.statusCode! >= 200 && resp.statusCode! < 300) {
          return (ok: true, message: 'Connected to $effectiveModel!');
        }
        return (ok: false, message: 'HTTP ${resp.statusCode}');
      } else {
        // OpenAI / OpenAI-compatible endpoint.
        final url = '$cleanBase/chat/completions';
        final resp = await _dio.post(
          url,
          options: Options(
            headers: {
              'Authorization': 'Bearer $trimmedKey',
              'Content-Type': 'application/json',
            },
          ),
          data: {
            'model': effectiveModel,
            'messages': [
              {'role': 'user', 'content': 'Reply with OK'},
            ],
            'max_tokens': 5,
          },
        );
        if (resp.statusCode != null && resp.statusCode! >= 200 && resp.statusCode! < 300) {
          return (ok: true, message: 'Connected to $effectiveModel!');
        }
        return (ok: false, message: 'HTTP ${resp.statusCode}');
      }
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      final msg = code != null
          ? 'Connection failed (HTTP $code)'
          : (e.message ?? 'Connection failed');
      return (ok: false, message: msg);
    } catch (e) {
      return (ok: false, message: 'Error: $e');
    }
  }
}
