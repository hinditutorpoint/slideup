import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class Api {
  static const String _pixabayStorageKey = 'user_pixabay_api_key';
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static String _userPixabayKey = '';
  static bool _pixabayLoaded = false;

  static const String baseUrl = bool.hasEnvironment('API_BASE_URL')
      ? String.fromEnvironment('API_BASE_URL')
      : '';

  static const String apiKey = bool.hasEnvironment('API_KEY')
      ? String.fromEnvironment('API_KEY')
      : '';

  static const String _envPixabayKey = bool.hasEnvironment('PIXABAY_KEY')
      ? String.fromEnvironment('PIXABAY_KEY')
      : '';

  static String get pixaBayKey =>
      _userPixabayKey.isNotEmpty ? _userPixabayKey : _envPixabayKey;

  static bool get hasUserPixabayKey => _userPixabayKey.isNotEmpty;

  static bool get isConfigured => pixaBayKey.isNotEmpty;

  /// Load any user-supplied Pixabay API key from encrypted storage.
  static Future<String> loadPixabayKey({bool force = false}) async {
    if (_pixabayLoaded && !force) return pixaBayKey;
    try {
      final saved = await _storage.read(key: _pixabayStorageKey);
      _userPixabayKey = saved?.trim() ?? '';
    } catch (_) {
      // Keep env fallback if secure storage is unavailable.
    }
    _pixabayLoaded = true;
    return pixaBayKey;
  }

  /// Persist or clear the user-supplied Pixabay API key.
  static Future<void> setUserPixabayKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _pixabayStorageKey);
    } else {
      await _storage.write(key: _pixabayStorageKey, value: trimmed);
    }
    _userPixabayKey = trimmed;
    _pixabayLoaded = true;
  }
}
