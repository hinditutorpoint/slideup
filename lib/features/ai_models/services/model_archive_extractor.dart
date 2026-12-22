import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

/// Extracts the `.tar.bz2` model archives once and caches the unpacked files
/// under `<docs>/ai_models/<subdir>`.
///
/// Pure-Dart bunzip2 is slow on mobile CPUs (tens of seconds for Whisper), so
/// extraction runs at download time / in the background and is skipped via a
/// `.extracted_ok` marker whenever the cached files already exist. AI tasks
/// must never pay this cost on their critical path once prepared.
class ModelArchiveExtractor {
  ModelArchiveExtractor._();

  static const String _readyMarker = '.extracted_ok';

  static const Map<String, String> _extractDirs = {
    'auto_captions_whisper_multi': 'whisper_tiny_multi',
    'auto_captions_streaming': 'streaming_caption',
    'auto_captions_streaming_multi': 'streaming_caption_multi',
    'auto_punctuation_en': 'online_punct_en',
    'sound_events_ced_tiny': 'ced_tiny',
  };

  /// Sub-folder name used for the extracted model, or null when [modelId] is
  /// distributed as a plain file (not a `.tar.bz2` archive).
  static String? extractDirNameForModel(String modelId) =>
      _extractDirs[modelId];

  static bool requiresExtraction(String modelId) =>
      _extractDirs.containsKey(modelId);

  static String extractDirPath({
    required String modelId,
    required String modelsDirPath,
  }) {
    final dirName = _extractDirs[modelId];
    if (dirName == null) {
      throw StateError('Model $modelId does not use an archive.');
    }
    return p.join(modelsDirPath, dirName);
  }

  /// Isolate-safe wrapper for [ensureExtractedForModel] (avoids sending
  /// closures that capture UI callback state across isolates).
  static Future<bool> ensureExtractedForModelIsolated({
    required String modelId,
    required String archivePath,
    required String modelsDirPath,
  }) async {
    final out = await _runArchiveOp(<Object?>[
      0,
      modelId,
      archivePath,
      modelsDirPath,
    ]);
    return out == true;
  }

  static Future<({String encoder, String decoder, String tokens})?>
  ensureWhisperExtractedIsolated({
    required String archivePath,
    required String extractDir,
  }) async {
    final out = await _runArchiveOp(<Object?>[1, archivePath, extractDir]);
    if (out is List && out.length == 3) {
      return (
        encoder: out[0] as String,
        decoder: out[1] as String,
        tokens: out[2] as String,
      );
    }
    return null;
  }

  static Future<({String model, String vocab})?> ensurePunctExtractedIsolated({
    required String archivePath,
    required String extractDir,
  }) async {
    final out = await _runArchiveOp(<Object?>[2, archivePath, extractDir]);
    if (out is List && out.length == 2) {
      return (model: out[0] as String, vocab: out[1] as String);
    }
    return null;
  }

  static Future<({String model, String labels})?> ensureCedExtractedIsolated({
    required String archivePath,
    required String extractDir,
  }) async {
    final out = await _runArchiveOp(<Object?>[3, archivePath, extractDir]);
    if (out is List && out.length == 2) {
      return (model: out[0] as String, labels: out[1] as String);
    }
    return null;
  }

  static Future<
    ({String encoder, String decoder, String joiner, String tokens})?
  >
  ensureStreamingExtractedIsolated({
    required String archivePath,
    required String extractDir,
  }) async {
    final out = await _runArchiveOp(<Object?>[4, archivePath, extractDir]);
    if (out is List && out.length == 4) {
      return (
        encoder: out[0] as String,
        decoder: out[1] as String,
        joiner: out[2] as String,
        tokens: out[3] as String,
      );
    }
    return null;
  }

  static Future<({String model, String tokens})?>
  ensureDolphinExtractedIsolated({
    required String archivePath,
    required String extractDir,
  }) async {
    final out = await _runArchiveOp(<Object?>[5, archivePath, extractDir]);
    if (out is List && out.length == 2) {
      return (model: out[0] as String, tokens: out[1] as String);
    }
    return null;
  }

  /// True when the archive was already fully extracted into its cache folder.
  static bool isPrepared({
    required String modelId,
    required String modelsDirPath,
  }) {
    final dirName = _extractDirs[modelId];
    if (dirName == null) return true;
    return File(p.join(modelsDirPath, dirName, _readyMarker)).existsSync();
  }

  /// Extracts the archive for [modelId] unless it is already extracted.
  /// Returns true when the required model files are available.
  static bool ensureExtractedForModel({
    required String modelId,
    required String archivePath,
    required String modelsDirPath,
  }) {
    final dirName = _extractDirs[modelId];
    if (dirName == null) return true;
    final extractDir = p.join(modelsDirPath, dirName);
    switch (modelId) {
      case 'auto_captions_whisper_multi':
        return ensureWhisperExtracted(
              archivePath: archivePath,
              extractDir: extractDir,
            ) !=
            null;
      case 'auto_punctuation_en':
        return ensurePunctExtracted(
              archivePath: archivePath,
              extractDir: extractDir,
            ) !=
            null;
      case 'auto_captions_streaming':
        return ensureStreamingExtracted(
              archivePath: archivePath,
              extractDir: extractDir,
            ) !=
            null;
      case 'auto_captions_streaming_multi':
        return ensureDolphinExtracted(
              archivePath: archivePath,
              extractDir: extractDir,
            ) !=
            null;
      case 'sound_events_ced_tiny':
        return ensureCedExtracted(
              archivePath: archivePath,
              extractDir: extractDir,
            ) !=
            null;
      default:
        return true;
    }
  }

  static bool _isMarkedPrepared(String extractDir) =>
      File(p.join(extractDir, _readyMarker)).existsSync();

  static void _markPrepared(String extractDir) {
    if (_isMarkedPrepared(extractDir)) return;
    try {
      File(p.join(extractDir, _readyMarker))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('ok');
    } catch (_) {
      // Marker is an optimization only.
    }
  }

  static void extractTarBz2(String archivePath, String extractDir) {
    final archiveFile = File(archivePath);
    if (!archiveFile.existsSync()) {
      throw StateError('Model archive not found.');
    }
    // Guard against decompressing an unexpectedly huge archive into memory.
    if (archiveFile.lengthSync() > 256 * 1024 * 1024) {
      throw StateError('Model archive is unexpectedly large.');
    }
    final dir = Directory(extractDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final root = p.normalize(dir.absolute.path);
    final bzBytes = archiveFile.readAsBytesSync();
    final tarBytes = BZip2Decoder().decodeBytes(bzBytes);
    final archive = TarDecoder().decodeBytes(tarBytes);
    for (final file in archive) {
      if (!file.isFile) continue;
      // Reject absolute paths and parent-directory traversal (zip-slip).
      final name = file.name.replaceAll('\\', '/');
      if (name.isEmpty ||
          name.startsWith('/') ||
          RegExp(r'(^|/)\.\.(/|$)').hasMatch(name)) {
        continue;
      }
      final target = p.normalize(p.join(root, name));
      if (!p.isWithin(root, target)) continue;
      final outFile = File(target);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(file.content as List<int>, flush: true);
    }
  }

  static ({String encoder, String decoder, String tokens})?
  ensureWhisperExtracted({
    required String archivePath,
    required String extractDir,
  }) {
    final dir = Directory(extractDir);
    ({String encoder, String decoder, String tokens})? findFiles() {
      if (!dir.existsSync()) return null;
      String? enc;
      String? dec;
      String? tok;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = entity.path.toLowerCase();
        if (name.endsWith('encoder.int8.onnx')) {
          enc = entity.path;
        } else if (enc == null && name.endsWith('encoder.onnx')) {
          enc = entity.path;
        } else if (name.endsWith('decoder.int8.onnx')) {
          dec = entity.path;
        } else if (dec == null && name.endsWith('decoder.onnx')) {
          dec = entity.path;
        } else if (name.endsWith('tokens.txt')) {
          tok = entity.path;
        }
      }
      if (enc != null && dec != null && tok != null) {
        return (encoder: enc, decoder: dec, tokens: tok);
      }
      return null;
    }

    final existing = findFiles();
    if (existing != null) {
      _markPrepared(extractDir);
      return existing;
    }
    extractTarBz2(archivePath, extractDir);
    final found = findFiles();
    if (found != null) _markPrepared(extractDir);
    return found;
  }

  static ({String model, String vocab})? ensurePunctExtracted({
    required String archivePath,
    required String extractDir,
  }) {
    final dir = Directory(extractDir);
    ({String model, String vocab})? findFiles() {
      if (!dir.existsSync()) return null;
      String? model;
      String? vocab;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = entity.path.toLowerCase();
        if (name.endsWith('.int8.onnx')) {
          model = entity.path;
        } else if (model == null && name.endsWith('.onnx')) {
          model = entity.path;
        } else if (name.endsWith('bpe.vocab')) {
          vocab = entity.path;
        }
      }
      if (model != null && vocab != null) {
        return (model: model, vocab: vocab);
      }
      return null;
    }

    final existing = findFiles();
    if (existing != null) {
      _markPrepared(extractDir);
      return existing;
    }
    extractTarBz2(archivePath, extractDir);
    final found = findFiles();
    if (found != null) _markPrepared(extractDir);
    return found;
  }

  static ({String model, String labels})? ensureCedExtracted({
    required String archivePath,
    required String extractDir,
  }) {
    final dir = Directory(extractDir);
    ({String model, String labels})? findFiles() {
      if (!dir.existsSync()) return null;
      String? model;
      String? labels;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = entity.path.toLowerCase();
        if (name.endsWith('.int8.onnx')) {
          model = entity.path;
        } else if (model == null && name.endsWith('.onnx')) {
          model = entity.path;
        } else if (name.endsWith('labels.txt')) {
          labels = entity.path;
        }
      }
      if (model != null && labels != null) {
        return (model: model, labels: labels);
      }
      return null;
    }

    final existing = findFiles();
    if (existing != null) {
      _markPrepared(extractDir);
      return existing;
    }
    extractTarBz2(archivePath, extractDir);
    final found = findFiles();
    if (found != null) _markPrepared(extractDir);
    return found;
  }

  /// Locates the streaming transducer files inside [extractDir], preferring
  /// INT8-quantized encoder/decoder/joiner variants when the archive ships both.
  static ({String encoder, String decoder, String joiner, String tokens})?
  findStreamingFiles(String extractDir) {
    final dir = Directory(extractDir);
    if (!dir.existsSync()) return null;
    String? encoder;
    String? decoder;
    String? joiner;
    String? tokens;
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      final name = entity.path.toLowerCase();
      if (name.endsWith('tokens.txt')) {
        tokens = entity.path;
        continue;
      }
      final isInt8 = name.endsWith('.int8.onnx');
      if (!isInt8 && !name.endsWith('.onnx')) continue;
      if (name.contains('encoder')) {
        if (isInt8 || encoder == null) encoder = entity.path;
      } else if (name.contains('decoder')) {
        if (isInt8 || decoder == null) decoder = entity.path;
      } else if (name.contains('joiner')) {
        if (isInt8 || joiner == null) joiner = entity.path;
      }
    }
    if (encoder != null &&
        decoder != null &&
        joiner != null &&
        tokens != null) {
      return (
        encoder: encoder,
        decoder: decoder,
        joiner: joiner,
        tokens: tokens,
      );
    }
    return null;
  }

  static ({String encoder, String decoder, String joiner, String tokens})?
  ensureStreamingExtracted({
    required String archivePath,
    required String extractDir,
  }) {
    final existing = findStreamingFiles(extractDir);
    if (existing != null) {
      _markPrepared(extractDir);
      return existing;
    }
    extractTarBz2(archivePath, extractDir);
    final found = findStreamingFiles(extractDir);
    if (found != null) _markPrepared(extractDir);
    return found;
  }

  /// Locates the Dolphin CTC single-file model + tokens inside [extractDir],
  /// preferring the INT8 quantized ONNX when both variants are present.
  static ({String model, String tokens})? findDolphinFiles(String extractDir) {
    final dir = Directory(extractDir);
    if (!dir.existsSync()) return null;
    String? model;
    String? tokens;
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      final name = entity.path.toLowerCase();
      if (name.endsWith('tokens.txt')) {
        tokens = entity.path;
        continue;
      }
      if (!name.endsWith('.onnx') || !name.contains('dolphin')) continue;
      if (name.endsWith('.int8.onnx') || model == null) model = entity.path;
    }
    if (model != null && tokens != null) {
      return (model: model, tokens: tokens);
    }
    return null;
  }

  static ({String model, String tokens})? ensureDolphinExtracted({
    required String archivePath,
    required String extractDir,
  }) {
    final existing = findDolphinFiles(extractDir);
    if (existing != null) {
      _markPrepared(extractDir);
      return existing;
    }
    extractTarBz2(archivePath, extractDir);
    final found = findDolphinFiles(extractDir);
    if (found != null) _markPrepared(extractDir);
    return found;
  }
}

Future<Object?> _runArchiveOp(List<Object?> payload) async {
  final port = ReceivePort();
  Isolate? isolate;
  try {
    isolate = await Isolate.spawn<List<Object?>>(
      _archiveIsolateEntry,
      <Object?>[port.sendPort, ...payload],
      onError: port.sendPort,
    );
    final message = await port.first;
    if (message is List && message.length == 2 && message[0] is bool) {
      if (message[0] == true) return message[1];
      throw StateError('${message[1]}');
    }
    throw StateError('Model extraction isolate failed: $message');
  } finally {
    isolate?.kill(priority: Isolate.immediate);
    port.close();
  }
}

void _archiveIsolateEntry(List<Object?> args) {
  final port = args[0] as SendPort;
  try {
    final op = args[1] as int;
    Object? out;
    switch (op) {
      case 0:
        out = ModelArchiveExtractor.ensureExtractedForModel(
          modelId: args[2] as String,
          archivePath: args[3] as String,
          modelsDirPath: args[4] as String,
        );
      case 1:
        final r = ModelArchiveExtractor.ensureWhisperExtracted(
          archivePath: args[2] as String,
          extractDir: args[3] as String,
        );
        out = r == null ? null : <Object?>[r.encoder, r.decoder, r.tokens];
      case 2:
        final r = ModelArchiveExtractor.ensurePunctExtracted(
          archivePath: args[2] as String,
          extractDir: args[3] as String,
        );
        out = r == null ? null : <Object?>[r.model, r.vocab];
      case 3:
        final r = ModelArchiveExtractor.ensureCedExtracted(
          archivePath: args[2] as String,
          extractDir: args[3] as String,
        );
        out = r == null ? null : <Object?>[r.model, r.labels];
      case 4:
        final r = ModelArchiveExtractor.ensureStreamingExtracted(
          archivePath: args[2] as String,
          extractDir: args[3] as String,
        );
        out = r == null
            ? null
            : <Object?>[r.encoder, r.decoder, r.joiner, r.tokens];
      case 5:
        final r = ModelArchiveExtractor.ensureDolphinExtracted(
          archivePath: args[2] as String,
          extractDir: args[3] as String,
        );
        out = r == null ? null : <Object?>[r.model, r.tokens];
    }
    Isolate.exit(port, <Object?>[true, out]);
  } catch (e) {
    port.send(<Object?>[false, '$e']);
  }
}
