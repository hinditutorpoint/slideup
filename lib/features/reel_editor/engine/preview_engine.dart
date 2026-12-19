import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import '../core/validation/numeric_guard.dart';
import '../models/reel_project.dart';

/// Lightweight preview engine — no FFmpeg per frame, just Flutter transforms.
/// Holds one video_player controller at a time and swaps it when the timeline
/// playhead crosses into another clip, so multi-clip projects preview correctly.
class PreviewEngine extends ChangeNotifier {
  VideoPlayerController? _controller;
  Duration _duration = Duration.zero;
  bool _disposed = false;
  int _opId = 0;

  ReelProject? _project;
  int _activeIndex = -1;
  String? _activePath;
  bool _muted = false;
  Duration _lastNotified = Duration.zero;

  /// Fired whenever the underlying player advances, with the corresponding
  /// *timeline* position (not the raw source position). This replaces the old
  /// fabricated 100ms ticker in PlaybackNotifier.
  void Function(Duration)? onPositionChanged;

  VideoPlayerController? get controller => _controller;
  Duration get duration => _duration;
  bool get isInitialized => _controller?.value.isInitialized ?? false;
  ReelProject? get project => _project;

  /// The clip currently loaded in the player — used by the canvas to apply
  /// per-clip rotation / flip / crop.
  ReelVideoTrack? get activeClip {
    final p = _project;
    if (p == null || _activeIndex < 0 || _activeIndex >= p.videoTracks.length) {
      return null;
    }
    return p.videoTracks[_activeIndex];
  }

  /// Load a standalone video path (used for the first imported clip).
  Future<void> load(String path) async {
    await _loadSource(path, 0, validate: true);
  }

  /// Attach the project so [seekPosition] can map timeline time to clip time.
  /// Keeps the already-loaded controller when its source still matches.
  void setProject(ReelProject p) {
    _project = p;
    if (_activePath == null ||
        _activeIndex < 0 ||
        _activeIndex >= p.videoTracks.length ||
        p.videoTracks[_activeIndex].sourcePath != _activePath) {
      _activeIndex = -1;
    }
  }

  int _clipIndexAt(Duration timelinePos) {
    final tracks = _project?.videoTracks ?? const <ReelVideoTrack>[];
    if (tracks.isEmpty) return -1;
    for (int i = 0; i < tracks.length; i++) {
      final c = tracks[i];
      if (timelinePos >= c.startTime &&
          timelinePos < c.startTime + c.trimmedDuration) {
        return i;
      }
    }
    // Past the end (or at an exact boundary) — show the last clip paused.
    return tracks.length - 1;
  }

  /// Seek the timeline: loads the correct clip on demand then seeks to the
  /// corresponding source time (accounting for trim and speed).
  Future<void> seekPosition(Duration timelinePos) async {
    final p = _project;
    if (p == null || p.videoTracks.isEmpty) return;
    var idx = _clipIndexAt(timelinePos);
    if (idx < 0) return;
    final clip = p.videoTracks[idx];
    if (_activeIndex != idx || _activePath != clip.sourcePath) {
      await _loadSource(clip.sourcePath, idx, validate: false);
      if (_disposed) return;
      idx = _activeIndex;
      if (idx < 0) return;
    }

    var local = timelinePos - clip.startTime;
    if (local.isNegative) local = Duration.zero;
    final sourceOffset = Duration(
      milliseconds: (local.inMilliseconds * clip.speed).round(),
    );
    var src = clip.trimStart + sourceOffset;
    if (src < clip.trimStart) src = clip.trimStart;
    if (src > clip.trimEnd) src = clip.trimEnd;
    await seekTo(src);
    await _applyClipVolume(clip);
  }

  /// Apply a clip's volume while honouring the global mute switch.
  Future<void> _applyClipVolume(ReelVideoTrack clip) async {
    await setVolume(_muted || clip.mute ? 0 : clip.volume);
  }

  /// Global mute control from the playback bar. Re-applies to whichever clip
  /// is currently loaded rather than being overwritten on the next seek.
  Future<void> setMute(bool muted) async {
    _muted = muted;
    final clip = activeClip;
    if (clip != null) await _applyClipVolume(clip);
  }

  /// Map the controller's raw source time back to project timeline time so the
  /// playhead and transport bar follow the real player rather than a timer.
  void _controllerTick() {
    final c = _controller;
    final clip = activeClip;
    if (c == null || clip == null || _disposed) return;
    if (!c.value.isInitialized) return;
    var src = c.value.position - clip.trimStart;
    if (src.isNegative) src = Duration.zero;
    final local = Duration(
      milliseconds: (src.inMilliseconds / clip.speed).round(),
    );
    var pos = clip.startTime + local;
    final total = _project?.computedDuration ?? pos;
    if (pos > total) pos = total;
    // Throttle to ~10 updates/sec; video_player notifies far more often.
    if (pos >= total) {
      _lastNotified = pos;
      onPositionChanged?.call(pos);
    } else if ((pos - _lastNotified).inMilliseconds.abs() >= 80) {
      _lastNotified = pos;
      onPositionChanged?.call(pos);
    }
  }

  Future<void> _loadSource(
    String path,
    int index, {
    bool validate = false,
  }) async {
    final op = ++_opId;
    await _disposeController();
    if (_disposed) return;
    final file = File(path);
    if (!await file.exists()) {
      if (validate) throw Exception('File not found: $path');
      return;
    }
    if (validate) {
      final stat = await file.stat();
      if (stat.size == 0) throw Exception('Zero-byte file');
    }
    final c = VideoPlayerController.file(file);
    _controller = c;
    try {
      await c.initialize();
    } catch (e) {
      if (!_disposed) debugPrint('Preview load failed: $e');
      if (op == _opId) _controller = null;
      try {
        await c.dispose();
      } catch (_) {}
      return;
    }
    if (op != _opId || _disposed) {
      await c.dispose();
      return;
    }
    _duration = c.value.duration;
    if (!NumericGuard.isValidDuration(_duration)) _duration = Duration.zero;
    _activeIndex = index;
    _activePath = path;
    _lastNotified = Duration.zero;
    try {
      await c.setLooping(false);
    } catch (_) {}
    // A dispose/swap may have happened while awaiting the platform call.
    if (_disposed || op != _opId) {
      try {
        await c.dispose();
      } catch (_) {}
      return;
    }
    c.addListener(_controllerTick);
    notifyListeners();
  }

  /// Platform calls can throw when a controller is disposed underneath them
  /// (rapid scrubbing, clip swap, app backgrounding). Swallow those so a
  /// transient player race never becomes an unhandled async error.
  Future<void> _platform(void Function(VideoPlayerController c) action) async {
    if (_disposed) return;
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    try {
      action(c);
    } catch (e) {
      debugPrint('preview engine platform call failed: $e');
    }
  }

  Future<void> seekTo(Duration pos) async {
    if (pos.isNegative) pos = Duration.zero;
    if (pos > _duration) pos = _duration;
    await _platform((c) => c.seekTo(pos).catchError((Object _) {}));
  }

  Future<void> setVolume(double v) async {
    final safe = NumericGuard.sanitizeVolume(v).clamp(0.0, 1.0);
    await _platform((c) => c.setVolume(safe).catchError((Object _) {}));
  }

  Future<void> play() async {
    await _platform((c) => c.play().catchError((Object _) {}));
  }

  Future<void> pause() async {
    await _platform((c) => c.pause().catchError((Object _) {}));
  }

  Future<void> _disposeController() async {
    final c = _controller;
    _controller = null;
    if (c != null) {
      c.removeListener(_controllerTick);
      try {
        await c.pause();
      } catch (_) {}
      try {
        await c.dispose();
      } catch (_) {}
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _opId++;
    await _disposeController();
    super.dispose();
  }
}
