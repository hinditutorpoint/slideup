import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../services/media_work_scheduler.dart';
import '../../../services/protected_cache_service.dart';
import 'playback_activity.dart';

enum StoryboardStatus { idle, running, done, error }

class StoryboardTaskState {
  final int done;
  final int total;
  final StoryboardStatus status;

  const StoryboardTaskState({
    this.done = 0,
    this.total = StoryboardService.frameCount,
    this.status = StoryboardStatus.idle,
  });

  bool get isRunning => status == StoryboardStatus.running;
  bool get isReady => status == StoryboardStatus.done;
}

class _StoryboardJob {
  final String videoPath;
  final Duration duration;
  final Completer<bool> completer;

  _StoryboardJob({
    required this.videoPath,
    required this.duration,
    required this.completer,
  });
}

/// Generates and caches seek-preview storyboard frames (12 x 160x90 JPEG)
/// mirroring the desktop Tauri implementation (`useStoryboardTask` / `metadata::video`).
///
/// A single serialized worker ensures only one FFmpeg storyboard job runs at a
/// time so playback stays smooth. Frames are persisted in app-specific
/// external storage (falling back to app-private support storage) as encrypted
/// `.hlv` files and loaded into an in-memory map for zero-latency scrubbing.
class StoryboardService {
  StoryboardService._();
  static final StoryboardService instance = StoryboardService._();

  static const int frameCount = 12;
  static const int thumbWidth = 160;
  static const int thumbHeight = 90;
  static const int _maxMemoryVideos = 6;

  final Map<String, List<Uint8List?>> _frameCache = {};
  final Map<String, ValueNotifier<StoryboardTaskState>> _stateNotifiers = {};
  _StoryboardJob? _activeJob;
  Timer? _pauseDebounce;
  String? _pauseRequestKey;
  bool _started = false;
  Directory? _rootDir;
  Future<Directory>? _rootFuture;

  ValueNotifier<StoryboardTaskState> stateFor(String videoPath) {
    final key = _cacheKey(videoPath);
    return _stateNotifiers.putIfAbsent(
      key,
      () => ValueNotifier<StoryboardTaskState>(const StoryboardTaskState()),
    );
  }

  /// Returns true when the video path points to a local filesystem file that
  /// can be probed safely by FFmpeg without stalling on network streams.
  bool isSupportedLocalPath(String videoPath) {
    if (videoPath.isEmpty) return false;
    final lower = videoPath.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('rtmp://') ||
        lower.startsWith('rtsp://') ||
        lower.startsWith('udp://') ||
        lower.startsWith('content://')) {
      return false;
    }
    try {
      return File(videoPath).existsSync();
    } catch (_) {
      return false;
    }
  }

  String _cacheKey(String videoPath) =>
      sha256.convert(utf8.encode(videoPath)).toString();

  Future<Directory> _storyboardRoot() {
    final existing = _rootDir;
    if (existing != null) return Future.value(existing);
    return _rootFuture ??= _initStoryboardRoot();
  }

  Future<Directory> _initStoryboardRoot() async {
    try {
      final extDir = await getExternalStorageDirectory();
      final supportDir = await getApplicationSupportDirectory();
      final legacyDir = Directory(p.join(supportDir.path, 'storyboards'));

      final root = extDir != null
          ? Directory(p.join(extDir.path, 'storyboards'))
          : legacyDir;
      if (!await root.exists()) {
        await root.create(recursive: true);
      }

      if (root.path != legacyDir.path) {
        await _migrateLegacyStoryboards(legacyDir, root);
      }

      _rootDir = root;
      return root;
    } catch (e) {
      _rootFuture = null;
      rethrow;
    }
  }

  /// Copies previously cached `.hlv` storyboard folders from app-private
  /// support storage to app-specific external storage so they are reused
  /// instead of being generated again.
  Future<void> _migrateLegacyStoryboards(
    Directory legacyDir,
    Directory root,
  ) async {
    try {
      if (!await legacyDir.exists()) return;

      await for (final entity in legacyDir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        final targetDir = Directory(p.join(root.path, name));
        if (entity is! Directory) continue;

        try {
          if (!await targetDir.exists()) {
            await targetDir.create(recursive: true);
          }
          await for (final child in entity.list(followLinks: false)) {
            if (child is! File) continue;
            final dest = File(p.join(targetDir.path, p.basename(child.path)));
            if (!await dest.exists()) {
              await child.copy(dest.path);
            }
            if (await dest.exists()) {
              await child.delete();
            }
          }
          if (await entity.list().isEmpty) {
            await entity.delete();
          }
        } catch (e) {
          debugPrint('⚠️ Storyboard migration skipped for ${entity.path}: $e');
        }
      }

      try {
        if (await legacyDir.list().isEmpty) {
          await legacyDir.delete();
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('⚠️ Error migrating storyboards to external storage: $e');
    }
  }

  Future<Directory> _storyboardDir(String videoPath) async {
    final root = await _storyboardRoot();
    return Directory(p.join(root.path, _cacheKey(videoPath)));
  }

  /// Returns true if all 12 encrypted `.hlv` cached frames exist.
  Future<bool> hasStoryboard(String videoPath) async {
    final key = _cacheKey(videoPath);
    if (_frameCache.containsKey(key)) return true;
    final dir = await _storyboardDir(videoPath);
    if (!await dir.exists()) return false;
    for (int i = 0; i < frameCount; i++) {
      final f = File(
        p.join(dir.path, 'frame_${i.toString().padLeft(2, '0')}.hlv'),
      );
      if (!await f.exists()) return false;
    }
    return true;
  }

  /// Decrypts cached `.hlv` storyboard frames into memory (if present).
  /// Returns true when all frames are ready for instant lookup.
  Future<bool> loadFromDisk(String videoPath) async {
    final key = _cacheKey(videoPath);
    if (_frameCache.containsKey(key)) {
      stateFor(videoPath).value = const StoryboardTaskState(
        done: frameCount,
        total: frameCount,
        status: StoryboardStatus.done,
      );
      return true;
    }

    final dir = await _storyboardDir(videoPath);
    if (!await dir.exists()) return false;

    final frames = <Uint8List?>[];
    int validCount = 0;
    for (int i = 0; i < frameCount; i++) {
      final padded = i.toString().padLeft(2, '0');
      final file = File(p.join(dir.path, 'frame_$padded.hlv'));
      final legacyJpg = File(p.join(dir.path, 'frame_$padded.jpg'));

      // Auto-migrate legacy plaintext JPEG frames into encrypted .hlv.
      if (await legacyJpg.exists()) {
        try {
          if (!await file.exists()) {
            final legacyBytes = await legacyJpg.readAsBytes();
            if (legacyBytes.isNotEmpty) {
              await ProtectedCacheService.instance.writeFile(
                file: file,
                plaintext: legacyBytes,
                kind: 'storyboard',
                mediaId: key,
                index: i,
              );
            }
          }
          if (await file.exists()) {
            await legacyJpg.delete();
          }
        } catch (e) {
          debugPrint('⚠️ Legacy storyboard frame migration failed: $e');
        }
      }

      final bytes = await ProtectedCacheService.instance.readFile(
        file: file,
        kind: 'storyboard',
        mediaId: key,
        index: i,
      );
      if (bytes != null && bytes.isNotEmpty) {
        frames.add(bytes);
        validCount++;
      } else {
        frames.add(null);
      }
    }

    if (validCount == 0) return false;
    _putInMemoryCache(key, frames);
    stateFor(videoPath).value = StoryboardTaskState(
      done: validCount,
      total: frameCount,
      status: validCount >= frameCount
          ? StoryboardStatus.done
          : StoryboardStatus.idle,
    );
    return validCount >= frameCount;
  }

  /// Ensures storyboard is loaded from cache, or queues generation if missing.
  Future<void> ensureStoryboard({
    required String videoPath,
    required Duration duration,
  }) async {
    if (!isSupportedLocalPath(videoPath) || duration.inMilliseconds <= 0) {
      return;
    }

    final loaded = await loadFromDisk(videoPath);
    if (loaded) return;

    final current = stateFor(videoPath).value;
    if (current.isRunning || current.isReady) return;

    await generate(videoPath: videoPath, duration: duration);
  }

  static const String _schedulerPrefix = 'storyboard:';

  /// Subscribes to playback activity once. Storyboard generation is paused
  /// while video plays and starts three seconds after a real pause.
  void ensureStarted() {
    if (_started) return;
    _started = true;
    PlaybackActivityBus.instance.activity.addListener(_onPlaybackActivity);
    _onPlaybackActivity();
  }

  void _onPlaybackActivity() {
    final activity = PlaybackActivityBus.instance.activity.value;
    MediaWorkScheduler.instance.setPlaybackState(
      isPlaying: activity.isPlaying,
      videoPath: activity.videoPath,
    );

    if (activity.isPlaying) {
      _pauseDebounce?.cancel();
      _pauseDebounce = null;
      return;
    }
    if (!isSupportedLocalPath(activity.videoPath) ||
        activity.duration.inMilliseconds <= 0) {
      return;
    }
    final requestKey =
        '${activity.videoPath}|${activity.duration.inMilliseconds}';
    if (_pauseRequestKey == requestKey) return;
    _pauseRequestKey = requestKey;
    _pauseDebounce?.cancel();
    _pauseDebounce = Timer(const Duration(seconds: 3), () {
      final current = PlaybackActivityBus.instance.activity.value;
      if (current.isPlaying ||
          current.videoPath != activity.videoPath ||
          current.duration.inMilliseconds <= 0) {
        return;
      }
      unawaited(
        ensureStoryboard(
          videoPath: current.videoPath,
          duration: current.duration,
        ),
      );
    });
  }

  /// Cancels queued storyboard jobs and asks the running one to stop before
  /// its next frame. Called when playback resumes or a seek-bar drag ends.
  void cancelPending() {
    MediaWorkScheduler.instance.cancelByPrefix(_schedulerPrefix);
    final active = _activeJob;
    if (active != null) {
      stateFor(active.videoPath).value = const StoryboardTaskState(
        done: 0,
        total: frameCount,
        status: StoryboardStatus.idle,
      );
    }
  }

  /// Queues serialized storyboard frame generation for a local video.
  Future<bool> generate({
    required String videoPath,
    required Duration duration,
  }) {
    if (!isSupportedLocalPath(videoPath) || duration.inMilliseconds <= 0) {
      return Future.value(false);
    }
    final key = _cacheKey(videoPath);
    final cachedFrames = _frameCache[key];
    if (cachedFrames != null &&
        cachedFrames.isNotEmpty &&
        cachedFrames.every((frame) => frame != null)) {
      return Future.value(true);
    }

    final notifier = stateFor(videoPath);
    if (notifier.value.isRunning) {
      return Future.value(false);
    }

    final job = _StoryboardJob(
      videoPath: videoPath,
      duration: duration,
      completer: Completer<bool>(),
    );
    _activeJob = job;
    notifier.value = const StoryboardTaskState(
      done: 0,
      total: frameCount,
      status: StoryboardStatus.running,
    );

    final scheduled = MediaWorkScheduler.instance.schedule<bool>(
      id: '$_schedulerPrefix$key',
      priority: MediaWorkPriority.storyboard,
      videoPath: videoPath,
      task: (token) => _runJob(job, token),
    );
    unawaited(
      scheduled
          .then((ok) {
            final success = ok ?? false;
            if (!success && notifier.value.isRunning) {
              notifier.value = const StoryboardTaskState(
                done: 0,
                total: frameCount,
                status: StoryboardStatus.idle,
              );
            }
            if (!job.completer.isCompleted) job.completer.complete(success);
          })
          .catchError((Object e) {
            debugPrint('⚠️ Storyboard job failed: $e');
            notifier.value = const StoryboardTaskState(
              done: 0,
              total: frameCount,
              status: StoryboardStatus.error,
            );
            if (!job.completer.isCompleted) job.completer.complete(false);
          })
          .whenComplete(() {
            if (identical(_activeJob, job)) _activeJob = null;
          }),
    );
    return job.completer.future;
  }

  Future<bool> _runJob(_StoryboardJob job, MediaWorkToken token) async {
    final key = _cacheKey(job.videoPath);
    final dir = await _storyboardDir(job.videoPath);
    final notifier = stateFor(job.videoPath);

    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);

    final tempDir = await getTemporaryDirectory();
    final stagingDir = Directory(
      p.join(
        tempDir.path,
        'slideup_storyboard_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await stagingDir.create(recursive: true);

    final durationMs = job.duration.inMilliseconds;
    final frames = List<Uint8List?>.filled(frameCount, null);
    int done = 0;

    try {
      for (int i = 0; i < frameCount; i++) {
        if (token.isCancelled) {
          // Playback resumed (or another job superseded this one).
          notifier.value = const StoryboardTaskState(
            done: 0,
            total: frameCount,
            status: StoryboardStatus.idle,
          );
          return false;
        }
        // Sample midpoints of each slice (matching desktop storyboard spacing).
        final posMs = ((i + 0.5) / frameCount * durationMs).round().clamp(
          0,
          durationMs,
        );
        final ts = _formatDurationForFFmpeg(Duration(milliseconds: posMs));
        final stagedJpg = File(
          p.join(stagingDir.path, 'frame_${i.toString().padLeft(2, '0')}.jpg'),
        );
        final encryptedFile = File(
          p.join(dir.path, 'frame_${i.toString().padLeft(2, '0')}.hlv'),
        );

        final cmd =
            '-ss $ts -i "${job.videoPath}" -frames:v 1 '
            '-vf "scale=$thumbWidth:$thumbHeight:force_original_aspect_ratio=decrease,'
            'pad=$thumbWidth:$thumbHeight:(ow-iw)/2:(oh-ih)/2:black" '
            '-q:v 5 -y "${stagedJpg.path}"';

        final session = await FFmpegKit.execute(cmd);
        final rc = await session.getReturnCode();

        if (ReturnCode.isSuccess(rc) && await stagedJpg.exists()) {
          final bytes = await stagedJpg.readAsBytes();
          if (bytes.isNotEmpty) {
            await ProtectedCacheService.instance.writeFile(
              file: encryptedFile,
              plaintext: bytes,
              kind: 'storyboard',
              mediaId: key,
              index: i,
            );
            frames[i] = bytes;
            done++;
          }
          // Always wipe plaintext staged JPEG immediately after encrypting.
          try {
            await stagedJpg.delete();
          } catch (_) {}
        }

        // Expose partial frames immediately in memory while remaining frames run.
        _putInMemoryCache(key, List<Uint8List?>.from(frames));
        notifier.value = StoryboardTaskState(
          done: done,
          total: frameCount,
          status: StoryboardStatus.running,
        );
      }
    } finally {
      if (await stagingDir.exists()) {
        try {
          await stagingDir.delete(recursive: true);
        } catch (_) {}
      }
    }

    if (token.isCancelled) return false;

    if (done > 0) {
      _putInMemoryCache(key, frames);
      notifier.value = StoryboardTaskState(
        done: done,
        total: frameCount,
        status: StoryboardStatus.done,
      );
      return true;
    }

    notifier.value = const StoryboardTaskState(
      done: 0,
      total: frameCount,
      status: StoryboardStatus.error,
    );
    return false;
  }

  /// Instant in-memory frame lookup for the given seek position.
  Uint8List? getFrameForPosition({
    required String videoPath,
    required Duration position,
    required Duration duration,
  }) {
    if (duration.inMilliseconds <= 0) return null;
    final key = _cacheKey(videoPath);
    final frames = _frameCache[key];
    if (frames == null || frames.isEmpty) return null;

    final idx =
        ((position.inMilliseconds / duration.inMilliseconds) * frameCount)
            .floor()
            .clamp(0, frames.length - 1);

    // Fallback to nearest available frame while storyboard is partially generated.
    if (frames[idx] != null) return frames[idx];
    for (int offset = 1; offset < frames.length; offset++) {
      if (idx - offset >= 0 && frames[idx - offset] != null) {
        return frames[idx - offset];
      }
      if (idx + offset < frames.length && frames[idx + offset] != null) {
        return frames[idx + offset];
      }
    }
    return null;
  }

  /// Removes cached seek-preview frames for a deleted media item.
  Future<void> removeStoryboard(String videoPath) async {
    final key = _cacheKey(videoPath);
    _frameCache.remove(key);
    _stateNotifiers.remove(key)?.dispose();
    final dir = await _storyboardDir(videoPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  void _putInMemoryCache(String key, List<Uint8List?> frames) {
    if (!_frameCache.containsKey(key) &&
        _frameCache.length >= _maxMemoryVideos) {
      _frameCache.remove(_frameCache.keys.first);
    }
    _frameCache[key] = frames;
  }

  String _formatDurationForFFmpeg(Duration duration) {
    final hours = duration.inHours.toString().padLeft(2, '0');
    final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    final ms = (duration.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$hours:$minutes:$seconds.$ms';
  }
}
