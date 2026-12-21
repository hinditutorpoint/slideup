import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../../ai_models/services/ai_model_manager.dart';
import '../../ai_models/services/model_archive_extractor.dart';
import 'pcm_ring_buffer.dart';

/// Streams the audio of a locally playing video into an on-device sherpa-onnx
/// streaming recognizer and publishes partial/final captions.
///
/// The pipeline is fully offline: the WAV is decoded once with FFmpeg, then
/// samples are paced against the player position into a bounded drop-oldest
/// ring buffer. A worker isolate owns the [sherpa.OnlineRecognizer] so audio
/// inference never blocks the UI thread. When the recognizer falls behind,
/// [PcmRingBuffer] discards stale audio instead of letting captions queue past
/// the end of the video.
class StreamingCaptionService {
  StreamingCaptionService._();

  static final StreamingCaptionService instance = StreamingCaptionService._();

  static const int _sampleRate = 16000;

  /// 0.5 s per recognizer feed: enough context for a good decode without a
  /// long round-trip latency.
  static const int _feedChunkSamples = _sampleRate ~/ 2;

  /// At most four seconds of unprocessed audio. Older samples are worthless
  /// for live captions and are dropped.
  static const int _ringCapacitySamples = _sampleRate * 4;

  /// Matches the offline AI pipeline's per-task audio cap.
  static const int _maxAudioSeconds = 900;

  /// Current caption line (partial or final, optionally with translation).
  final ValueNotifier<String> liveText = ValueNotifier<String>('');

  /// Whether a streaming session is active (drives the player overlay/toggle).
  final ValueNotifier<bool> isRunning = ValueNotifier<bool>(false);

  SendPort? _commandPort;
  ReceivePort? _receivePort;
  Isolate? _worker;
  PcmRingBuffer? _ring;
  Int16List? _pcm;
  Timer? _pumpTimer;
  String? _wavPath;
  String? _sessionVideoPath;
  Duration _lastPosition = Duration.zero;
  int _cursorSample = 0;
  bool _workerReady = false;
  bool _feedInFlight = false;
  bool _stopping = false;
  bool _finishSent = false;
  int _rtfLogCounter = 0;
  bool _translationWarned = false;

  /// Invalidates worker messages from a previous session/seek. Every feed,
  /// reset and finish carries the epoch it was sent in; late replies from an
  /// older epoch are ignored.
  int _epoch = 0;

  /// Monotonic id of the latest final segment, used to drop translation
  /// results that finish after a newer sentence arrived.
  int _finalSeq = 0;

  int _lastLoggedDroppedSamples = 0;
  Completer<void>? _flushDone;
  Future<void>? _stopFuture;
  bool _workerDone = false;

  static int get _threads {
    final cores = Platform.numberOfProcessors;
    return cores <= 1 ? 1 : (cores - 1).clamp(2, 4);
  }

  /// Starts live captions for [videoPath].
  ///
  /// Returns false when no streaming model is available or the audio cannot be
  /// decoded; callers should then fall back to the background Whisper SRT path
  /// instead of queueing captions behind playback.
  ///
  /// [position] / [currentPath] / [isPlaying] are polled every ~120 ms so the
  /// pipeline follows play, pause and seek without owning the player.
  /// [translateFinal] is invoked only for finalized sentences (never partials)
  /// and only when [translateToHindi] is true. No offline translator ships
  /// with the app, so the caller may pass null to keep English captions.
  Future<bool> start({
    required String videoPath,
    required Duration Function() position,
    required String Function() currentPath,
    bool Function()? isPlaying,
    bool translateToHindi = false,
    Future<String?> Function(String english)? translateFinal,
  }) async {
    await stop();

    final model = await _prepareModel();
    if (model == null) {
      debugPrint(
        '🎙️ Streaming captions unavailable: no streaming model prepared.',
      );
      return false;
    }

    final tempDir = await getTemporaryDirectory();
    final wavPath =
        '${tempDir.path}/stream_caption_${DateTime.now().microsecondsSinceEpoch}.wav';
    if (!await _extractWav(videoPath, wavPath)) {
      await _deleteQuietly(wavPath);
      debugPrint(
        '🎙️ Streaming captions unavailable: audio extraction failed.',
      );
      return false;
    }
    final pcm = await _readWavPcm16(wavPath);
    if (pcm == null || pcm.isEmpty) {
      await _deleteQuietly(wavPath);
      debugPrint('🎙️ Streaming captions unavailable: empty audio.');
      return false;
    }

    _wavPath = wavPath;
    _pcm = pcm;
    _ring = PcmRingBuffer(capacitySamples: _ringCapacitySamples);
    _sessionVideoPath = videoPath;
    _cursorSample = 0;
    _lastPosition = Duration.zero;
    _workerReady = false;
    _feedInFlight = false;
    _finishSent = false;
    _rtfLogCounter = 0;
    _translationWarned = false;
    _stopping = false;
    _finalSeq = 0;
    _lastLoggedDroppedSamples = 0;
    _workerDone = false;

    final int8 = model.encoder.toLowerCase().endsWith('.int8.onnx');
    debugPrint(
      '🎙️ Streaming captions: ${int8 ? 'INT8' : 'FP32'} model, '
      'threads=${model.threads}, pcm=${pcm.length ~/ _sampleRate}s',
    );

    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final ready = Completer<SendPort?>();
    receivePort.listen((message) {
      _handleWorkerMessage(
        message,
        ready: ready,
        translateFinal: translateFinal,
        translateToHindi: translateToHindi,
        threads: model.threads,
      );
    });

    try {
      _worker = await Isolate.spawn<List<Object?>>(
        _streamingCaptionEntry,
        <Object?>[
          receivePort.sendPort,
          model.encoder,
          model.decoder,
          model.joiner,
          model.tokens,
          model.threads,
        ],
        onExit: receivePort.sendPort,
        onError: receivePort.sendPort,
      );
    } catch (e) {
      debugPrint('🎙️ Streaming caption worker failed to start: $e');
      receivePort.close();
      _receivePort = null;
      await _deleteQuietly(wavPath);
      _wavPath = null;
      _pcm = null;
      _ring = null;
      return false;
    }

    // Loading a streaming ONNX model on a low-end device (debug JIT, heavy
    // memory pressure) can take much longer than 15 s; give it a minute.
    final commandPort = await ready.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () => null,
    );
    if (commandPort == null) {
      debugPrint('🎙️ Streaming caption worker did not become ready.');
      await stop();
      return false;
    }
    _commandPort = commandPort;
    isRunning.value = true;

    _pumpTimer = Timer.periodic(const Duration(milliseconds: 120), (_) {
      _pump(position: position, currentPath: currentPath, isPlaying: isPlaying);
    });
    return true;
  }

  /// Stops the session and removes the temporary WAV.
  ///
  /// [flush] decodes whatever is buffered in the recognizer before shutdown so
  /// the last sentence is not lost. Concurrent callers share the same cleanup
  /// future, so a second call never tears down a session that is still being
  /// cleaned up (or a brand-new session opened from [start]).
  Future<void> stop({bool flush = false}) {
    final pending = _stopFuture;
    if (pending != null) return pending;
    final future = _stopInternal(flush: flush);
    _stopFuture = future;
    return future.whenComplete(() {
      if (identical(_stopFuture, future)) _stopFuture = null;
    });
  }

  Future<void> _stopInternal({required bool flush}) async {
    _stopping = true;
    final hadSession = _worker != null || _pumpTimer != null || _ring != null;
    _pumpTimer?.cancel();
    _pumpTimer = null;

    if (flush && _commandPort != null && !_workerDone) {
      final done = Completer<void>();
      _flushDone = done;
      _commandPort!.send(<String, Object?>{'type': 'finish', 'epoch': _epoch});
      await done.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          debugPrint(
            '🎙️ Streaming caption flush timed out; stopping worker anyway.',
          );
        },
      );
      _flushDone = null;
    }

    // Invalidate every in-flight reply before tearing the worker down.
    _epoch++;
    _commandPort = null;
    _worker?.kill(priority: Isolate.beforeNextEvent);
    _worker = null;
    _receivePort?.close();
    _receivePort = null;
    _ring = null;
    _pcm = null;
    _cursorSample = 0;
    _lastPosition = Duration.zero;
    _workerReady = false;
    _feedInFlight = false;
    _finishSent = false;
    _sessionVideoPath = null;
    _lastLoggedDroppedSamples = 0;
    _workerDone = false;

    final wav = _wavPath;
    _wavPath = null;
    if (wav != null) await _deleteQuietly(wav);

    liveText.value = '';
    isRunning.value = false;
    _stopping = false;
    if (hadSession) debugPrint('🎙️ Streaming captions stopped');
  }

  Future<
    ({
      String encoder,
      String decoder,
      String joiner,
      String tokens,
      int threads,
    })?
  >
  _prepareModel() async {
    final manager = AiModelManager.instance;
    final modelsDir = await manager.getModelsDirectory();
    final extractDir = ModelArchiveExtractor.extractDirPath(
      modelId: 'auto_captions_streaming',
      modelsDirPath: modelsDir.path,
    );

    ({String encoder, String decoder, String joiner, String tokens})? files;
    final archive = await manager.getLocalPathIfDownloaded(
      'auto_captions_streaming',
    );
    if (archive != null) {
      files = await ModelArchiveExtractor.ensureStreamingExtractedIsolated(
        archivePath: archive,
        extractDir: extractDir,
      );
    }
    files ??= ModelArchiveExtractor.findStreamingFiles(extractDir);
    if (files == null) return null;
    return (
      encoder: files.encoder,
      decoder: files.decoder,
      joiner: files.joiner,
      tokens: files.tokens,
      threads: _threads,
    );
  }

  Future<bool> _extractWav(String inputPath, String outputPath) async {
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-i',
      inputPath,
      '-t',
      '$_maxAudioSeconds',
      '-vn',
      '-ac',
      '1',
      '-ar',
      '$_sampleRate',
      '-f',
      'wav',
      outputPath,
    ]);
    final rc = await session.getReturnCode();
    return ReturnCode.isSuccess(rc) && await File(outputPath).exists();
  }

  Future<Int16List?> _readWavPcm16(String wavPath) async {
    final bytes = await File(wavPath).readAsBytes();
    if (bytes.length < 44) return null;
    final data = ByteData.sublistView(bytes);
    var offset = 12; // Skip "RIFF" + size + "WAVE".
    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final size = data.getUint32(offset + 4, Endian.little);
      final body = offset + 8;
      if (id == 'data') {
        final available = math.min(size, bytes.length - body);
        final count = available ~/ 2;
        final start = bytes.offsetInBytes + body;
        // Android is little-endian: reinterpret the WAV samples in place
        // instead of converting millions of samples on the UI isolate (which
        // caused skipped frames when playback started).
        if (Endian.host == Endian.little && start.isEven) {
          return Int16List.view(bytes.buffer, start, count);
        }
        final out = Int16List(count);
        for (var i = 0; i < count; i++) {
          out[i] = data.getInt16(body + i * 2, Endian.little);
        }
        return out;
      }
      offset = body + size + (size.isOdd ? 1 : 0);
    }
    return null;
  }

  void _pump({
    required Duration Function() position,
    required String Function() currentPath,
    bool Function()? isPlaying,
  }) {
    if (_stopping) return;
    final pcm = _pcm;
    final ring = _ring;
    if (pcm == null || ring == null) return;

    if (currentPath() != _sessionVideoPath) {
      unawaited(stop());
      return;
    }

    final pos = position();
    if (pos < Duration.zero) return;
    final targetSample = (pos.inMilliseconds * _sampleRate ~/ 1000).clamp(
      0,
      pcm.length,
    );
    final lastSample = (_lastPosition.inMilliseconds * _sampleRate ~/ 1000)
        .clamp(0, pcm.length);
    final delta = targetSample - lastSample;

    // A jump larger than the pump interval means the user seeked: stale audio
    // and the decoder state no longer match the new position.
    if (delta < -_sampleRate ~/ 2 || delta > _sampleRate * 2) {
      if (_workerDone) {
        // The recognizer was already flushed at the end of the audio; a seek
        // now needs a fresh session (the worker cannot be reset anymore).
        unawaited(stop());
        return;
      }
      _cursorSample = targetSample;
      ring.clear();
      liveText.value = '';
      _epoch++;
      _workerReady = false;
      _feedInFlight = false;
      _lastLoggedDroppedSamples = 0;
      _commandPort?.send(<String, Object?>{'type': 'reset', 'epoch': _epoch});
    } else if (targetSample > _cursorSample) {
      final end = math.min(targetSample, pcm.length);
      if (end > _cursorSample) {
        final chunk = Float32List(end - _cursorSample);
        for (var i = 0; i < chunk.length; i++) {
          chunk[i] = pcm[_cursorSample + i] / 32768.0;
        }
        ring.add(chunk);
        _cursorSample = end;
        final dropped = ring.droppedSamples;
        if (dropped - _lastLoggedDroppedSamples >= _sampleRate) {
          debugPrint(
            '🎙️ Streaming captions lagging: dropped '
            '${dropped - _lastLoggedDroppedSamples} stale samples '
            '(total $dropped), keeping audio aligned with playback.',
          );
          _lastLoggedDroppedSamples = dropped;
        }
      }
    }
    _lastPosition = pos;

    final playing = isPlaying?.call() ?? true;
    if (!playing) return;

    if (_workerReady && !_feedInFlight && ring.isNotEmpty) {
      final chunk = ring.take(_feedChunkSamples);
      _workerReady = false;
      _feedInFlight = true;
      _commandPort?.send(<String, Object?>{
        'type': 'feed',
        'samples': chunk,
        'epoch': _epoch,
      });
    }

    // End of audio: flush the recognizer once so the trailing sentence is
    // emitted even when no endpoint silence follows it.
    if (!_finishSent &&
        _workerReady &&
        !_feedInFlight &&
        ring.isEmpty &&
        _cursorSample >= pcm.length) {
      _finishSent = true;
      _commandPort?.send(<String, Object?>{'type': 'finish', 'epoch': _epoch});
    }
  }

  void _handleWorkerMessage(
    Object? message, {
    required Completer<SendPort?> ready,
    Future<String?> Function(String english)? translateFinal,
    required bool translateToHindi,
    required int threads,
  }) {
    if (message == null) return; // Isolate exited (onExit).
    if (message is List) {
      // Isolate.spawn onError payload: [error, stackTrace].
      debugPrint('🎙️ Streaming caption worker error: ${message.first}');
      if (!ready.isCompleted) ready.complete(null);
      return;
    }
    if (message is! Map) return;

    final type = message['type'];
    final epoch = (message['epoch'] as num?)?.toInt();
    const epochTagged = {'partial', 'final', 'processed', 'done'};
    if (epochTagged.contains(type) && epoch != _epoch) {
      // Late reply from a previous session or a pre-seek decoder state.
      return;
    }

    switch (type) {
      case 'ready':
        if (!ready.isCompleted) ready.complete(message['cmd'] as SendPort?);
        debugPrint(
          '🎙️ Streaming caption worker ready: threads=${message['threads']}',
        );
      case 'partial':
        final text = (message['text'] as String?)?.trim() ?? '';
        if (text.isNotEmpty) liveText.value = text;
      case 'final':
        final text = (message['text'] as String?)?.trim() ?? '';
        if (text.isEmpty) return;
        final seq = ++_finalSeq;
        final epochAtFinal = _epoch;
        liveText.value = text;
        if (!translateToHindi) return;
        if (translateFinal == null) {
          if (!_translationWarned) {
            _translationWarned = true;
            debugPrint(
              '🎙️ Hindi translation skipped: no offline translator '
              'configured (final captions stay in English).',
            );
          }
          return;
        }
        unawaited(() async {
          try {
            final hindi = await translateFinal(text);
            final translated = hindi?.trim() ?? '';
            if (translated.isEmpty) return;
            // Drop the result when captions stopped, the session/seek changed,
            // or a newer final segment already replaced this one. The sequence
            // check (not the text) also rejects a stale translation when the
            // next sentence happens to be identical.
            final stillCurrent = seq == _finalSeq;
            if (!isRunning.value || epochAtFinal != _epoch || !stillCurrent) {
              return;
            }
            liveText.value = '$text\n$translated';
          } catch (e) {
            debugPrint('🎙️ Final caption translation failed: $e');
          }
        }());
      case 'processed':
        _workerReady = true;
        _feedInFlight = false;
        final audioMs = (message['audioMs'] as num?)?.toDouble() ?? 0;
        final inferMs = (message['inferMs'] as num?)?.toDouble() ?? 0;
        if (audioMs > 0) {
          _rtfLogCounter++;
          if (_rtfLogCounter % 10 == 0) {
            final rtf = inferMs / audioMs;
            debugPrint(
              '🎙️ Streaming caption RTF ${rtf.toStringAsFixed(3)} '
              '(infer ${inferMs.toStringAsFixed(0)} ms / '
              'audio ${audioMs.toStringAsFixed(0)} ms), threads=$threads',
            );
          }
        }
      case 'error':
        _workerDone = true;
        debugPrint('🎙️ Streaming caption worker error: ${message['message']}');
        if (!ready.isCompleted) ready.complete(null);
      case 'done':
        _workerDone = true;
        debugPrint('🎙️ Streaming caption worker finished.');
        final flush = _flushDone;
        if (flush != null && !flush.isCompleted) flush.complete();
    }
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort cleanup only.
    }
  }
}

/// Worker isolate: owns the streaming recognizer for its whole lifetime.
void _streamingCaptionEntry(List<Object?> args) {
  final mainPort = args[0] as SendPort;
  final encoder = args[1] as String;
  final decoder = args[2] as String;
  final joiner = args[3] as String;
  final tokens = args[4] as String;
  final threads = args[5] as int;

  final commandPort = ReceivePort();
  try {
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: encoder,
            decoder: decoder,
            joiner: joiner,
          ),
          tokens: tokens,
          numThreads: threads,
          provider: 'cpu',
          debug: false,
        ),
        decodingMethod: 'greedy_search',
        enableEndpoint: true,
        rule1MinTrailingSilence: 1.0,
        rule2MinTrailingSilence: 0.8,
        rule3MinUtteranceLength: 20,
      ),
    );
    final stream = recognizer.createStream();
    var lastPartial = '';
    var epoch = 0;

    mainPort.send(<String, Object?>{
      'type': 'ready',
      'cmd': commandPort.sendPort,
      'threads': threads,
    });

    commandPort.listen((message) {
      if (message is! Map) return;
      epoch = (message['epoch'] as num?)?.toInt() ?? epoch;
      switch (message['type']) {
        case 'feed':
          final samples = message['samples'] as Float32List;
          final audioMs = samples.length * 1000 / 16000;
          final watch = Stopwatch()..start();
          stream.acceptWaveform(samples: samples, sampleRate: 16000);
          while (recognizer.isReady(stream)) {
            recognizer.decode(stream);
          }
          watch.stop();
          final result = recognizer.getResult(stream);
          final text = result.text.trim();
          if (recognizer.isEndpoint(stream)) {
            if (text.isNotEmpty) {
              mainPort.send(<String, Object?>{
                'type': 'final',
                'text': text,
                'epoch': epoch,
              });
            }
            recognizer.reset(stream);
            lastPartial = '';
          } else if (text.isNotEmpty && text != lastPartial) {
            lastPartial = text;
            mainPort.send(<String, Object?>{
              'type': 'partial',
              'text': text,
              'epoch': epoch,
            });
          }
          mainPort.send(<String, Object?>{
            'type': 'processed',
            'audioMs': audioMs,
            'inferMs': watch.elapsedMilliseconds,
            'threads': threads,
            'epoch': epoch,
          });
        case 'reset':
          recognizer.reset(stream);
          lastPartial = '';
          mainPort.send(<String, Object?>{
            'type': 'processed',
            'audioMs': 0,
            'inferMs': 0,
            'epoch': epoch,
          });
        case 'finish':
          stream.inputFinished();
          while (recognizer.isReady(stream)) {
            recognizer.decode(stream);
          }
          final result = recognizer.getResult(stream);
          final text = result.text.trim();
          if (text.isNotEmpty) {
            mainPort.send(<String, Object?>{
              'type': 'final',
              'text': text,
              'epoch': epoch,
            });
          }
          mainPort.send(<String, Object?>{'type': 'done', 'epoch': epoch});
          stream.free();
          recognizer.free();
          commandPort.close();
      }
    });
  } catch (e) {
    mainPort.send(<String, Object?>{'type': 'error', 'message': '$e'});
    commandPort.close();
  }
}
