import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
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
  bool _isPlaying = false;
  Duration _lastNotified = Duration.zero;

  // Separate audio-track players layered in sync with the video player.
  // Each player disables audio focus / interruption handling so video audio
  // and multiple ReelAudioTracks play simultaneously.
  final Map<String, AudioPlayer> _audioPlayers = {};
  final Map<String, String> _audioPlayerPaths = {};
  final Set<String> _audioPlaying = {};
  bool _audioSyncing = false;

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
    unawaited(_syncAudioTracks(_lastNotified));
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
    _lastNotified = timelinePos;
    await seekTo(src);
    await _applyClipVolume(clip);
    await _applyClipSpeed(clip);
    unawaited(_syncAudioTracks(timelinePos, forceSeek: true));
  }

  /// Apply a clip's volume while honouring the global mute switch.
  Future<void> _applyClipVolume(ReelVideoTrack clip) async {
    await setVolume(_muted || clip.mute ? 0 : clip.volume);
  }

  /// Keep real playback in sync with the clip speed so the playhead mapping
  /// in [_controllerTick] (source time / speed) stays correct while playing.
  Future<void> _applyClipSpeed(ReelVideoTrack clip) async {
    final speed = NumericGuard.sanitizeSpeed(clip.speed);
    await _platform((c) => c.setPlaybackSpeed(speed).catchError((Object _) {}));
  }

  /// Global mute control from the playback bar. Re-applies to whichever clip
  /// is currently loaded rather than being overwritten on the next seek.
  Future<void> setMute(bool muted) async {
    _muted = muted;
    final clip = activeClip;
    if (clip != null) await _applyClipVolume(clip);
    unawaited(_syncAudioTracks(_lastNotified));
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
    final playing = c.value.isPlaying && pos < total;
    if (_isPlaying != playing) {
      _isPlaying = playing;
      if (!playing) {
        unawaited(_pauseAllAudio());
      } else {
        unawaited(_syncAudioTracks(pos, forceSeek: true));
      }
    }
    // Throttle to ~10 updates/sec; video_player notifies far more often.
    if (pos >= total) {
      _lastNotified = pos;
      onPositionChanged?.call(pos);
      unawaited(_pauseAllAudio());
    } else if ((pos - _lastNotified).inMilliseconds.abs() >= 80) {
      _lastNotified = pos;
      onPositionChanged?.call(pos);
      unawaited(_syncAudioTracks(pos));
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
    final c = VideoPlayerController.file(
      file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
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
    final project = _project;
    if (index >= 0 &&
        project != null &&
        index < project.videoTracks.length) {
      await _applyClipSpeed(project.videoTracks[index]);
    }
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
    _isPlaying = true;
    await _platform((c) => c.play().catchError((Object _) {}));
    unawaited(_syncAudioTracks(_lastNotified, forceSeek: true));
  }

  Future<void> pause() async {
    _isPlaying = false;
    await _platform((c) => c.pause().catchError((Object _) {}));
    await _pauseAllAudio();
  }

  Future<void> _syncAudioTracks(
    Duration timelinePos, {
    bool forceSeek = false,
  }) async {
    if (_audioSyncing || _disposed) return;
    _audioSyncing = true;
    try {
      final tracks = _project?.audioTracks ?? const <ReelAudioTrack>[];
      final activeIds = <String>{};

      for (final a in tracks) {
        activeIds.add(a.id);
        final dur =
            a.trimEnd > a.trimStart ? a.trimEnd - a.trimStart : Duration.zero;
        final local = timelinePos - a.startTime;
        final shouldPlay = _isPlaying &&
            dur > Duration.zero &&
            local >= Duration.zero &&
            local < dur;

        if (!shouldPlay) {
          if (_audioPlaying.remove(a.id)) {
            final p = _audioPlayers[a.id];
            if (p != null) {
              try {
                await p.pause();
              } catch (_) {}
            }
          }
          continue;
        }

        final player = await _ensureAudioPlayer(a.id, a.sourcePath);
        if (player == null || _disposed) continue;

        var src = a.trimStart + local;
        if (src < a.trimStart) src = a.trimStart;
        if (src > a.trimEnd) src = a.trimEnd;

        final vol = (_muted || a.mute)
            ? 0.0
            : NumericGuard.sanitizeVolume(a.volume).clamp(0.0, 1.0);
        try {
          await player.setVolume(vol);
        } catch (_) {}

        if (!_audioPlaying.contains(a.id)) {
          try {
            await player.seek(src);
            unawaited(player.play().catchError((Object _) {}));
            _audioPlaying.add(a.id);
          } catch (e) {
            debugPrint('Preview audio play failed (${a.sourcePath}): $e');
          }
        } else if (forceSeek ||
            (player.position - src).abs() >
                const Duration(milliseconds: 350)) {
          try {
            await player.seek(src);
          } catch (_) {}
        }
      }

      // Dispose players whose tracks were removed from the project.
      for (final id in _audioPlayers.keys.toSet().difference(activeIds)) {
        final p = _audioPlayers.remove(id);
        _audioPlayerPaths.remove(id);
        _audioPlaying.remove(id);
        if (p != null) {
          try {
            await p.dispose();
          } catch (_) {}
        }
      }
    } finally {
      _audioSyncing = false;
    }
  }

  Future<AudioPlayer?> _ensureAudioPlayer(String id, String path) async {
    if (path.isEmpty || _disposed) return null;
    final file = File(path);
    if (!await file.exists()) return null;

    var p = _audioPlayers[id];
    if (p != null && _audioPlayerPaths[id] != path) {
      try {
        await p.setAudioSource(AudioSource.file(path));
        _audioPlayerPaths[id] = path;
      } catch (e) {
        debugPrint('Preview audio update failed ($path): $e');
        return null;
      }
    }
    if (p == null) {
      final created = AudioPlayer(
        handleInterruptions: false,
        androidApplyAudioAttributes: false,
      );
      _audioPlayers[id] = created;
      try {
        await created.setAudioSource(AudioSource.file(path));
        _audioPlayerPaths[id] = path;
      } catch (e) {
        debugPrint('Preview audio load failed ($path): $e');
        if (identical(_audioPlayers[id], created)) {
          _audioPlayers.remove(id);
          _audioPlayerPaths.remove(id);
          _audioPlaying.remove(id);
        }
        try {
          await created.dispose();
        } catch (_) {}
        return null;
      }
      if (_disposed) {
        try {
          await created.dispose();
        } catch (_) {}
        return null;
      }
      p = created;
    }
    return p;
  }

  Future<void> _pauseAllAudio() async {
    _audioPlaying.clear();
    for (final p in _audioPlayers.values) {
      try {
        await p.pause();
      } catch (_) {}
    }
  }

  Future<void> _disposeAudioPlayers() async {
    _audioPlaying.clear();
    final players = _audioPlayers.values.toList();
    _audioPlayers.clear();
    _audioPlayerPaths.clear();
    for (final p in players) {
      try {
        await p.dispose();
      } catch (_) {}
    }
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
    await _disposeAudioPlayers();
    await _disposeController();
    super.dispose();
  }
}
