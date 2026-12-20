import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/ai_model_spec.dart';

class AiModelDownloadState {
  final bool isDownloading;
  final bool isDownloaded;
  final double progress; // 0..1
  final int? fileSizeBytes;
  final String? error;

  const AiModelDownloadState({
    this.isDownloading = false,
    this.isDownloaded = false,
    this.progress = 0,
    this.fileSizeBytes,
    this.error,
  });

  AiModelDownloadState copyWith({
    bool? isDownloading,
    bool? isDownloaded,
    double? progress,
    int? fileSizeBytes,
    String? error,
    bool clearError = false,
  }) =>
      AiModelDownloadState(
        isDownloading: isDownloading ?? this.isDownloading,
        isDownloaded: isDownloaded ?? this.isDownloaded,
        progress: progress ?? this.progress,
        fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
        error: clearError ? null : (error ?? this.error),
      );
}

/// Manages on-demand downloading, storage inspection, and deletion of ONNX
/// models so the base APK stays small.
class AiModelManager extends ChangeNotifier {
  AiModelManager._();
  static final AiModelManager instance = AiModelManager._();

  final Dio _dio = Dio(
    BaseOptions(
      followRedirects: true,
      maxRedirects: 8,
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 10),
    ),
  );

  final Map<String, AiModelDownloadState> _states = {};
  final Map<String, CancelToken> _cancelTokens = {};
  bool _initialized = false;

  AiModelDownloadState stateFor(String modelId) =>
      _states[modelId] ?? const AiModelDownloadState();

  Future<Directory> getModelsDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/ai_models');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _modelFile(AiModelSpec spec) async {
    final dir = await getModelsDirectory();
    return File('${dir.path}/${spec.fileName}');
  }

  Future<String?> getLocalPathIfDownloaded(String modelId) async {
    final spec = AiModelSpec.byId(modelId);
    if (spec == null) return null;
    final f = await _modelFile(spec);
    return await f.exists() ? f.path : null;
  }

  Future<void> refreshAll({bool force = false}) async {
    if (_initialized && !force) return;
    _initialized = true;
    for (final spec in AiModelSpec.catalog) {
      if (_cancelTokens.containsKey(spec.id)) continue;
      final f = await _modelFile(spec);
      final exists = await f.exists();
      final size = exists ? await f.length() : null;
      _states[spec.id] = AiModelDownloadState(
        isDownloaded: exists,
        progress: exists ? 1.0 : 0.0,
        fileSizeBytes: size,
      );
    }
    notifyListeners();
  }

  Future<int> getTotalDownloadedBytes() async {
    int total = 0;
    for (final spec in AiModelSpec.catalog) {
      final f = await _modelFile(spec);
      if (await f.exists()) {
        total += await f.length();
      }
    }
    return total;
  }

  Future<void> download(AiModelSpec spec) async {
    if (_cancelTokens.containsKey(spec.id)) return;
    final token = CancelToken();
    _cancelTokens[spec.id] = token;
    _states[spec.id] = const AiModelDownloadState(
      isDownloading: true,
      isDownloaded: false,
      progress: 0.0,
    );
    notifyListeners();

    final target = await _modelFile(spec);
    final part = File('${target.path}.part');

    try {
      if (await part.exists()) await part.delete();
      await _dio.download(
        spec.url,
        part.path,
        cancelToken: token,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          final denom = total > 0 ? total : spec.estimatedBytes;
          final p = denom > 0 ? (received / denom).clamp(0.0, 0.99) : 0.0;
          _states[spec.id] = AiModelDownloadState(
            isDownloading: true,
            isDownloaded: false,
            progress: p,
          );
          notifyListeners();
        },
      );

      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      final size = await target.length();

      _states[spec.id] = AiModelDownloadState(
        isDownloading: false,
        isDownloaded: true,
        progress: 1.0,
        fileSizeBytes: size,
      );
    } on DioException catch (e) {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      final cancelled = CancelToken.isCancel(e);
      _states[spec.id] = AiModelDownloadState(
        isDownloading: false,
        isDownloaded: false,
        progress: 0.0,
        error: cancelled ? 'Cancelled' : (e.message ?? 'Download failed'),
      );
    } catch (e) {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      _states[spec.id] = AiModelDownloadState(
        isDownloading: false,
        isDownloaded: false,
        progress: 0.0,
        error: e.toString(),
      );
    } finally {
      _cancelTokens.remove(spec.id);
      notifyListeners();
    }
  }

  void cancel(String modelId) {
    final token = _cancelTokens[modelId];
    if (token != null && !token.isCancelled) {
      token.cancel('User cancelled');
    }
  }

  Future<void> delete(AiModelSpec spec) async {
    cancel(spec.id);
    final f = await _modelFile(spec);
    if (await f.exists()) {
      await f.delete();
    }
    _states[spec.id] = const AiModelDownloadState();
    notifyListeners();
  }

  static String formatBytes(int bytes) {
    final mb = bytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = bytes / 1024;
    return '${kb.toStringAsFixed(0)} KB';
  }
}
