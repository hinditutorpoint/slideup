import 'package:flutter/foundation.dart';

enum AiProviderType {
  offline,
  gemini,
  openai,
  custom,
}

extension AiProviderTypeX on AiProviderType {
  String get id => name;

  String get displayName => switch (this) {
        AiProviderType.offline => 'Offline Smart Parser',
        AiProviderType.gemini => 'Google Gemini',
        AiProviderType.openai => 'OpenAI',
        AiProviderType.custom => 'Custom (OpenAI-compatible)',
      };

  String get defaultModel => switch (this) {
        AiProviderType.offline => '',
        AiProviderType.gemini => 'gemini-2.0-flash',
        AiProviderType.openai => 'gpt-4o-mini',
        AiProviderType.custom => 'gpt-4o-mini',
      };

  String get defaultBaseUrl => switch (this) {
        AiProviderType.offline => '',
        AiProviderType.gemini =>
          'https://generativelanguage.googleapis.com/v1beta',
        AiProviderType.openai => 'https://api.openai.com/v1',
        AiProviderType.custom => 'https://api.openai.com/v1',
      };

  bool get requiresApiKey => this != AiProviderType.offline;

  static AiProviderType fromId(String? id) {
    for (final t in AiProviderType.values) {
      if (t.name == id) return t;
    }
    return AiProviderType.offline;
  }
}

/// Non-secret AI provider configuration. The API key itself is stored
/// separately inside [FlutterSecureStorage].
@immutable
class AiProviderConfig {
  final AiProviderType provider;
  final String model;
  final String baseUrl;
  final bool hasApiKey;
  final bool useSmartFallback;

  const AiProviderConfig({
    this.provider = AiProviderType.offline,
    this.model = '',
    this.baseUrl = '',
    this.hasApiKey = false,
    this.useSmartFallback = true,
  });

  /// True when an external LLM provider is selected and an API key is saved.
  bool get isCloudReady => provider.requiresApiKey && hasApiKey;

  String get effectiveModel =>
      model.trim().isNotEmpty ? model.trim() : provider.defaultModel;

  String get effectiveBaseUrl =>
      baseUrl.trim().isNotEmpty ? baseUrl.trim() : provider.defaultBaseUrl;

  AiProviderConfig copyWith({
    AiProviderType? provider,
    String? model,
    String? baseUrl,
    bool? hasApiKey,
    bool? useSmartFallback,
  }) =>
      AiProviderConfig(
        provider: provider ?? this.provider,
        model: model ?? this.model,
        baseUrl: baseUrl ?? this.baseUrl,
        hasApiKey: hasApiKey ?? this.hasApiKey,
        useSmartFallback: useSmartFallback ?? this.useSmartFallback,
      );
}
