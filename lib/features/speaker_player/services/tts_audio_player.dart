import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import '../models/tts_request.dart';

class TtsAudioPlayer {
  static TtsAudioPlayer? _instance;
  static TtsAudioPlayer get instance => _instance ??= TtsAudioPlayer._();

  TtsAudioPlayer._() {
    _init();
  }

  final AudioPlayer _player = AudioPlayer();

  final _statusController = StreamController<TtsStatus>.broadcast();
  Stream<TtsStatus> get statusStream => _statusController.stream;

  TtsStatus _currentStatus = const TtsStatus();
  TtsStatus get currentStatus => _currentStatus;

  String? _currentTempFile;
  TtsRequest? _currentRequest;

  bool _isDisposed = false;

  // ✅ FIX: Track if completion was already called for current playback
  bool _completionCalled = false;

  /// Pending result of [playFromFile]; completed on real playback end/stop.
  /// `await _player.play()` is NOT used because it also completes on pause.
  Completer<bool>? _playbackCompleter;

  // Progressive (streaming) playback: WAV chunks are played back-to-back
  // while the isolate keeps generating the rest of the utterance.
  final Queue<Uint8List> _streamChunks = Queue<Uint8List>();
  bool _isStreaming = false; // more chunks may still arrive
  bool _isPumpingStream = false;
  bool _streamPaused = false;
  int _streamChunkIndex = 0;
  Completer<bool>? _streamCompleter;
  TtsRequest? _streamRequest;

  // ✅ FIX: Stream subscriptions for proper cleanup
  StreamSubscription? _playerStateSubscription;
  StreamSubscription? _positionSubscription;
  StreamSubscription? _durationSubscription;

  void _init() {
    if (_isDisposed) return;

    // Listen to player state
    _playerStateSubscription = _player.playerStateStream.listen(
      _handlePlayerState,
      onError: (error) {
        debugPrint('[TtsAudioPlayer] Player state stream error: $error');
        _handleError(error.toString());
      },
    );

    // Listen to position
    _positionSubscription = _player.positionStream.listen(
      _handlePositionUpdate,
      onError: (error) {
        debugPrint('[TtsAudioPlayer] Position stream error: $error');
      },
    );

    // Listen to duration
    _durationSubscription = _player.durationStream.listen((duration) {
      if (duration != null) {
        _updateStatus(duration: duration);
      }
    });

    _initAudioSession();
  }

  Future<void> _initAudioSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    await session.setActive(true);
  }

  void _handlePlayerState(PlayerState state) {
    if (_isDisposed) return;

    debugPrint(
      '[TtsAudioPlayer] Player state: ${state.processingState}, playing: ${state.playing}',
    );

    TtsPlaybackState newState;

    if (state.processingState == ProcessingState.completed) {
      newState = TtsPlaybackState.completed;

      // ✅ FIX: Only call onCompleted once per playback
      _triggerCompletionOnce();
    } else if (state.processingState == ProcessingState.loading ||
        state.processingState == ProcessingState.buffering) {
      newState = TtsPlaybackState.loading;
    } else if (state.playing) {
      newState = TtsPlaybackState.playing;
    } else if (state.processingState == ProcessingState.idle) {
      // ✅ FIX: Distinguish between initial idle and post-completion idle
      if (_completionCalled) {
        // Already handled completion, stay at completed or go to idle
        newState = TtsPlaybackState.idle;
      } else if (_currentRequest != null) {
        // We have a request but not playing - paused
        newState = TtsPlaybackState.paused;
      } else {
        newState = TtsPlaybackState.idle;
      }
    } else {
      newState = TtsPlaybackState.paused;
    }

    _updateStatus(state: newState);

    // ✅ FIX: Safely call onStateChanged
    _safeCallStateChanged(newState);
  }

  void _handlePositionUpdate(Duration position) {
    if (_isDisposed) return;

    final duration = _player.duration ?? Duration.zero;
    final progress = duration.inMilliseconds > 0
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    _updateStatus(position: position, duration: duration, progress: progress);

    // ✅ FIX: Safely call onProgress
    _safeCallProgress(progress);
  }

  void _handleError(String error) {
    _resolvePlayback(false);
    _updateStatus(state: TtsPlaybackState.error, error: error);
    _currentRequest?.onError?.call(error);
  }

  // ✅ FIX: Ensure completion is called only once per playback session
  void _triggerCompletionOnce() {
    if (_completionCalled) {
      debugPrint('[TtsAudioPlayer] Completion already called, skipping');
      return;
    }

    _completionCalled = true;
    debugPrint('[TtsAudioPlayer] Triggering onCompleted callback');

    // Store reference before potentially clearing
    final request = _currentRequest;

    // Call completion callback
    try {
      request?.onCompleted?.call();
    } catch (e) {
      debugPrint('[TtsAudioPlayer] onCompleted callback error: $e');
    }

    // Resolve the pending playFromFile future only on real completion.
    _resolvePlayback(true);
  }

  /// Completes the pending [playFromFile] future (true = finished normally).
  void _resolvePlayback(bool completed) {
    final completer = _playbackCompleter;
    _playbackCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(completed);
    }
  }

  // ✅ FIX: Safe callback methods with null checks
  void _safeCallStateChanged(TtsPlaybackState state) {
    try {
      _currentRequest?.onStateChanged?.call(state);
    } catch (e) {
      debugPrint('[TtsAudioPlayer] onStateChanged callback error: $e');
    }
  }

  void _safeCallProgress(double progress) {
    try {
      _currentRequest?.onProgress?.call(progress);
    } catch (e) {
      debugPrint('[TtsAudioPlayer] onProgress callback error: $e');
    }
  }

  void _updateStatus({
    String? requestId,
    TtsPlaybackState? state,
    double? progress,
    Duration? position,
    Duration? duration,
    String? error,
    String? text,
    String? audioFilePath,
  }) {
    if (_isDisposed) return;

    _currentStatus = _currentStatus.copyWith(
      requestId: requestId,
      state: state,
      progress: progress,
      position: position,
      duration: duration,
      error: error,
      text: text,
      audioFilePath: audioFilePath,
    );

    if (!_statusController.isClosed) {
      _statusController.add(_currentStatus);
    }
  }

  // ✅ FIX: Reset state for new playback
  void _prepareForNewPlayback(TtsRequest? request, String filePath) {
    // Supersede any previous pending playback future.
    _resolvePlayback(false);
    _completionCalled = false;
    _currentRequest = request;

    debugPrint('[TtsAudioPlayer] New playback: $filePath');
  }

  /// Play audio from bytes
  Future<bool> playFromBytes(Uint8List audioData, {TtsRequest? request}) async {
    if (_isDisposed) return false;

    try {
      // Free the previous temp file before reusing the slot.
      await _cleanupTempFile();

      // Save to temp file first
      final baseDir = await getExternalStorageDirectory();
      final tempDir = baseDir ?? await getTemporaryDirectory();
      final tempFile =
          '${tempDir.path}/tts_playback_${DateTime.now().millisecondsSinceEpoch}.wav';

      await File(tempFile).writeAsBytes(audioData);
      _currentTempFile = tempFile;

      // Notify audio generated
      request?.onAudioGenerated?.call(tempFile, audioData);

      // Play from file
      return await playFromFile(tempFile, request: request);
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Play from bytes error: $e');
      _updateStatus(state: TtsPlaybackState.error, error: e.toString());
      request?.onError?.call(e.toString());
      return false;
    }
  }

  /// Play audio from file
  Future<bool> playFromFile(String filePath, {TtsRequest? request}) async {
    if (_isDisposed) return false;

    try {
      debugPrint('[TtsAudioPlayer] Playing file: $filePath');

      // ✅ FIX: Prepare for new playback (reset completion flag)
      _prepareForNewPlayback(request, filePath);

      _updateStatus(
        requestId: request?.id,
        state: TtsPlaybackState.loading,
        text: request?.text,
        audioFilePath: filePath,
        progress: 0,
        position: Duration.zero,
        error: null,
      );

      // Verify file exists
      final file = File(filePath);
      if (!await file.exists()) {
        throw Exception('Audio file not found: $filePath');
      }

      // ✅ FIX: Stop any current playback first
      await _player.stop();

      // Set file and play
      await _player.setFilePath(filePath);

      // Set speed if specified
      if (request?.speed != null && request!.speed != 1.0) {
        await _player.setSpeed(request.speed);
      }

      // ✅ FIX: just_audio's play() future also completes on pause/stop, so it
      // must not decide whether this call succeeded. Completion is delivered
      // through _triggerCompletionOnce(); stop()/errors resolve false.
      final completer = Completer<bool>();
      _playbackCompleter = completer;
      unawaited(
        _player.play().catchError((Object error) {
          debugPrint('[TtsAudioPlayer] Play error: $error');
          _handleError(error.toString());
        }),
      );

      debugPrint('[TtsAudioPlayer] Playback started successfully');
      return completer.future;
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Play file error: $e');
      _updateStatus(state: TtsPlaybackState.error, error: e.toString());
      request?.onError?.call(e.toString());
      return false;
    }
  }

  /// Starts progressive playback. WAV chunks added with [enqueueStreamChunk]
  /// are played back-to-back. The returned future completes when
  /// [finishStreamingPlayback] has been called and the last chunk played.
  Future<bool> startStreamingPlayback({required TtsRequest request}) {
    if (_isDisposed) return Future<bool>.value(false);
    // Abort any previous stream.
    _completeStream(false);
    _streamChunks.clear();
    _streamChunkIndex = 0;
    _streamPaused = false;
    _streamRequest = request;
    _isStreaming = true;
    _streamCompleter = Completer<bool>();
    return _streamCompleter!.future;
  }

  /// Adds the next WAV chunk to progressive playback.
  void enqueueStreamChunk(Uint8List wav) {
    if (_streamCompleter == null) return; // no active stream
    _streamChunks.add(wav);
    unawaited(_pumpStreamChunks());
  }

  /// Signals that no more chunks will arrive.
  void finishStreamingPlayback() {
    _isStreaming = false;
    unawaited(_pumpStreamChunks());
  }

  /// Aborts progressive playback without calling onCompleted.
  void cancelStreamingPlayback() {
    _isStreaming = false;
    _completeStream(false);
  }

  Future<void> _pumpStreamChunks() async {
    if (_isPumpingStream || _streamCompleter == null) return;
    _isPumpingStream = true;
    try {
      while (_streamChunks.isNotEmpty && !_streamPaused) {
        final wav = _streamChunks.removeFirst();
        final base = _streamRequest;
        if (base == null) break;
        final chunkRequest = _chunkRequest(base, _streamChunkIndex++);
        final finished = await playFromBytes(wav, request: chunkRequest);
        if (!finished) {
          _completeStream(false);
          return;
        }
      }
    } finally {
      _isPumpingStream = false;
    }
    if (!_isStreaming && _streamChunks.isEmpty) {
      _completeStream(true);
    }
  }

  TtsRequest _chunkRequest(TtsRequest base, int index) {
    return TtsRequest(
      id: '${base.id}_chunk_$index',
      text: base.text,
      modelPath: base.modelPath,
      speed: base.speed,
      pitch: base.pitch,
      speakerId: base.speakerId,
      showUi: false,
      onStateChanged: base.onStateChanged,
      onError: base.onError,
      // Completion is reported once for the whole utterance by
      // _completeStream(); a per-chunk completion would make audiobooks
      // advance a page in the middle of a page.
    );
  }

  void _completeStream(bool success) {
    final completer = _streamCompleter;
    _streamCompleter = null;
    _streamChunks.clear();
    _isStreaming = false;
    final request = _streamRequest;
    _streamRequest = null;
    if (success) {
      try {
        request?.onCompleted?.call();
      } catch (e) {
        debugPrint('[TtsAudioPlayer] onCompleted callback error: $e');
      }
    }
    if (completer != null && !completer.isCompleted) {
      completer.complete(success);
    }
  }

  /// Play (resume)
  Future<void> play() async {
    if (_isDisposed) return;

    try {
      if (_streamPaused) {
        _streamPaused = false;
        unawaited(_pumpStreamChunks());
      }
      await _player.play();
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Play error: $e');
    }
  }

  /// Pause
  Future<void> pause() async {
    if (_isDisposed) return;

    try {
      _streamPaused = true;
      await _player.pause();
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Pause error: $e');
    }
  }

  /// Toggle play/pause
  Future<void> togglePlayPause() async {
    try {
      if (_player.playing == true) {
        await pause();
      } else {
        await play();
      }
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Toggle play/pause error: $e');
    }
  }

  /// Force stop without async operations (for dispose/emergency)
  void forceStop() {
    try {
      debugPrint('[TtsAudioPlayer] Force stop called');

      // Mark completion as called to prevent callbacks
      _completionCalled = true;

      _resolvePlayback(false);
      _completeStream(false);

      _player.stop();

      _currentStatus = const TtsStatus(state: TtsPlaybackState.idle);
      _currentRequest = null;

      if (!_statusController.isClosed) {
        _statusController.add(_currentStatus);
      }
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Force stop error: $e');
    }
  }

  /// Stop playback
  Future<void> stop() async {
    if (_isDisposed) return;

    try {
      debugPrint('[TtsAudioPlayer] Stop called');

      // Mark as completed to prevent spurious callbacks
      _completionCalled = true;

      _resolvePlayback(false);
      _completeStream(false);

      await _player.stop();

      _currentRequest = null;

      _updateStatus(
        state: TtsPlaybackState.idle,
        progress: 0,
        position: Duration.zero,
      );

      await _cleanupTempFile();
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Stop error: $e');
    }
  }

  /// Seek to position
  Future<void> seek(Duration position) async {
    if (_isDisposed) return;

    try {
      await _player.seek(position);
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Seek error: $e');
    }
  }

  /// Seek to percentage (0.0 - 1.0)
  Future<void> seekToPercentage(double percentage) async {
    final duration = _player.duration;
    if (duration != null) {
      final position = Duration(
        milliseconds: (duration.inMilliseconds * percentage.clamp(0.0, 1.0))
            .round(),
      );
      await seek(position);
    }
  }

  /// Set playback speed
  Future<void> setSpeed(double speed) async {
    if (_isDisposed) return;

    try {
      await _player.setSpeed(speed.clamp(0.5, 3.0));
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Set speed error: $e');
    }
  }

  /// Clean up temp file
  Future<void> _cleanupTempFile() async {
    if (_currentTempFile != null) {
      try {
        final file = File(_currentTempFile!);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
      _currentTempFile = null;
    }
  }

  /// Is currently playing
  bool get isPlaying => _player.playing;

  /// Current position
  Duration get position => _player.position;

  /// Total duration
  Duration? get duration => _player.duration;

  /// Dispose player and cleanup
  Future<void> dispose() async {
    if (_isDisposed) return;

    try {
      debugPrint('[TtsAudioPlayer] Disposing...');

      // Stop (and clean the temp file) before flipping the disposed flag;
      // stop() returns early once _isDisposed is true and would leak the
      // temp WAV.
      cancelStreamingPlayback();
      await stop();
      _isDisposed = true;

      // Cancel subscriptions
      await _playerStateSubscription?.cancel();
      await _positionSubscription?.cancel();
      await _durationSubscription?.cancel();

      await _player.dispose();

      if (!_statusController.isClosed) {
        await _statusController.close();
      }

      _instance = null;
      debugPrint('[TtsAudioPlayer] Disposed');
    } catch (e) {
      debugPrint('[TtsAudioPlayer] Dispose error: $e');
    }
  }
}
