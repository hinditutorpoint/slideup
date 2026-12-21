import 'dart:async';

import 'package:flutter/foundation.dart';

/// Priority of a background media job. Lower index wins.
enum MediaWorkPriority { seekPreview, storyboard, thumbnail, prefetch }

/// Cooperative cancellation token handed to scheduled media work.
///
/// Long-running jobs (for example a 12-frame storyboard) should check
/// [isCancelled] between expensive steps and bail out early.
class MediaWorkToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void _cancel() => _cancelled = true;
}

class _MediaWorkEntry {
  _MediaWorkEntry({
    required this.id,
    required this.priority,
    required this.sequence,
    required this.pauseOnly,
    required this.videoPath,
    required this.task,
  });

  final String id;
  final MediaWorkPriority priority;
  final int sequence;
  final bool pauseOnly;
  final String? videoPath;
  final Future<Object?> Function(MediaWorkToken token) task;
  final MediaWorkToken token = MediaWorkToken();
  final Completer<Object?> completer = Completer<Object?>();
}

/// Single serialized queue for all heavy media background work (thumbnails,
/// storyboards, prefetching).
///
/// Goals:
/// - Never run more than one FFmpeg/crypto job at a time on low-end devices.
/// - Never compete with video playback: jobs marked [pauseOnly] are cancelled
///   when playback resumes and are not started while playing.
/// - Deduplicate identical work by id.
/// - Let callers cancel queued or running work cooperatively.
///
/// The scheduler is pure Dart (no Flutter dependencies beyond debugPrint), so
/// it is unit-testable.
class MediaWorkScheduler {
  MediaWorkScheduler._();

  static final MediaWorkScheduler instance = MediaWorkScheduler._();

  final List<_MediaWorkEntry> _queue = [];
  final Map<String, _MediaWorkEntry> _byId = {};
  _MediaWorkEntry? _running;
  bool _isPlaying = false;
  String? _videoPath;
  int _sequence = 0;

  bool get isPlaying => _isPlaying;
  String? get currentVideoPath => _videoPath;
  int get pendingCount => _queue.length;
  bool get hasRunningWork => _running != null;

  /// Publishes playback state. Resuming playback cancels all queued
  /// pause-only work and cooperatively cancels a running pause-only task.
  void setPlaybackState({required bool isPlaying, String? videoPath}) {
    final changed = _isPlaying != isPlaying || _videoPath != videoPath;
    _isPlaying = isPlaying;
    _videoPath = videoPath;
    if (!changed) return;

    if (isPlaying) {
      for (final entry in List<_MediaWorkEntry>.of(_queue)) {
        if (!entry.pauseOnly) continue;
        _cancelEntry(entry, removeFromQueue: true);
      }
      final running = _running;
      if (running != null && running.pauseOnly) running.token._cancel();
    }
    _pump();
  }

  /// Queues [task] under a unique [id].
  ///
  /// Returns the existing future when the same id is already queued/running.
  /// The result is null when the job was cancelled before it produced one.
  Future<T?> schedule<T>({
    required String id,
    required MediaWorkPriority priority,
    required Future<T> Function(MediaWorkToken token) task,
    bool pauseOnly = true,
    String? videoPath,
  }) {
    final existing = _byId[id];
    if (existing != null) {
      return existing.completer.future.then((value) => value as T?);
    }

    final entry = _MediaWorkEntry(
      id: id,
      priority: priority,
      sequence: _sequence++,
      pauseOnly: pauseOnly,
      videoPath: videoPath,
      task: (token) async => task(token),
    );
    _queue.add(entry);
    _byId[id] = entry;
    _pump();
    return entry.completer.future.then((value) => value as T?);
  }

  /// Cancels queued and running work whose id starts with [prefix].
  void cancelByPrefix(String prefix) {
    for (final entry in List<_MediaWorkEntry>.of(_queue)) {
      if (entry.id.startsWith(prefix)) {
        _cancelEntry(entry, removeFromQueue: true);
      }
    }
    final running = _running;
    if (running != null && running.id.startsWith(prefix)) {
      running.token._cancel();
    }
  }

  /// Cancels every queued job and asks the running job to stop.
  void cancelAll() {
    for (final entry in List<_MediaWorkEntry>.of(_queue)) {
      _cancelEntry(entry, removeFromQueue: true);
    }
    _running?.token._cancel();
  }

  @visibleForTesting
  void resetForTesting() {
    cancelAll();
    _queue.clear();
    _byId.clear();
    _running = null;
    _isPlaying = false;
    _videoPath = null;
    _sequence = 0;
  }

  void _cancelEntry(_MediaWorkEntry entry, {required bool removeFromQueue}) {
    if (removeFromQueue) {
      _queue.remove(entry);
    }
    // Also drop the id mapping for a running entry: its token is cancelled but
    // the isolate/FFmpeg call may still be unwinding, and a new job with the
    // same id must be able to queue behind it instead of reusing a dead future.
    if (identical(_byId[entry.id], entry)) _byId.remove(entry.id);
    entry.token._cancel();
    if (!entry.completer.isCompleted) entry.completer.complete(null);
  }

  void _pump() {
    if (_running != null) return;

    _MediaWorkEntry? next;
    for (final entry in _queue) {
      if (entry.pauseOnly && _isPlaying) continue;
      if (next == null ||
          entry.priority.index < next.priority.index ||
          (entry.priority == next.priority && entry.sequence < next.sequence)) {
        next = entry;
      }
    }
    if (next == null) return;
    final entry = next;

    _queue.remove(entry);
    _running = entry;

    entry
        .task(entry.token)
        .then((value) {
          if (!entry.completer.isCompleted) entry.completer.complete(value);
        })
        .catchError((Object e, StackTrace st) {
          debugPrint('⚠️ Media work "${entry.id}" failed: $e');
          if (!entry.completer.isCompleted) entry.completer.complete(null);
        })
        .whenComplete(() {
          if (identical(_running, entry)) _running = null;
          if (identical(_byId[entry.id], entry)) _byId.remove(entry.id);
          _pump();
        });
  }
}
