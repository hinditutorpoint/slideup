import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'package:flutter/material.dart';

import '../models/media_file.dart';
import '../models/audio_data.dart';
import '../navigation_service.dart';
import '../providers/media_provider.dart';

/// Commands the shared [AudioPlayerHandler] forwards to an attached
/// audiobook session.
///
/// Declared in the services layer so it does not need to import the
/// speaker-player feature module; the audiobook handler implements it.
abstract interface class AudiobookCommandTarget {
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> skipToNext();
  Future<void> skipToPrevious();
  Future<void> setSpeed(double speed);
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode);
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode);
}

class AudioPlayerHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  final AudioPlayer _player = AudioPlayer();

  bool _initialized = false;
  final Set<String> _enrichedIds = {};
  String? _lastRecordedItemId;
  DateTime? _lastRecordedAt;

  /// When set, media notification commands are routed to the audiobook
  /// controller instead of the normal audio player.
  AudiobookCommandTarget? _audiobook;

  bool get hasAudiobook => _audiobook != null;

  void attachAudiobook(AudiobookCommandTarget handler) {
    _audiobook = handler;
    // Pause the music player so two audio streams never overlap.
    unawaited(_player.pause());
    debugPrint('[AudioPlayerHandler] Audiobook attached');
  }

  void detachAudiobook() {
    _audiobook = null;
    debugPrint('[AudioPlayerHandler] Audiobook detached');
  }

  AudioPlayerHandler() {
    _init();
  }

  Future<void> _init() async {
    if (_initialized) return;
    _initialized = true;

    // These subscriptions intentionally live for the whole app process: the
    // handler is created once at startup and never disposed, so there is
    // nothing to cancel them from.
    _player.playbackEventStream.listen((event) {
      if (_audiobook != null) return;
      playbackState.add(_transformEvent(event));
    });

    _player.loopModeStream.listen((_) {
      if (_audiobook != null) return;
      playbackState.add(_transformEvent(_player.playbackEvent));
    });

    _player.shuffleModeEnabledStream.listen((_) {
      if (_audiobook != null) return;
      playbackState.add(_transformEvent(_player.playbackEvent));
    });

    _player.sequenceStateStream.listen((sequenceState) {
      if (_audiobook != null) return;
      //if (sequenceState == null) return;

      final currentItem = sequenceState.currentSource?.tag as MediaItem?;
      if (currentItem != null) {
        mediaItem.add(currentItem);
      }

      // Publish the queue in the player's original sequence order so that
      // queue indices line up with `currentIndex`, `seek(index:)`,
      // `skipToQueueItem` and queue edits - `effectiveSequence` is shuffled
      // order and made all of those point at the wrong track.
      final queueItems = sequenceState.sequence
          .map((source) => source.tag as MediaItem)
          .toList();

      queue.add(queueItems);
    });

    _player.processingStateStream.listen((state) {
      if (_audiobook != null) return;
      if (state == ProcessingState.completed &&
          playbackState.value.repeatMode == AudioServiceRepeatMode.none) {
        _recordCurrentPlayback();
        stop();
      }
    });

    AudioService.notificationClicked.listen((clicked) {
      if (clicked) _handleNotificationClick();
    });
  }

  void _handleNotificationClick() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = rootNavigatorKey.currentState;
      if (navigator == null) return;

      // navigator.context sits below the ModalScope, so ModalRoute.of()
      // resolves the actually-visible route. (The Overlay context above it
      // returns null, which made this guard never match and pushed the
      // audio player screen on every notification tap.)
      final route = ModalRoute.of(navigator.context);

      if (route?.settings.name == '/audio-player') return;

      navigator.pushNamed('/audio-player');
    });
  }

  PlaybackState _transformEvent(PlaybackEvent event) {
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        _player.playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.setRepeatMode,
        MediaAction.setShuffleMode,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[event.processingState] ?? AudioProcessingState.idle,
      playing: _player.playing,
      updatePosition: event.updatePosition,
      bufferedPosition: event.bufferedPosition,
      speed: _player.speed,
      queueIndex: event.currentIndex,
      repeatMode: const {
        LoopMode.off: AudioServiceRepeatMode.none,
        LoopMode.one: AudioServiceRepeatMode.one,
        LoopMode.all: AudioServiceRepeatMode.all,
      }[_player.loopMode] ?? AudioServiceRepeatMode.none,
      shuffleMode: _player.shuffleModeEnabled
          ? AudioServiceShuffleMode.all
          : AudioServiceShuffleMode.none,
    );
  }

  // ================= PLAYBACK RECORD =================

  void _recordCurrentPlayback() {
    final item = mediaItem.value;
    if (item == null) return;
    final path = item.extras?['path'] as String?;
    if (path == null || path.isEmpty) return;

    final now = DateTime.now();
    if (item.id == _lastRecordedItemId &&
        _lastRecordedAt != null &&
        now.difference(_lastRecordedAt!) < const Duration(seconds: 1)) {
      return;
    }
    _lastRecordedItemId = item.id;
    _lastRecordedAt = now;

    final position = _player.position;
    final file = MediaFile(
      id: item.id,
      name: item.title,
      path: path,
      displayPath: item.extras?['displayPath'] as String?,
      type: MediaType.audio,
      size: (item.extras?['size'] as int?) ?? 0,
      dateModified: DateTime.fromMillisecondsSinceEpoch(
        (item.extras?['dateModified'] as int?) ?? 0,
      ),
      mimeType: item.extras?['mimeType'] as String?,
      duration: item.duration?.inMilliseconds,
      artist: item.artist,
      album: item.album,
      genre: item.genre,
      year: item.extras?['year'] as int?,
    );
    unawaited(MediaNotifier.recordPlaybackFor(file, position: position));
  }

  // ================= PLAYLIST =================

  Future<void> loadPlaylist(
    List<MediaFile> files, {
    int initialIndex = 0,
  }) async {
    try {
      final mediaItems = files.map(_createMediaItem).toList();
      final audioSources = files.map(_createAudioSource).toList();

      queue.add(mediaItems);

      // preload: false avoids blocking on slow removable SD cards before play().
      await _player.setAudioSources(
        audioSources,
        initialIndex: initialIndex,
        preload: false,
      );
    } catch (e) {
      debugPrint('Error loading playlist: $e');
      // Let callers surface a message instead of failing silently.
      rethrow;
    }
  }

  MediaItem _createMediaItem(MediaFile file) {
    return MediaItem(
      id: file.id,
      title: file.name,
      artist: file.artist ?? 'Unknown Artist',
      album: file.album ?? 'Unknown Album',
      genre: file.genre,
      duration: file.duration != null
          ? Duration(milliseconds: file.duration!)
          : null,
      artUri: file.thumbnailPath != null ? Uri.file(file.thumbnailPath!) : null,
      extras: {
        'path': file.path,
        'displayPath': file.displayPath,
        'size': file.size,
        'dateModified': file.dateModified.millisecondsSinceEpoch,
        'dateAdded': file.dateAdded?.millisecondsSinceEpoch,
        'mimeType': file.mimeType,
        'isLocked': file.isLocked,
        'parentFolder': file.parentFolder,
        'genre': file.genre,
        'year': file.year,
      },
    );
  }

  AudioSource _createAudioSource(MediaFile file) {
    final tag = _createMediaItem(file);
    if (!file.path.startsWith('http')) {
      return AudioSource.uri(Uri.file(file.path), tag: tag);
    }

    final headers = file.httpHeaders;
    return AudioSource.uri(
      Uri.parse(file.path),
      // just_audio forwards these to the platform HTTP data source; null
      // keeps the plain unauthenticated request.
      headers: headers == null || headers.isEmpty ? null : headers,
      tag: tag,
    );
  }

  Future<void> _enrichMediaItemIfNeeded(MediaItem item) async {
    if (item.artist != 'Unknown Artist' && item.album != 'Unknown Album') {
      return;
    }
    if (_enrichedIds.contains(item.id)) return;

    final path = item.extras?['path'] as String?;
    if (path == null || path.isEmpty) return;
    _enrichedIds.add(item.id);

    debugPrint('⏱️ [enrich] probing metadata for ${item.title}');
    final stopwatch = Stopwatch()..start();
    final data = await AudioData.load(path);
    debugPrint('⏱️ [enrich] ffprobe ${stopwatch.elapsedMilliseconds}ms');
    if (data == null) {
      // Allow a retry if the probe failed.
      _enrichedIds.remove(item.id);
      return;
    }

    // The track may have changed while ffprobe was running - never push
    // metadata for a track that is no longer current.
    if (mediaItem.value?.id != item.id) return;

    final updated = item.copyWith(
      title: data.title ?? item.title,
      artist: data.artist ?? item.artist,
      album: data.album ?? item.album,
      genre: data.genre ?? item.genre,
      extras: {
        ...?item.extras,
        if (data.year != null) 'year': data.year,
      },
    );

    if (updated.artist == item.artist && updated.album == item.album) return;

    final index = queue.value.indexWhere((m) => m.id == item.id);
    if (index >= 0) {
      queue.value[index] = updated;
      queue.add(List<MediaItem>.from(queue.value));
    }
    mediaItem.add(updated);
  }

  Future<void> addNext(MediaFile file) async {
    try {
      final source = _createAudioSource(file);
      final item = _createMediaItem(file);

      final currentIndex = _player.currentIndex;

      if (currentIndex == null) {
        // Empty queue: there is nothing to interrupt, so initialize it.
        await _player.setAudioSources([source], initialIndex: 0);
      } else {
        // Edit the loaded sequence in place: setAudioSources() would reload
        // the current track and interrupt playback.
        await _player.insertAudioSource(currentIndex + 1, source);
      }

      final insertIndex = currentIndex == null ? 0 : currentIndex + 1;
      queue.value.insert(insertIndex, item);
      queue.add(List<MediaItem>.from(queue.value));
    } catch (e) {
      debugPrint('Add next error: $e');
    }
  }

  Future<void> addToQueue(MediaFile file) async {
    try {
      final source = _createAudioSource(file);
      final item = _createMediaItem(file);

      if (_player.sequence.isEmpty) {
        await _player.setAudioSources([source], initialIndex: 0);
      } else {
        // Appending must not touch the track that is currently playing.
        await _player.addAudioSource(source);
      }

      queue.value.add(item);
      queue.add(List<MediaItem>.from(queue.value));
    } catch (e) {
      debugPrint('Add queue error: $e');
    }
  }

  Future<void> removeFromQueue(int index) async {
    try {
      if (index < 0 || index >= _player.sequence.length) return;

      // Remove in place so the remaining queue keeps playing without a
      // reload. ExoPlayer advances to the next item when the current one is
      // removed.
      await _player.removeAudioSourceAt(index);

      // The completed-state listener may already have cleared the queue when
      // the last item was removed.
      if (index < queue.value.length) {
        queue.value.removeAt(index);
        queue.add(List<MediaItem>.from(queue.value));
      }

      if (_player.sequence.isEmpty) {
        // Keep the previous behavior for the last item: stop instead of
        // leaving a completed player with a stale notification.
        await _player.stop();
        mediaItem.add(null);
      }
    } catch (e) {
      debugPrint('Remove queue error: $e');
    }
  }

  // ================= CONTROLS =================

  static const Duration _seekStep = Duration(seconds: 10);

  Future<void> _seekBy(Duration delta) async {
    var target = _player.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    final duration = _player.duration;
    if (duration != null && target > duration) target = duration;
    await _player.seek(target);
  }

  @override
  Future<void> seekForward(bool begin) async {
    if (begin && _audiobook == null) await _seekBy(_seekStep);
  }

  @override
  Future<void> seekBackward(bool begin) async {
    if (begin && _audiobook == null) await _seekBy(-_seekStep);
  }

  @override
  Future<void> fastForward() async {
    if (_audiobook == null) await _seekBy(_seekStep * 3);
  }

  @override
  Future<void> rewind() async {
    if (_audiobook == null) await _seekBy(-_seekStep * 3);
  }

  @override
  Future<void> play() async {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.play();
    // Do NOT call AudioSession.instance.configure() here: just_audio already
    // manages the music audio session, and calling configure() manually in
    // play() hangs on Android (audio_session 0.2.3 + just_audio 0.10.5).
    final playFuture = _player.play();
    // Defer metadata probing until after playback has been initiated so it
    // never races with ExoPlayer opening the same file on a slow SD card.
    final current = mediaItem.value;
    if (current != null) {
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 1500),
          () => _enrichMediaItemIfNeeded(current),
        ),
      );
    }
    return playFuture;
  }

  @override
  Future<void> pause() {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.pause();
    _recordCurrentPlayback();
    return _player.pause();
  }

  @override
  Future<void> seek(Duration position) {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.seek(position);
    return _player.seek(position);
  }

  @override
  Future<void> skipToNext() {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.skipToNext();
    _recordCurrentPlayback();
    return _player.seekToNext();
  }

  @override
  Future<void> skipToPrevious() {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.skipToPrevious();
    _recordCurrentPlayback();
    return _player.seekToPrevious();
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index < 0 || index >= queue.value.length) return;
    _recordCurrentPlayback();
    await _player.seek(Duration.zero, index: index);
  }

  @override
  Future<void> stop() async {
    final audiobook = _audiobook;
    if (audiobook != null) {
      // Detach first so the audiobook's stop() cannot loop back into us.
      _audiobook = null;
      await audiobook.stop();
      return;
    }
    try {
      _recordCurrentPlayback();
      await _player.stop();
      // stop() only halts playback: just_audio keeps the loaded sequence, so
      // the player could later resume a queue the notification no longer
      // showed. Clear it so handler state and player state stay in sync.
      await _player.clearAudioSources();
      await super.stop();
      queue.add([]);
      mediaItem.add(null);
    } catch (e) {
      debugPrint('Stop error: $e');
    }
  }

  @override
  Future<void> setSpeed(double speed) {
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.setSpeed(speed);
    return _player.setSpeed(speed);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    // While an audiobook owns the session, repeat belongs to it (it is a
    // no-op there) - never change the paused music player behind its back.
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.setRepeatMode(repeatMode);
    switch (repeatMode) {
      case AudioServiceRepeatMode.none:
        await _player.setLoopMode(LoopMode.off);
        break;
      case AudioServiceRepeatMode.one:
        await _player.setLoopMode(LoopMode.one);
        break;
      case AudioServiceRepeatMode.all:
      case AudioServiceRepeatMode.group:
        await _player.setLoopMode(LoopMode.all);
        break;
    }
    playbackState.add(_transformEvent(_player.playbackEvent));
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    // Same routing rule as setRepeatMode: don't shuffle the music player
    // while an audiobook is active.
    final audiobook = _audiobook;
    if (audiobook != null) return audiobook.setShuffleMode(shuffleMode);
    if (shuffleMode == AudioServiceShuffleMode.all ||
        shuffleMode == AudioServiceShuffleMode.group) {
      await _player.shuffle();
      await _player.setShuffleModeEnabled(true);
    } else {
      await _player.setShuffleModeEnabled(false);
    }
    playbackState.add(_transformEvent(_player.playbackEvent));
  }

  // ================= DISPOSE =================

  Future<void> dispose() async {
    await _player.dispose();
  }

  // ================= STREAMS =================

  AudioPlayer get player => _player;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
}
