import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'protected_cache_service.dart';
import '../widgets/hlv_image.dart';

class ThumbnailService {
  static final ThumbnailService instance = ThumbnailService._();
  ThumbnailService._();

  Directory? _thumbnailDirOrNull;
  Directory? _protectedDirOrNull;
  Directory? _legacyProtectedDirOrNull;
  Directory? _renderCacheDirOrNull;

  Directory get _thumbnailDir => _thumbnailDirOrNull!;
  Directory get _protectedDir => _protectedDirOrNull!;
  Directory get _legacyProtectedDir => _legacyProtectedDirOrNull!;
  Directory get _renderCacheDir => _renderCacheDirOrNull!;
  bool _isInitialized = false;
  Future<void>? _initializeFuture;
  Future<int>? _migrationFuture;

  // Cache for thumbnails to avoid regenerating
  final Map<String, String> _thumbnailCache = {};

  Future<void> initialize() {
    if (_isInitialized &&
        _thumbnailDirOrNull != null &&
        _protectedDirOrNull != null &&
        _legacyProtectedDirOrNull != null &&
        _renderCacheDirOrNull != null) {
      return Future.value();
    }
    if (_isInitialized) {
      // Recovery after hot reload when newly added fields are uninitialized.
      _isInitialized = false;
      _initializeFuture = null;
    }
    return _initializeFuture ??= _initializeInternal();
  }

  Future<void> _initializeInternal() async {
    try {
      await _initializeImpl();
    } finally {
      if (!_isInitialized) {
        _initializeFuture = null;
      }
    }
  }

  Future<void> _initializeImpl() async {
    final extDir = await getExternalStorageDirectory();
    final supportDir = await getApplicationSupportDirectory();

    _thumbnailDirOrNull = Directory(
      extDir != null
          ? path.join(extDir.path, 'thumbnails')
          : path.join(supportDir.path, 'thumbnails_legacy'),
    );

    // Previous builds stored encrypted thumbnails in app-private support
    // storage. Keep this path around so existing .hlv files can be moved to
    // external storage instead of being regenerated.
    _legacyProtectedDirOrNull = Directory(
      path.join(supportDir.path, 'protected_cache', 'thumbnails'),
    );

    // Store encrypted thumbnails in app-specific external storage so they
    // survive cache cleanup and are reused across app launches.
    _protectedDirOrNull = Directory(
      extDir != null
          ? path.join(extDir.path, 'protected_cache', 'thumbnails')
          : _legacyProtectedDir.path,
    );

    final tempDir = await getTemporaryDirectory();
    _renderCacheDirOrNull = Directory(path.join(tempDir.path, 'hlv_render'));

    if (!await _thumbnailDir.exists()) {
      await _thumbnailDir.create(recursive: true);
    }
    if (!await _protectedDir.exists()) {
      await _protectedDir.create(recursive: true);
    }
    if (!await _renderCacheDir.exists()) {
      await _renderCacheDir.create(recursive: true);
    } else {
      // Wipe any leftover temporary plaintext render copies from older builds.
      try {
        await for (final entity in _renderCacheDir.list(followLinks: false)) {
          await entity.delete(recursive: true);
        }
      } catch (_) {}
    }

    await _migrateProtectedCacheToExternalStorage();

    _isInitialized = true;
    debugPrint(
      '📸 Protected thumbnail cache initialized: ${_protectedDir.path}',
    );

    // Automatically detect and convert existing legacy plaintext thumbnails to .hlv.
    _migrationFuture ??= migrateLegacyThumbnailsToHlv();
  }

  /// Moves encrypted `.hlv` thumbnails from the old app-private support
  /// directory into app-specific external storage. Existing files are copied,
  /// never re-encoded, so cached thumbnails are not generated again.
  Future<void> _migrateProtectedCacheToExternalStorage() async {
    if (_protectedDir.path == _legacyProtectedDir.path) return;

    try {
      if (!await _legacyProtectedDir.exists()) return;
      if (!await _protectedDir.exists()) {
        await _protectedDir.create(recursive: true);
      }

      int migrated = 0;
      await for (final entity in _legacyProtectedDir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.toLowerCase().endsWith('.hlv')) continue;

        final target = File(
          path.join(_protectedDir.path, path.basename(entity.path)),
        );
        try {
          if (!await target.exists()) {
            await entity.copy(target.path);
          }
          if (await target.exists()) {
            await entity.delete();
            migrated++;
          }
        } catch (e) {
          debugPrint('⚠️ .hlv migration skipped for ${entity.path}: $e');
        }
      }

      // Remove the old directory only when it is completely empty.
      try {
        if (await _legacyProtectedDir.list().isEmpty) {
          await _legacyProtectedDir.delete();
        }
      } catch (_) {}

      if (migrated > 0) {
        debugPrint('📦 Migrated $migrated .hlv thumbnails to external storage');
      }
    } catch (e) {
      debugPrint('⚠️ Error migrating .hlv thumbnails to external storage: $e');
    }
  }

  String _hashKey(String filePath) =>
      md5.convert(utf8.encode(filePath)).toString();

  File _hlvFileForKey(String key) =>
      File(path.join(_protectedDir.path, '$key.hlv'));

  File _legacyHlvFileForKey(String key) =>
      File(path.join(_legacyProtectedDir.path, '$key.hlv'));

  /// Returns the existing `.hlv` file for [key], moving a copy from the old
  /// app-private location to external storage when needed.
  Future<File?> _existingHlvFile(String key) async {
    final current = _hlvFileForKey(key);
    if (await current.exists()) return current;

    final legacy = _legacyHlvFileForKey(key);
    if (legacy.path == current.path || !await legacy.exists()) return null;

    try {
      await current.parent.create(recursive: true);
      await legacy.copy(current.path);
      try {
        await legacy.delete();
      } catch (_) {}
      return current;
    } catch (e) {
      debugPrint('⚠️ Could not migrate .hlv $key to external storage: $e');
      return await legacy.exists() ? legacy : null;
    }
  }

  /// Scans the legacy plaintext `thumbnails/` directory, encrypts each
  /// `.jpg`/`.jpeg`/`.png` file into `.hlv` inside app-private storage, and
  /// removes the old plaintext file only after the encrypted write succeeds.
  Future<int> migrateLegacyThumbnailsToHlv() async {
    int migrated = 0;
    try {
      if (!await _thumbnailDir.exists()) return 0;
      await for (final entity in _thumbnailDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final ext = path.extension(entity.path).toLowerCase();
        if (ext != '.jpg' && ext != '.jpeg' && ext != '.png') continue;

        final key = path.basenameWithoutExtension(entity.path);
        final hlvFile = _hlvFileForKey(key);
        try {
          if (!await hlvFile.exists()) {
            final bytes = await entity.readAsBytes();
            if (bytes.isEmpty) continue;
            await ProtectedCacheService.instance.writeFile(
              file: hlvFile,
              plaintext: bytes,
              kind: 'cover',
              mediaId: key,
              index: 0,
            );
          }
          if (await hlvFile.exists()) {
            await entity.delete();
            migrated++;
          }
        } catch (e) {
          debugPrint(
            '⚠️ Legacy thumbnail migration skipped for ${entity.path}: $e',
          );
        }
      }
      if (migrated > 0) {
        debugPrint('🔐 Migrated $migrated legacy thumbnails to encrypted .hlv');
      }
    } catch (e) {
      debugPrint('⚠️ Error scanning legacy thumbnails: $e');
    }
    return migrated;
  }

  Future<String?> _materializeRenderFile(
    String key,
    Uint8List bytes, {
    String ext = 'jpg',
  }) async {
    // Pure .hlv mode: never write decrypted plaintext images to disk.
    // Callers render .hlv paths directly in RAM via HlvImage.
    return _hlvFileForKey(key).path;
  }

  Future<String?> _saveAndRenderProtected(
    String key,
    Uint8List bytes, {
    String ext = 'png',
    String kind = 'cover',
    int index = 0,
  }) async {
    if (bytes.isEmpty) return null;
    final hlvFile = _hlvFileForKey(key);
    await ProtectedCacheService.instance.writeFile(
      file: hlvFile,
      plaintext: bytes,
      kind: kind,
      mediaId: key,
      index: index,
    );
    return hlvFile.path;
  }

  Future<Uint8List?> _readOrMigrateProtectedBytes(String filePath) async {
    final key = _hashKey(filePath);
    final hlvFile = await _existingHlvFile(key) ?? _hlvFileForKey(key);

    // 1. Prefer existing encrypted .hlv container.
    final decrypted = await ProtectedCacheService.instance.readFile(
      file: hlvFile,
      kind: 'cover',
      mediaId: key,
      index: 0,
    );
    if (decrypted != null && decrypted.isNotEmpty) {
      return decrypted;
    }

    // 2. Fallback: detect and auto-convert legacy plaintext thumbnail if present.
    for (final ext in const ['jpg', 'jpeg', 'png']) {
      final legacyFile = File(_generateThumbnailPath(filePath, ext));
      if (!await legacyFile.exists()) continue;
      final bytes = await legacyFile.readAsBytes();
      if (bytes.isEmpty) continue;
      await ProtectedCacheService.instance.writeFile(
        file: hlvFile,
        plaintext: bytes,
        kind: 'cover',
        mediaId: key,
        index: 0,
      );
      if (await hlvFile.exists()) {
        try {
          await legacyFile.delete();
        } catch (_) {}
      }
      return bytes;
    }
    return null;
  }

  String _generateThumbnailPath(String filePath, String extension) {
    final hash = md5.convert(utf8.encode(filePath)).toString();
    return path.join(_thumbnailDir.path, '$hash.$extension');
  }

  // ============================================================
  // VIDEO THUMBNAIL METHODS (Using FFmpeg)
  // ============================================================

  /// Generate video thumbnail using FFmpeg
  Future<String?> generateVideoThumbnail(
    String videoPath, {
    int width = 256,
    int height = 256,
    int quality = 75,
    double timePosition = 1.0, // seconds
  }) async {
    await initialize();

    try {
      final key = _hashKey(videoPath);

      // Check in-memory render path cache first
      if (_thumbnailCache.containsKey(videoPath)) {
        final cachedPath = _thumbnailCache[videoPath]!;
        if (await File(cachedPath).exists()) {
          return cachedPath;
        }
      }

      // Check encrypted .hlv cache (or auto-migrate legacy plaintext thumbnail)
      final existingBytes = await _readOrMigrateProtectedBytes(videoPath);
      if (existingBytes != null) {
        final renderPath = await _materializeRenderFile(key, existingBytes);
        if (renderPath != null) {
          _thumbnailCache[videoPath] = renderPath;
          return renderPath;
        }
      }

      debugPrint('🎬 Generating video thumbnail with FFmpeg for: $videoPath');

      // Stage FFmpeg output in temporary directory, then encrypt to .hlv immediately.
      final stagedPath = path.join(
        _renderCacheDir.path,
        'stage_${key}_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );
      final ffmpegQuality = ((100 - quality) * 31 / 100).round().clamp(2, 31);

      final command =
          '-ss $timePosition '
          '-i "$videoPath" '
          '-vframes 1 '
          '-vf "scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2:white" '
          '-q:v $ffmpegQuality '
          '-y "$stagedPath"';

      debugPrint('📹 FFmpeg command: ffmpeg $command');

      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final stagedFile = File(stagedPath);

      if (ReturnCode.isSuccess(returnCode) && await stagedFile.exists()) {
        final bytes = await stagedFile.readAsBytes();
        try {
          await stagedFile.delete();
        } catch (_) {}
        if (bytes.isNotEmpty) {
          await ProtectedCacheService.instance.writeFile(
            file: _hlvFileForKey(key),
            plaintext: bytes,
            kind: 'cover',
            mediaId: key,
            index: 0,
          );
          final renderPath = await _materializeRenderFile(key, bytes);
          if (renderPath != null) {
            _thumbnailCache[videoPath] = renderPath;
            debugPrint(
              '✅ Encrypted video thumbnail (.hlv) generated for: $videoPath',
            );
            return renderPath;
          }
        }
      } else {
        if (await stagedFile.exists()) {
          try {
            await stagedFile.delete();
          } catch (_) {}
        }
        final logs = await session.getAllLogsAsString();
        debugPrint('❌ FFmpeg failed with code: $returnCode');
        debugPrint('📋 FFmpeg logs: $logs');

        // Try alternative approach - thumbnail from first frame
        final fallbackPath = await _generateThumbnailFallback(
          videoPath,
          stagedPath,
          width,
          height,
        );
        if (fallbackPath != null && await File(fallbackPath).exists()) {
          final fbFile = File(fallbackPath);
          final bytes = await fbFile.readAsBytes();
          try {
            await fbFile.delete();
          } catch (_) {}
          if (bytes.isNotEmpty) {
            await ProtectedCacheService.instance.writeFile(
              file: _hlvFileForKey(key),
              plaintext: bytes,
              kind: 'cover',
              mediaId: key,
              index: 0,
            );
            final renderPath = await _materializeRenderFile(key, bytes);
            if (renderPath != null) {
              _thumbnailCache[videoPath] = renderPath;
              return renderPath;
            }
          }
        }
      }
    } catch (e, stackTrace) {
      debugPrint('❌ Error generating video thumbnail: $e');
      debugPrint('📚 Stack trace: $stackTrace');
    }
    return null;
  }

  // ============================================================
  // AUDIO ARTWORK METHODS (Using FFmpeg)
  // ============================================================

  /// Extracts embedded cover art from an audio file into the encrypted
  /// thumbnail cache (.hlv), keyed by the audio path. Returns the cached
  /// artwork path, or null when the file has no embedded artwork.
  Future<String?> generateAudioArtwork(String audioPath) async {
    await initialize();

    try {
      final key = _hashKey(audioPath);

      final cachedPath = _thumbnailCache[audioPath];
      if (cachedPath != null && await File(cachedPath).exists()) {
        return cachedPath;
      }

      final existingBytes = await _readOrMigrateProtectedBytes(audioPath);
      if (existingBytes != null) {
        final renderPath = await _materializeRenderFile(key, existingBytes);
        if (renderPath != null) {
          _thumbnailCache[audioPath] = renderPath;
          return renderPath;
        }
      }

      final stagedPath = path.join(
        _renderCacheDir.path,
        'stage_${key}_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );

      // Map only the first video stream: embedded covers are attached-picture
      // streams, and without -map ffmpeg would refuse to write audio into jpg.
      final command =
          '-i "$audioPath" '
          '-map 0:v:0 -frames:v 1 '
          '-vf "scale=512:512:force_original_aspect_ratio=decrease" '
          '-q:v 3 '
          '-y "$stagedPath"';

      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final stagedFile = File(stagedPath);

      if (ReturnCode.isSuccess(returnCode) && await stagedFile.exists()) {
        final bytes = await stagedFile.readAsBytes();
        try {
          await stagedFile.delete();
        } catch (_) {}
        if (bytes.isNotEmpty) {
          await ProtectedCacheService.instance.writeFile(
            file: _hlvFileForKey(key),
            plaintext: bytes,
            kind: 'cover',
            mediaId: key,
            index: 0,
          );
          final renderPath = await _materializeRenderFile(key, bytes);
          if (renderPath != null) {
            _thumbnailCache[audioPath] = renderPath;
            debugPrint('✅ Encrypted audio artwork (.hlv) for: $audioPath');
            return renderPath;
          }
        }
      } else if (await stagedFile.exists()) {
        try {
          await stagedFile.delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('❌ Error extracting audio artwork: $e');
    }
    return null;
  }

  Future<Uint8List?> generateVideoThumbnailBytes(
    String videoPath, {
    int width = 256,
    int height = 256,
    int quality = 75,
    double timePosition = 1.0, // seconds
  }) async {
    try {
      final thumbnailPath = await generateVideoThumbnail(
        videoPath,
        width: width,
        height: height,
        quality: quality,
        timePosition: timePosition,
      );

      if (thumbnailPath == null) {
        debugPrint('❌ Thumbnail path is null');
        return null;
      }

      final file = File(thumbnailPath);

      if (!await file.exists()) {
        debugPrint('❌ Thumbnail file does not exist at: $thumbnailPath');
        return null;
      }

      final bytes = await file.readAsBytes();
      return bytes;
    } catch (e, stackTrace) {
      debugPrint('❌ Error generating thumbnail bytes: $e');
      debugPrint('📚 Stack trace: $stackTrace');
      return null;
    }
  }

  /// Fallback method if first approach fails
  Future<String?> _generateThumbnailFallback(
    String videoPath,
    String thumbnailPath,
    int width,
    int height,
  ) async {
    try {
      debugPrint('🔄 Trying fallback thumbnail generation...');

      // Try without seeking (from beginning)
      final command =
          '-i "$videoPath" '
          '-vframes 1 '
          '-vf "scale=$width:$height:force_original_aspect_ratio=decrease" '
          '-y "$thumbnailPath"';

      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode) &&
          await File(thumbnailPath).exists()) {
        _thumbnailCache[videoPath] = thumbnailPath;
        debugPrint('✅ Video thumbnail generated (fallback): $thumbnailPath');
        return thumbnailPath;
      }
    } catch (e) {
      debugPrint('❌ Fallback also failed: $e');
    }
    return null;
  }

  /// Generate video thumbnail at specific time
  Future<String?> generateVideoThumbnailAtTime(
    String videoPath, {
    required Duration time,
    int width = 256,
    int height = 256,
    int quality = 75,
  }) async {
    await initialize();

    try {
      final timeStr = _formatDuration(time);
      final key = _hashKey('${videoPath}_$timeStr');
      final existingHlv = await _existingHlvFile(key);
      if (existingHlv != null) {
        return existingHlv.path;
      }

      debugPrint(
        '🎬 Generating encrypted thumbnail (.hlv) at $timeStr for: $videoPath',
      );

      if (!await _renderCacheDir.exists()) {
        await _renderCacheDir.create(recursive: true);
      }
      final stagedPath = path.join(
        _renderCacheDir.path,
        'stage_${key}_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );
      final ffmpegQuality = ((100 - quality) * 31 / 100).round().clamp(2, 31);

      final command =
          '-ss $timeStr '
          '-i "$videoPath" '
          '-vframes 1 '
          '-vf "scale=$width:$height:force_original_aspect_ratio=decrease" '
          '-q:v $ffmpegQuality '
          '-y "$stagedPath"';

      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final stagedFile = File(stagedPath);

      if (ReturnCode.isSuccess(returnCode) && await stagedFile.exists()) {
        final bytes = await stagedFile.readAsBytes();
        try {
          await stagedFile.delete();
        } catch (_) {}
        if (bytes.isNotEmpty) {
          final hlvPath = await _saveAndRenderProtected(key, bytes, ext: 'jpg');
          if (hlvPath != null) {
            debugPrint('✅ Encrypted thumbnail (.hlv) at $timeStr generated');
            return hlvPath;
          }
        }
      } else if (await stagedFile.exists()) {
        try {
          await stagedFile.delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('❌ Error generating thumbnail at time: $e');
    }
    return null;
  }

  /// Generate multiple thumbnails from video (for preview)
  Future<List<String>> generateVideoThumbnailStrip(
    String videoPath, {
    int count = 10,
    int width = 128,
    int height = 72,
  }) async {
    await initialize();

    final thumbnails = <String>[];

    try {
      // Get video duration first
      final duration = await getVideoDuration(videoPath);
      if (duration == null || duration.inSeconds <= 0) {
        debugPrint('❌ Could not get video duration');
        return thumbnails;
      }

      final interval = duration.inMilliseconds / (count + 1);

      debugPrint(
        '📹 Generating $count thumbnails for video (duration: ${duration.inSeconds}s)',
      );

      for (int i = 1; i <= count; i++) {
        final time = Duration(milliseconds: (interval * i).round());
        final thumbnail = await generateVideoThumbnailAtTime(
          videoPath,
          time: time,
          width: width,
          height: height,
        );
        if (thumbnail != null) {
          thumbnails.add(thumbnail);
        }
      }

      debugPrint('✅ Generated ${thumbnails.length}/$count thumbnails');
    } catch (e) {
      debugPrint('❌ Error generating thumbnail strip: $e');
    }

    return thumbnails;
  }

  /// Get video duration using FFmpeg
  Future<Duration?> getVideoDuration(String videoPath) async {
    try {
      final command = '-i "$videoPath" -hide_banner';

      final session = await FFmpegKit.execute(command);
      final logs = await session.getAllLogsAsString();

      // Parse duration from logs
      final durationRegex = RegExp(
        r'Duration: (\d{2}):(\d{2}):(\d{2})\.(\d{2})',
      );
      final match = durationRegex.firstMatch(logs ?? '');

      if (match != null) {
        final hours = int.parse(match.group(1)!);
        final minutes = int.parse(match.group(2)!);
        final seconds = int.parse(match.group(3)!);
        final centiseconds = int.parse(match.group(4)!);

        return Duration(
          hours: hours,
          minutes: minutes,
          seconds: seconds,
          milliseconds: centiseconds * 10,
        );
      }
    } catch (e) {
      debugPrint('❌ Error getting video duration: $e');
    }
    return null;
  }

  /// Get video info using FFmpeg
  Future<Map<String, dynamic>?> getVideoInfo(String videoPath) async {
    try {
      final command = '-i "$videoPath" -hide_banner';

      final session = await FFmpegKit.execute(command);
      final logs = await session.getAllLogsAsString() ?? '';

      final info = <String, dynamic>{};

      // Parse duration
      final durationMatch = RegExp(
        r'Duration: (\d{2}:\d{2}:\d{2}\.\d{2})',
      ).firstMatch(logs);
      if (durationMatch != null) {
        info['duration'] = durationMatch.group(1);
      }

      // Parse video stream info
      final videoMatch = RegExp(
        r'Stream #\d+:\d+.*Video: (\w+).*, (\d+)x(\d+)',
      ).firstMatch(logs);
      if (videoMatch != null) {
        info['codec'] = videoMatch.group(1);
        info['width'] = int.tryParse(videoMatch.group(2) ?? '');
        info['height'] = int.tryParse(videoMatch.group(3) ?? '');
      }

      // Parse fps
      final fpsMatch = RegExp(r'(\d+(?:\.\d+)?)\s*fps').firstMatch(logs);
      if (fpsMatch != null) {
        info['fps'] = double.tryParse(fpsMatch.group(1) ?? '');
      }

      // Parse bitrate
      final bitrateMatch = RegExp(r'bitrate:\s*(\d+)\s*kb/s').firstMatch(logs);
      if (bitrateMatch != null) {
        info['bitrate'] = int.tryParse(bitrateMatch.group(1) ?? '');
      }

      // Parse audio info
      final audioMatch = RegExp(
        r'Stream #\d+:\d+.*Audio: (\w+)',
      ).firstMatch(logs);
      if (audioMatch != null) {
        info['audioCodec'] = audioMatch.group(1);
      }

      return info;
    } catch (e) {
      debugPrint('❌ Error getting video info: $e');
      return null;
    }
  }

  /// Generate animated GIF from video
  Future<String?> generateVideoGif(
    String videoPath, {
    Duration startTime = Duration.zero,
    Duration duration = const Duration(seconds: 3),
    int width = 320,
    int fps = 10,
  }) async {
    await initialize();

    try {
      final gifPath = _generateThumbnailPath(
        '${videoPath}_gif_${startTime.inSeconds}',
        'gif',
      );

      if (await File(gifPath).exists()) {
        return gifPath;
      }

      debugPrint('🎞️ Generating GIF from video...');

      final startStr = _formatDuration(startTime);
      final durationStr = duration.inSeconds.toString();

      // Generate palette first for better quality
      final palettePath = path.join(_thumbnailDir.path, 'palette.png');

      final paletteCommand =
          '-ss $startStr '
          '-t $durationStr '
          '-i "$videoPath" '
          '-vf "fps=$fps,scale=$width:-1:flags=lanczos,palettegen" '
          '-y "$palettePath"';

      var session = await FFmpegKit.execute(paletteCommand);
      var returnCode = await session.getReturnCode();

      if (!ReturnCode.isSuccess(returnCode)) {
        debugPrint('❌ Failed to generate palette');
        return null;
      }

      // Generate GIF using palette
      final gifCommand =
          '-ss $startStr '
          '-t $durationStr '
          '-i "$videoPath" '
          '-i "$palettePath" '
          '-lavfi "fps=$fps,scale=$width:-1:flags=lanczos[x];[x][1:v]paletteuse" '
          '-y "$gifPath"';

      session = await FFmpegKit.execute(gifCommand);
      returnCode = await session.getReturnCode();

      // Clean up palette
      try {
        await File(palettePath).delete();
      } catch (_) {}

      if (ReturnCode.isSuccess(returnCode) && await File(gifPath).exists()) {
        debugPrint('✅ GIF generated: $gifPath');
        return gifPath;
      }
    } catch (e) {
      debugPrint('❌ Error generating GIF: $e');
    }
    return null;
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = twoDigits(duration.inHours);
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    final milliseconds = (duration.inMilliseconds.remainder(1000) / 10).round();
    return '$hours:$minutes:$seconds.${twoDigits(milliseconds)}';
  }

  // ============================================================
  // PDF THUMBNAIL METHODS
  // ============================================================

  static const MethodChannel _pdfChannel = MethodChannel(
    'com.slideup.mediaplayer/pdf_thumbnail',
  );

  /// Renders a real PDF page thumbnail via native Android `PdfRenderer` on a
  /// background thread, returning JPEG bytes (zero plaintext temp files).
  Future<Uint8List?> _renderPdfPageNative(
    String pdfPath, {
    int pageIndex = 0,
    int width = 256,
    int height = 256,
    int quality = 75,
  }) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _pdfChannel.invokeMethod<Uint8List>('renderPage', {
        'path': pdfPath,
        'pageIndex': pageIndex,
        'width': width,
        'height': height,
        'quality': quality,
      });
    } catch (e) {
      debugPrint('⚠️ Native PDF thumbnail failed: $e');
      return null;
    }
  }

  /// Generate PDF thumbnail using native Android PdfRenderer (JPEG q=75 -> .hlv)
  Future<String?> generatePdfThumbnail(String pdfPath) async {
    await initialize();

    try {
      final key = _hashKey(pdfPath);

      // Check in-memory render cache first
      if (_thumbnailCache.containsKey(pdfPath)) {
        final cachedPath = _thumbnailCache[pdfPath]!;
        if (await File(cachedPath).exists()) {
          return cachedPath;
        }
      }

      // Check encrypted .hlv cache (or auto-migrate legacy plaintext thumbnail)
      final existingBytes = await _readOrMigrateProtectedBytes(pdfPath);
      if (existingBytes != null) {
        final ext =
            existingBytes.length >= 2 &&
                existingBytes[0] == 0xFF &&
                existingBytes[1] == 0xD8
            ? 'jpg'
            : 'png';
        final renderPath = await _materializeRenderFile(
          key,
          existingBytes,
          ext: ext,
        );
        if (renderPath != null) {
          _thumbnailCache[pdfPath] = renderPath;
          return renderPath;
        }
      }

      debugPrint('📄 Generating real PDF thumbnail (.hlv) for: $pdfPath');

      // 1. Fast low-memory native Android PdfRenderer (returns JPEG q=75 bytes)
      final nativeBytes = await _renderPdfPageNative(
        pdfPath,
        pageIndex: 0,
        width: 256,
        height: 256,
        quality: 75,
      );
      if (nativeBytes != null && nativeBytes.isNotEmpty) {
        final renderPath = await _saveAndRenderProtected(
          key,
          nativeBytes,
          ext: 'jpg',
        );
        if (renderPath != null) {
          _thumbnailCache[pdfPath] = renderPath;
          debugPrint(
            '✅ Native encrypted PDF thumbnail (.hlv) generated for: $pdfPath',
          );
          return renderPath;
        }
      }

      // 2. Fallback placeholder if native rendering unavailable/failed
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();
      final PdfDocument document = PdfDocument(inputBytes: bytes);

      if (document.pages.count == 0) {
        document.dispose();
        return null;
      }

      final PdfPage page = document.pages[0];
      final imageBytes = await _renderPdfPageToImage(
        page,
        1,
        const Size(256, 256),
      );
      document.dispose();

      if (imageBytes.isNotEmpty) {
        final renderPath = await _saveAndRenderProtected(
          key,
          Uint8List.fromList(imageBytes),
          ext: 'png',
        );
        if (renderPath != null) {
          _thumbnailCache[pdfPath] = renderPath;
          return renderPath;
        }
      }

      return null;
    } catch (e) {
      debugPrint('❌ Error generating PDF thumbnail: $e');
      return null;
    }
  }

  /// Render PDF page to image bytes using canvas-based approach
  Future<List<int>> _renderPdfPageToImage(
    PdfPage page,
    int pageNumber,
    Size targetSize,
  ) async {
    final width = targetSize.width.toInt();
    final height = targetSize.height.toInt();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // Draw white background
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = Colors.white,
    );

    // Draw PDF page info (placeholder - full rendering would need platform channels)
    final textPainter = TextPainter(
      text: TextSpan(
        text: 'Page $pageNumber',
        style: TextStyle(
          color: Colors.grey.shade400,
          fontSize: (height * 0.15).toDouble(),
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(
        (width - textPainter.width) / 2,
        (height - textPainter.height) / 2,
      ),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);

    return byteData?.buffer.asUint8List() ?? [];
  }

  /// Generate PDF thumbnail with custom options
  Future<String?> generatePdfThumbnailWithOptions({
    required String pdfPath,
    int pageIndex = 0,
    double width = 256,
    double height = 256,
    String format = 'png',
  }) async {
    await initialize();

    try {
      final thumbnailPath = _generateThumbnailPath(
        '${pdfPath}_p${pageIndex}_${width}x$height',
        format,
      );

      // Check if thumbnail already exists
      if (await File(thumbnailPath).exists()) {
        return thumbnailPath;
      }

      debugPrint(
        '📄 Generating custom PDF thumbnail for page $pageIndex: $pdfPath',
      );

      // Load PDF document
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();
      final PdfDocument document = PdfDocument(inputBytes: bytes);

      // Check if page index is valid
      if (pageIndex >= document.pages.count || pageIndex < 0) {
        debugPrint(
          '❌ Invalid page index: $pageIndex (total pages: ${document.pages.count})',
        );
        document.dispose();
        return null;
      }

      // Get specified page
      final PdfPage page = document.pages[pageIndex];

      // Render page using canvas-based approach
      final imageBytes = await _renderPdfPageToImage(
        page,
        pageIndex + 1,
        Size(width, height),
      );

      // Save encrypted thumbnail (.hlv)
      document.dispose();
      if (imageBytes.isNotEmpty) {
        final key = _hashKey('${pdfPath}_p${pageIndex}_${width}x$height');
        final renderPath = await _saveAndRenderProtected(
          key,
          Uint8List.fromList(imageBytes),
          ext: format,
        );
        if (renderPath != null) {
          debugPrint(
            '✅ Encrypted custom PDF thumbnail (.hlv) generated for: $pdfPath',
          );
          return renderPath;
        }
      }
      return null;
    } catch (e) {
      debugPrint('❌ Error generating custom PDF thumbnail: $e');
      return null;
    }
  }

  /// Get PDF document info
  Future<Map<String, dynamic>?> getPdfInfo(String pdfPath) async {
    try {
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();
      final PdfDocument document = PdfDocument(inputBytes: bytes);

      final info = <String, dynamic>{
        'pageCount': document.pages.count,
        'title': document.documentInformation.title,
        'author': document.documentInformation.author,
        'subject': document.documentInformation.subject,
        'keywords': document.documentInformation.keywords,
        'creator': document.documentInformation.creator,
        'producer': document.documentInformation.producer,
        'creationDate': document.documentInformation.creationDate,
        'modificationDate': document.documentInformation.modificationDate,
      };

      // Get page size from first page
      if (document.pages.count > 0) {
        final firstPage = document.pages[0];
        info['pageWidth'] = firstPage.size.width;
        info['pageHeight'] = firstPage.size.height;
      }

      document.dispose();
      return info;
    } catch (e) {
      debugPrint('❌ Error getting PDF info: $e');
      return null;
    }
  }

  /// Generate multiple PDF page thumbnails
  Future<List<String>> generatePdfPageThumbnails({
    required String pdfPath,
    int maxPages = 5,
    double thumbnailWidth = 128,
    double thumbnailHeight = 128,
  }) async {
    await initialize();

    final thumbnails = <String>[];
    PdfDocument? document;

    try {
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();
      document = PdfDocument(inputBytes: bytes);

      final pageCount = document.pages.count;
      final pagesToGenerate = pageCount < maxPages ? pageCount : maxPages;

      debugPrint('📚 Generating $pagesToGenerate PDF page thumbnails');

      for (int i = 0; i < pagesToGenerate; i++) {
        try {
          final thumbnailPath = _generateThumbnailPath(
            '${pdfPath}_page_$i',
            'png',
          );

          // Check if thumbnail already exists
          if (await File(thumbnailPath).exists()) {
            thumbnails.add(thumbnailPath);
            continue;
          }

          // Get page
          final PdfPage page = document.pages[i];

          // Render to image
          final imageBytes = await _renderPdfPageToImage(
            page,
            i + 1,
            Size(thumbnailWidth, thumbnailHeight),
          );

          // Save encrypted thumbnail (.hlv)
          if (imageBytes.isNotEmpty) {
            final pageKey = _hashKey('${pdfPath}_page_$i');
            final renderPath = await _saveAndRenderProtected(
              pageKey,
              Uint8List.fromList(imageBytes),
              ext: 'png',
              index: i,
            );
            if (renderPath != null) thumbnails.add(renderPath);
          }
        } catch (e) {
          debugPrint('❌ Error generating thumbnail for page $i: $e');
        }
      }
    } catch (e) {
      debugPrint('❌ Error generating PDF page thumbnails: $e');
    } finally {
      document?.dispose();
    }

    return thumbnails;
  }

  /// Check if PDF is password protected
  Future<bool> isPdfPasswordProtected(String pdfPath) async {
    try {
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();

      try {
        final PdfDocument document = PdfDocument(inputBytes: bytes);
        document.dispose();
        return false; // If we can open it without password, it's not protected
      } catch (e) {
        final errorMessage = e.toString().toLowerCase();
        if (errorMessage.contains('password') ||
            errorMessage.contains('encrypted')) {
          return true;
        }
        rethrow;
      }
    } catch (e) {
      debugPrint('❌ Error checking PDF password protection: $e');
      return false;
    }
  }

  /// Generate PDF thumbnail with password
  Future<String?> generatePdfThumbnailWithPassword({
    required String pdfPath,
    required String password,
    int pageIndex = 0,
    double width = 256,
    double height = 256,
  }) async {
    await initialize();

    try {
      final thumbnailPath = _generateThumbnailPath(
        '${pdfPath}_protected_p$pageIndex',
        'png',
      );

      // Check if thumbnail already exists
      if (await File(thumbnailPath).exists()) {
        return thumbnailPath;
      }

      debugPrint('📄 Generating protected PDF thumbnail: $pdfPath');

      // Load PDF document with password
      final File pdfFile = File(pdfPath);
      final List<int> bytes = await pdfFile.readAsBytes();
      final PdfDocument document = PdfDocument(
        inputBytes: bytes,
        password: password,
      );

      // Check if page index is valid
      if (pageIndex >= document.pages.count || pageIndex < 0) {
        debugPrint(
          '❌ Invalid page index: $pageIndex (total pages: ${document.pages.count})',
        );
        document.dispose();
        return null;
      }

      // Get specified page
      final PdfPage page = document.pages[pageIndex];

      // Render page using canvas-based approach
      final imageBytes = await _renderPdfPageToImage(
        page,
        pageIndex + 1,
        Size(width, height),
      );

      // Save encrypted thumbnail (.hlv)
      document.dispose();
      if (imageBytes.isNotEmpty) {
        final key = _hashKey('${pdfPath}_p${pageIndex}_protected');
        final renderPath = await _saveAndRenderProtected(
          key,
          Uint8List.fromList(imageBytes),
          ext: 'png',
        );
        if (renderPath != null) {
          debugPrint(
            '✅ Encrypted protected PDF thumbnail (.hlv) generated for: $pdfPath',
          );
          return renderPath;
        }
      }
    } catch (e) {
      debugPrint('❌ Error generating protected PDF thumbnail: $e');
    }
    return null;
  }

  // ============================================================
  // IMAGE THUMBNAIL METHODS
  // ============================================================

  /// Generate image thumbnail using FFmpeg (resize)
  Future<String?> generateImageThumbnail(
    String imagePath, {
    int width = 256,
    int height = 256,
  }) async {
    await initialize();

    try {
      final key = _hashKey(imagePath);

      // Check cache first
      if (_thumbnailCache.containsKey(imagePath)) {
        final cachedPath = _thumbnailCache[imagePath]!;
        if (await File(cachedPath).exists()) {
          return cachedPath;
        }
      }

      // Check encrypted .hlv cache
      final existingHlv = await _existingHlvFile(key);
      if (existingHlv != null) {
        _thumbnailCache[imagePath] = existingHlv.path;
        return existingHlv.path;
      }

      debugPrint(
        '🖼️ Generating encrypted image thumbnail (.hlv) for: $imagePath',
      );

      if (!await _renderCacheDir.exists()) {
        await _renderCacheDir.create(recursive: true);
      }
      final stagedPath = path.join(
        _renderCacheDir.path,
        'stage_${key}_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );

      // Use FFmpeg to resize image into temporary staging file
      final command =
          '-i "$imagePath" '
          '-vf "scale=$width:$height:force_original_aspect_ratio=decrease" '
          '-q:v 2 '
          '-y "$stagedPath"';

      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final stagedFile = File(stagedPath);

      if (ReturnCode.isSuccess(returnCode) && await stagedFile.exists()) {
        final bytes = await stagedFile.readAsBytes();
        try {
          await stagedFile.delete();
        } catch (_) {}
        if (bytes.isNotEmpty) {
          final hlvPath = await _saveAndRenderProtected(key, bytes, ext: 'jpg');
          if (hlvPath != null) {
            _thumbnailCache[imagePath] = hlvPath;
            debugPrint('✅ Encrypted image thumbnail (.hlv) generated');
            return hlvPath;
          }
        }
      } else if (await stagedFile.exists()) {
        try {
          await stagedFile.delete();
        } catch (_) {}
      }

      // Fallback to original if FFmpeg fails
      _thumbnailCache[imagePath] = imagePath;
      return imagePath;
    } catch (e) {
      debugPrint('❌ Error generating image thumbnail: $e');
      return imagePath;
    }
  }

  // ============================================================
  // GENERAL METHODS
  // ============================================================

  /// Get thumbnail for any supported file type
  Future<String?> getThumbnail(String filePath) async {
    final extension = path.extension(filePath).toLowerCase();

    // Video extensions
    if ([
      '.mp4',
      '.mkv',
      '.avi',
      '.mov',
      '.wmv',
      '.flv',
      '.webm',
      '.m4v',
      '.3gp',
      '.ts',
    ].contains(extension)) {
      return await generateVideoThumbnail(filePath);
    }

    // PDF extension
    if (extension == '.pdf') {
      return await generatePdfThumbnail(filePath);
    }

    // Image extensions
    if ([
      '.jpg',
      '.jpeg',
      '.png',
      '.gif',
      '.bmp',
      '.webp',
    ].contains(extension)) {
      return await generateImageThumbnail(filePath);
    }

    return null;
  }

  /// Clear specific file from cache
  void clearFromCache(String filePath) {
    _thumbnailCache.remove(filePath);
  }

  /// Clear all cached thumbnails (encrypted .hlv, temp render files, and legacy)
  Future<void> clearCache() async {
    await initialize();

    try {
      final seen = <String>{};
      for (final dir in [
        _protectedDir,
        _legacyProtectedDir,
        _renderCacheDir,
        _thumbnailDir,
      ]) {
        if (!seen.add(dir.path)) continue;
        try {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        } catch (e) {
          debugPrint('⚠️ Could not delete cache dir ${dir.path}: $e');
        }
      }
      await _protectedDir.create(recursive: true);
      await _renderCacheDir.create(recursive: true);
      await _thumbnailDir.create(recursive: true);
      _thumbnailCache.clear();
      HlvImage.clearMemoryCache();
      debugPrint('🧹 Thumbnail cache cleared');
    } catch (e) {
      debugPrint('❌ Error clearing thumbnail cache: $e');
    }
  }

  List<Directory> _storedCacheDirs() {
    final seen = <String>{};
    final dirs = <Directory>[];
    for (final dir in [_protectedDir, _legacyProtectedDir, _thumbnailDir]) {
      if (seen.add(dir.path)) dirs.add(dir);
    }
    return dirs;
  }

  /// Get cache size (encrypted .hlv storage)
  Future<int> getCacheSize() async {
    await initialize();

    int totalSize = 0;
    try {
      for (final dir in _storedCacheDirs()) {
        if (await dir.exists()) {
          await for (final entity in dir.list(recursive: true)) {
            if (entity is File) {
              final stat = await entity.stat();
              totalSize += stat.size;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('❌ Error calculating cache size: $e');
    }
    return totalSize;
  }

  /// Get cache info
  Future<Map<String, dynamic>> getCacheInfo() async {
    await initialize();

    int fileCount = 0;
    int totalSize = 0;

    try {
      for (final dir in _storedCacheDirs()) {
        if (await dir.exists()) {
          await for (final entity in dir.list(recursive: true)) {
            if (entity is File) {
              fileCount++;
              final stat = await entity.stat();
              totalSize += stat.size;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('❌ Error getting cache info: $e');
    }

    return {
      'fileCount': fileCount,
      'totalSize': totalSize,
      'cachePath': _protectedDir.path,
      'memoryCache': _thumbnailCache.length,
    };
  }

  /// Format file size for display
  static String formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}
