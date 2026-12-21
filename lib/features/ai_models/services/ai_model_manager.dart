import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/ai_model_spec.dart';
import 'model_archive_extractor.dart';

class AiModelDownloadState {
  final bool isDownloading;
  final bool isExtracting;
  final bool isDownloaded;
  final double progress; // 0..1
  final int? fileSizeBytes;
  final String? error;

  const AiModelDownloadState({
    this.isDownloading = false,
    this.isExtracting = false,
    this.isDownloaded = false,
    this.progress = 0,
    this.fileSizeBytes,
    this.error,
  });

  AiModelDownloadState copyWith({
    bool? isDownloading,
    bool? isExtracting,
    bool? isDownloaded,
    double? progress,
    int? fileSizeBytes,
    String? error,
    bool clearError = false,
  }) => AiModelDownloadState(
    isDownloading: isDownloading ?? this.isDownloading,
    isExtracting: isExtracting ?? this.isExtracting,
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
  final Set<String> _extractingIds = {};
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

  /// Returns the file size, or null when the file no longer exists.
  ///
  /// A model can be deleted (or its background extraction interrupted) between
  /// an `exists()` check and `length()`. Android then throws
  /// [PathNotFoundException] from `length()`, which used to escape through
  /// [refreshAll]/[getTotalDownloadedBytes] into the UI. Treat a vanished file
  /// as "not available" instead.
  static Future<int?> _safeLength(File file) async {
    try {
      return await file.length();
    } on FileSystemException {
      return null;
    }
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
      final size = await _safeLength(f);
      final exists = size != null;
      _states[spec.id] = AiModelDownloadState(
        isDownloaded: exists,
        isExtracting: exists && _extractingIds.contains(spec.id),
        progress: exists ? 1.0 : 0.0,
        fileSizeBytes: size,
      );
    }
    notifyListeners();
    // Archives downloaded by older versions (or interrupted before extraction)
    // are unpacked once in the background so AI tasks don't pay the cost.
    _startBackgroundExtractions();
  }

  void _startBackgroundExtractions() {
    for (final spec in AiModelSpec.catalog) {
      if (!ModelArchiveExtractor.requiresExtraction(spec.id)) continue;
      final st = _states[spec.id];
      if (st == null || !st.isDownloaded) continue;
      unawaited(_extractInBackground(spec));
    }
  }

  Future<void> _extractInBackground(AiModelSpec spec) async {
    if (_extractingIds.contains(spec.id)) return;
    if (_cancelTokens.containsKey(spec.id)) return;
    _extractingIds.add(spec.id);
    bool markedExtracting = false;
    try {
      final modelsDir = await getModelsDirectory();
      if (ModelArchiveExtractor.isPrepared(
        modelId: spec.id,
        modelsDirPath: modelsDir.path,
      )) {
        return;
      }
      final target = await _modelFile(spec);
      if (!await target.exists()) return;
      final current = _states[spec.id];
      if (current != null && current.isDownloaded) {
        _states[spec.id] = current.copyWith(isExtracting: true);
        markedExtracting = true;
        notifyListeners();
      }
      final extractDir = ModelArchiveExtractor.extractDirPath(
        modelId: spec.id,
        modelsDirPath: modelsDir.path,
      );
      await ModelArchiveExtractor.ensureExtractedForModelIsolated(
        modelId: spec.id,
        archivePath: target.path,
        modelsDirPath: modelsDir.path,
      );
      // If the model was deleted while the isolate was unpacking, remove any
      // files that were recreated after deletion.
      if (!await target.exists()) {
        try {
          final dir = Directory(extractDir);
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Background model extraction failed (${spec.id}): $e');
    } finally {
      _extractingIds.remove(spec.id);
      if (markedExtracting) {
        final current = _states[spec.id];
        if (current != null && current.isDownloaded) {
          _states[spec.id] = current.copyWith(isExtracting: false);
        }
        notifyListeners();
      }
    }
  }

  Future<int> getTotalDownloadedBytes() async {
    int total = 0;
    for (final spec in AiModelSpec.catalog) {
      final f = await _modelFile(spec);
      total += await _safeLength(f) ?? 0;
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

      final expectedHash = spec.sha256?.trim().toLowerCase();
      if (expectedHash != null && expectedHash.isNotEmpty) {
        final actualHash = await _sha256OfFile(part);
        if (actualHash != expectedHash) {
          throw Exception(
            'Checksum mismatch for ${spec.title}. Download discarded.',
          );
        }
      }

      try {
        await target.delete();
      } on FileSystemException {
        // The model may have been deleted from the UI concurrently.
      }
      try {
        await part.rename(target.path);
      } on FileSystemException {
        // The partial file vanished (delete/cancel); nothing left to keep.
        _states[spec.id] = const AiModelDownloadState();
        return;
      }
      final size = await _safeLength(target);
      if (size == null) {
        // Deleted between rename and the size lookup: keep the deleted state.
        _states[spec.id] = const AiModelDownloadState();
        return;
      }

      if (ModelArchiveExtractor.requiresExtraction(spec.id)) {
        _states[spec.id] = AiModelDownloadState(
          isDownloading: true,
          isExtracting: true,
          progress: 1.0,
          fileSizeBytes: size,
        );
        notifyListeners();
        try {
          final modelsDir = await getModelsDirectory();
          await ModelArchiveExtractor.ensureExtractedForModelIsolated(
            modelId: spec.id,
            archivePath: target.path,
            modelsDirPath: modelsDir.path,
          );
        } catch (e) {
          // The archive is still valid; the AI task will retry extraction.
          debugPrint('Model pre-extraction failed for ${spec.id}: $e');
        }
      }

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

  Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  Future<void> delete(AiModelSpec spec) async {
    cancel(spec.id);
    final f = await _modelFile(spec);
    final part = File('${f.path}.part');
    for (final file in <File>[f, part]) {
      try {
        await file.delete();
      } on FileSystemException {
        // Already gone (double delete, or a completed download renamed it).
      }
    }
    final dirName = ModelArchiveExtractor.extractDirNameForModel(spec.id);
    if (dirName != null) {
      try {
        final modelsDir = await getModelsDirectory();
        final extracted = Directory('${modelsDir.path}/$dirName');
        if (await extracted.exists()) await extracted.delete(recursive: true);
      } catch (e) {
        debugPrint('Failed to delete extracted model ${spec.id}: $e');
      }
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
