import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/ai_model_spec.dart';
import 'ai_model_manager.dart';
import 'model_archive_extractor.dart';

class CaptionSegment {
  final Duration start;
  final Duration end;
  final String text;
  const CaptionSegment({
    required this.start,
    required this.end,
    required this.text,
  });
}

class SpeechSpan {
  final Duration start;
  final Duration end;
  const SpeechSpan({required this.start, required this.end});
}

class DetectedSoundEvent {
  final String name;
  final double probability;
  const DetectedSoundEvent({required this.name, required this.probability});
}

class AiTaskResult<T> {
  final bool success;
  final T? data;
  final String? error;
  const AiTaskResult.ok(this.data) : success = true, error = null;
  const AiTaskResult.fail(this.error) : success = false, data = null;
}

/// Crash-safe, memory-bounded on-device AI service powered by the existing
/// `sherpa_onnx` runtime (zero duplicate libonnxruntime.so conflicts).
class AiMediaService {
  AiMediaService._();
  static final AiMediaService instance = AiMediaService._();

  // Whisper's encoder always consumes 30 s of audio per pass, so decoding in
  // 30 s chunks avoids paying for two padded encoder passes per 30 s of speech.
  static const int _chunkSeconds = 30;
  static const int _sampleRate = 16000;

  /// CPU threads for Whisper: keep one core for UI/audio playback and cap at
  /// 4 (diminishing returns and thermal throttling on mobile SoCs).
  static int _whisperThreads() {
    final cores = Platform.numberOfProcessors;
    if (cores <= 1) return 1;
    return (cores - 1).clamp(2, 4);
  }

  /// Upper bound for sherpa-ONNX audio tasks. The full mono WAV is loaded into
  /// RAM as float32 (~230 MB per hour of video), so very long inputs must be
  /// trimmed first to avoid OOM crashes on mid-range devices.
  static const int _maxAudioSeconds = 900; // 15 minutes
  static const int _audioWindowSeconds = 300; // 5-minute streaming window
  bool _busy = false;
  bool get isBusy => _busy;

  // ── 1. Noise Reduction (GTCRN ONNX) ──────────────────────────────────────

  Future<AiTaskResult<String>> denoiseVideoAudio({
    required String videoPath,
    required String outputM4aPath,
  }) async {
    if (_busy) {
      return const AiTaskResult.fail('Another AI task is already running.');
    }
    final modelPath = await AiModelManager.instance.getLocalPathIfDownloaded(
      'noise_reduction_gtcrn',
    );
    if (modelPath == null) {
      return const AiTaskResult.fail(
        'Noise Reduction model not downloaded. Open Settings → AI Models.',
      );
    }
    if (videoPath.isEmpty || !await File(videoPath).exists()) {
      return const AiTaskResult.fail('Source video file not found.');
    }
    final tooLong = await _checkAudioDuration(videoPath, 'Noise Reduction');
    if (tooLong != null) return AiTaskResult.fail(tooLong);

    _busy = true;
    final tmpDir = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final inWav = '${tmpDir.path}/ai_denoise_in_$stamp.wav';
    final outWav = '${tmpDir.path}/ai_denoise_out_$stamp.wav';

    try {
      final extracted = await _extractMonoWav(videoPath, inWav);
      if (!extracted) {
        return const AiTaskResult.fail('Video has no readable audio track.');
      }

      final ok = await Isolate.run(
        () =>
            _denoiseIsolate(modelPath: modelPath, inWav: inWav, outWav: outWav),
      );
      if (!ok || !await File(outWav).exists()) {
        return const AiTaskResult.fail('Noise reduction failed on audio.');
      }

      final encoded = await _encodeWavToM4a(outWav, outputM4aPath);
      if (!encoded || !await File(outputM4aPath).exists()) {
        return const AiTaskResult.fail('Failed to encode cleaned audio.');
      }

      return AiTaskResult.ok(outputM4aPath);
    } catch (e) {
      debugPrint('denoiseVideoAudio error: $e');
      return AiTaskResult.fail('Noise reduction error: $e');
    } finally {
      await _safeDelete(inWav);
      await _safeDelete(outWav);
      _busy = false;
    }
  }

  static bool _denoiseIsolate({
    required String modelPath,
    required String inWav,
    required String outWav,
  }) {
    sherpa.initBindings();
    final wave = sherpa.readWave(inWav);
    if (wave.samples.isEmpty || wave.sampleRate <= 0) return false;

    final config = sherpa.OfflineSpeechDenoiserConfig(
      model: sherpa.OfflineSpeechDenoiserModelConfig(
        gtcrn: sherpa.OfflineSpeechDenoiserGtcrnModelConfig(model: modelPath),
        numThreads: 2,
        debug: false,
        provider: 'cpu',
      ),
    );

    sherpa.OfflineSpeechDenoiser? denoiser;
    try {
      denoiser = sherpa.OfflineSpeechDenoiser(config);
      final chunkLen = wave.sampleRate * _chunkSeconds;
      final outChunks = <Float32List>[];
      int outSr = denoiser.sampleRate > 0
          ? denoiser.sampleRate
          : wave.sampleRate;
      int totalOut = 0;

      for (int offset = 0; offset < wave.samples.length; offset += chunkLen) {
        final end = (offset + chunkLen).clamp(0, wave.samples.length);
        final slice = Float32List.sublistView(wave.samples, offset, end);
        if (slice.isEmpty) continue;
        final result = denoiser.run(
          samples: slice,
          sampleRate: wave.sampleRate,
        );
        if (result.samples.isNotEmpty) {
          outChunks.add(result.samples);
          totalOut += result.samples.length;
          if (result.sampleRate > 0) outSr = result.sampleRate;
        }
      }

      if (totalOut == 0) return false;
      final merged = Float32List(totalOut);
      int cursor = 0;
      for (final c in outChunks) {
        merged.setAll(cursor, c);
        cursor += c.length;
      }

      return sherpa.writeWave(
        filename: outWav,
        samples: merged,
        sampleRate: outSr,
      );
    } finally {
      denoiser?.free();
    }
  }

  // ── 2. Auto-Cut Silence (Silero VAD ONNX) ────────────────────────────────

  Future<AiTaskResult<List<SpeechSpan>>> detectSpeechSpans({
    required String videoPath,
    double minSilenceSeconds = 0.5,
    double minSpeechSeconds = 0.25,
  }) async {
    if (_busy) {
      return const AiTaskResult.fail('Another AI task is already running.');
    }
    final modelPath = await AiModelManager.instance.getLocalPathIfDownloaded(
      'auto_cut_silero_vad',
    );
    if (modelPath == null) {
      return const AiTaskResult.fail(
        'Auto-Cut Silence model not downloaded. Open Settings → AI Models.',
      );
    }
    if (videoPath.isEmpty || !await File(videoPath).exists()) {
      return const AiTaskResult.fail('Source video file not found.');
    }

    _busy = true;
    final tmpDir = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final inWav = '${tmpDir.path}/ai_vad_in_$stamp.wav';

    try {
      final durationSec = await _probeDurationSeconds(videoPath);
      final allRaw = <({int startMs, int endMs})>[];

      if (durationSec == null) {
        // Duration unknown: process one bounded window.
        final extracted = await _extractMonoWav(
          videoPath,
          inWav,
          maxSeconds: _maxAudioSeconds,
        );
        if (!extracted) {
          return const AiTaskResult.fail('Video has no readable audio track.');
        }
        allRaw.addAll(
          await Isolate.run(
            () => _vadIsolate(
              modelPath: modelPath,
              wavPath: inWav,
              minSilenceSeconds: minSilenceSeconds,
              minSpeechSeconds: minSpeechSeconds,
              offsetMs: 0,
            ),
          ),
        );
      } else {
        for (int start = 0; start < durationSec; start += _audioWindowSeconds) {
          final extracted = await _extractMonoWav(
            videoPath,
            inWav,
            startSeconds: start,
            maxSeconds: _audioWindowSeconds,
          );
          if (!extracted) {
            if (start == 0) {
              return const AiTaskResult.fail(
                'Video has no readable audio track.',
              );
            }
            break;
          }
          final raw = await Isolate.run(
            () => _vadIsolate(
              modelPath: modelPath,
              wavPath: inWav,
              minSilenceSeconds: minSilenceSeconds,
              minSpeechSeconds: minSpeechSeconds,
              offsetMs: start * 1000,
            ),
          );
          allRaw.addAll(raw);
          await _safeDelete(inWav);
        }
      }

      final spans = [
        for (final r in allRaw)
          SpeechSpan(
            start: Duration(milliseconds: r.startMs),
            end: Duration(milliseconds: r.endMs),
          ),
      ];
      if (spans.isEmpty) {
        return const AiTaskResult.fail('No speech segments detected.');
      }
      return AiTaskResult.ok(spans);
    } catch (e) {
      debugPrint('detectSpeechSpans error: $e');
      return AiTaskResult.fail('Silence detection error: $e');
    } finally {
      await _safeDelete(inWav);
      _busy = false;
    }
  }

  static List<({int startMs, int endMs})> _vadIsolate({
    required String modelPath,
    required String wavPath,
    required double minSilenceSeconds,
    required double minSpeechSeconds,
    int offsetMs = 0,
  }) {
    sherpa.initBindings();
    final wave = sherpa.readWave(wavPath);
    if (wave.samples.isEmpty || wave.sampleRate <= 0) return const [];

    const windowSize = 512;
    final config = sherpa.VadModelConfig(
      sileroVad: sherpa.SileroVadModelConfig(
        model: modelPath,
        threshold: 0.5,
        minSilenceDuration: minSilenceSeconds,
        minSpeechDuration: minSpeechSeconds,
        windowSize: windowSize,
        maxSpeechDuration: 30.0,
      ),
      sampleRate: wave.sampleRate,
      numThreads: 1,
      provider: 'cpu',
      debug: false,
    );

    sherpa.VoiceActivityDetector? vad;
    final results = <({int startMs, int endMs})>[];
    try {
      vad = sherpa.VoiceActivityDetector(
        config: config,
        bufferSizeInSeconds: 60.0,
      );

      for (
        int offset = 0;
        offset + windowSize <= wave.samples.length;
        offset += windowSize
      ) {
        final chunk = Float32List.sublistView(
          wave.samples,
          offset,
          offset + windowSize,
        );
        vad.acceptWaveform(chunk);
        while (!vad.isEmpty()) {
          final seg = vad.front();
          vad.pop();
          if (seg.samples.isNotEmpty) {
            final startMs = (seg.start * 1000 / wave.sampleRate).round();
            final endMs =
                ((seg.start + seg.samples.length) * 1000 / wave.sampleRate)
                    .round();
            if (endMs > startMs + 120) {
              results.add((
                startMs: startMs + offsetMs,
                endMs: endMs + offsetMs,
              ));
            }
          }
        }
      }

      vad.flush();
      while (!vad.isEmpty()) {
        final seg = vad.front();
        vad.pop();
        if (seg.samples.isNotEmpty) {
          final startMs = (seg.start * 1000 / wave.sampleRate).round();
          final endMs =
              ((seg.start + seg.samples.length) * 1000 / wave.sampleRate)
                  .round();
          if (endMs > startMs + 120) {
            results.add((startMs: startMs + offsetMs, endMs: endMs + offsetMs));
          }
        }
      }
      return results;
    } finally {
      vad?.free();
    }
  }

  // ── 3. Auto-Captions (Whisper Tiny Multi / EN) + Optional Punctuation ────

  Future<AiTaskResult<List<CaptionSegment>>> generateCaptions({
    required String videoPath,
    String language = 'en',
    void Function(double progress, String label)? onProgress,
  }) async {
    void report(double progress, String label) {
      try {
        onProgress?.call(progress.clamp(0.0, 1.0), label);
      } catch (_) {}
    }

    if (_busy) {
      return const AiTaskResult.fail('Another AI task is already running.');
    }
    // Prefer multilingual Whisper if user downloaded it, otherwise English.
    final multiPath = await AiModelManager.instance.getLocalPathIfDownloaded(
      'auto_captions_whisper_multi',
    );
    final enPath = await AiModelManager.instance.getLocalPathIfDownloaded(
      'auto_captions_whisper_tiny',
    );
    final archivePath = multiPath ?? enPath;
    final isMulti = multiPath != null;

    if (archivePath == null) {
      return const AiTaskResult.fail(
        'Auto-Captions model not downloaded. Open Settings → AI Models.',
      );
    }
    if (videoPath.isEmpty || !await File(videoPath).exists()) {
      return const AiTaskResult.fail('Source video file not found.');
    }

    // Optional Auto-Punctuation model (silently skipped if not downloaded).
    final punctArchivePath = await AiModelManager.instance
        .getLocalPathIfDownloaded('auto_punctuation_en');

    _busy = true;
    final tmpDir = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final inWav = '${tmpDir.path}/ai_cap_in_$stamp.wav';

    try {
      final modelsDir = await AiModelManager.instance.getModelsDirectory();
      report(0.01, 'Preparing caption model...');
      final extractDir = ModelArchiveExtractor.extractDirPath(
        modelId: isMulti
            ? 'auto_captions_whisper_multi'
            : 'auto_captions_whisper_tiny',
        modelsDirPath: modelsDir.path,
      );

      final paths = await ModelArchiveExtractor.ensureWhisperExtractedIsolated(
        archivePath: archivePath,
        extractDir: extractDir,
      );
      if (paths == null) {
        return const AiTaskResult.fail(
          'Failed to extract Whisper model files.',
        );
      }

      ({String model, String vocab})? punctPaths;
      if (punctArchivePath != null && language == 'en') {
        punctPaths = await ModelArchiveExtractor.ensurePunctExtractedIsolated(
          archivePath: punctArchivePath,
          extractDir: ModelArchiveExtractor.extractDirPath(
            modelId: 'auto_punctuation_en',
            modelsDirPath: modelsDir.path,
          ),
        );
      }

      final lang = isMulti ? '' : 'en';
      final threads = _whisperThreads();
      final raw = <({int startMs, int endMs, String text})>[];

      // Extract the first bounded window. Its FFmpeg banner carries the total
      // duration, removing the separate duration-probe FFmpeg process.
      report(0.04, 'Extracting audio...');
      final first = await _extractMonoWavInfo(
        videoPath,
        inWav,
        maxSeconds: _audioWindowSeconds,
      );
      if (!first.ok) {
        return const AiTaskResult.fail('Video has no readable audio track.');
      }
      final totalSec =
          first.durationSec ??
          first.extractedSec?.ceil() ??
          _audioWindowSeconds;
      final windowCount = totalSec <= 0
          ? 1
          : (totalSec - 1) ~/ _audioWindowSeconds + 1;

      for (int window = 0; window < windowCount; window++) {
        final startSec = window * _audioWindowSeconds;
        if (window > 0) {
          report(0.04, 'Extracting audio...');
          final extracted = await _extractMonoWav(
            videoPath,
            inWav,
            startSeconds: startSec,
            maxSeconds: _audioWindowSeconds,
          );
          if (!extracted) break;
        }

        final wavSec =
            _wavDurationSeconds(inWav) ?? _audioWindowSeconds.toDouble();
        if (wavSec <= 0.05) {
          await _safeDelete(inWav);
          break;
        }

        final part = await _runTranscription(
          encoder: paths.encoder,
          decoder: paths.decoder,
          tokens: paths.tokens,
          wavPath: inWav,
          language: lang,
          numThreads: threads,
          punctModel: punctPaths?.model,
          punctVocab: punctPaths?.vocab,
          offsetMs: startSec * 1000,
          onProgress: (done, total) {
            final overall = (window + done / total) / windowCount;
            final pct = (overall * 100).round().clamp(0, 100);
            report(0.05 + overall * 0.92, 'Transcribing audio... $pct%');
          },
        );
        raw.addAll(part);
        await _safeDelete(inWav);
      }

      final segments = [
        for (final r in raw)
          CaptionSegment(
            start: Duration(milliseconds: r.startMs),
            end: Duration(milliseconds: r.endMs),
            text: r.text,
          ),
      ];

      if (segments.isEmpty) {
        return const AiTaskResult.fail('No speech detected in this video.');
      }
      report(1.0, 'Subtitles ready');
      return AiTaskResult.ok(segments);
    } catch (e) {
      debugPrint('generateCaptions error: $e');
      return AiTaskResult.fail('Auto-captions error: $e');
    } finally {
      await _safeDelete(inWav);
      _busy = false;
    }
  }

  /// Parses an FFmpeg input banner duration (e.g. `Duration: 00:00:50.41`).
  static int? _parseDurationSeconds(String logs) {
    final match = RegExp(
      r'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)',
    ).firstMatch(logs);
    if (match == null) return null;
    final h = int.tryParse(match.group(1) ?? '') ?? 0;
    final m = int.tryParse(match.group(2) ?? '') ?? 0;
    final s = double.tryParse(match.group(3) ?? '') ?? 0;
    final total = h * 3600 + m * 60 + s;
    return total > 0 ? total.ceil() : null;
  }

  /// Reads the container duration from FFmpeg's `-i` banner. Returns null when
  /// duration cannot be determined (caller should not block the task then).
  static Future<int?> _probeDurationSeconds(String inputPath) async {
    try {
      final session = await FFmpegKit.executeWithArguments(['-i', inputPath]);
      final logs = await session.getAllLogsAsString() ?? '';
      return _parseDurationSeconds(logs);
    } catch (_) {
      return null;
    }
  }

  /// Duration of a 16 kHz mono 16-bit PCM WAV extracted by [_extractMonoWav].
  static double? _wavDurationSeconds(String wavPath) {
    try {
      final len = File(wavPath).lengthSync();
      if (len <= 44) return null;
      return (len - 44) / (2 * _sampleRate);
    } catch (_) {
      return null;
    }
  }

  /// Returns an error message when the input exceeds the safe on-device AI
  /// audio length, otherwise null.
  Future<String?> _checkAudioDuration(String inputPath, String label) async {
    final seconds = await _probeDurationSeconds(inputPath);
    if (seconds == null || seconds <= _maxAudioSeconds) return null;
    final maxMinutes = _maxAudioSeconds ~/ 60;
    final actualMinutes = (seconds / 60).ceil();
    return '$label supports videos up to $maxMinutes minutes '
        '(this one is about $actualMinutes minutes). Trim the clip first.';
  }

  /// Runs [_transcribeCore] in a worker isolate and forwards chunk progress
  /// back to the main isolate.
  static Future<List<({int startMs, int endMs, String text})>>
  _runTranscription({
    required String encoder,
    required String decoder,
    required String tokens,
    required String wavPath,
    required String language,
    required int numThreads,
    String? punctModel,
    String? punctVocab,
    int offsetMs = 0,
    void Function(int done, int total)? onProgress,
  }) async {
    final receivePort = ReceivePort();
    Isolate? isolate;
    final completer =
        Completer<List<({int startMs, int endMs, String text})>>();
    receivePort.listen((message) {
      if (completer.isCompleted) return;
      if (message == null) {
        completer.completeError(
          StateError('Transcription isolate exited unexpectedly.'),
        );
        return;
      }
      if (message is! Map) return;
      final type = message['type'];
      if (type == 'progress') {
        final done = message['done'];
        final total = message['total'];
        if (done is int && total is int) onProgress?.call(done, total);
      } else if (type == 'done') {
        final result = message['result'];
        completer.complete(
          result is List
              ? result.cast<({int startMs, int endMs, String text})>()
              : const [],
        );
      } else if (type == 'error') {
        completer.completeError(StateError('${message['error']}'));
      }
    });
    try {
      isolate = await Isolate.spawn(_transcribeEntry, <Object?>[
        receivePort.sendPort,
        encoder,
        decoder,
        tokens,
        wavPath,
        language,
        numThreads,
        punctModel,
        punctVocab,
        offsetMs,
      ], onExit: receivePort.sendPort);
      return await completer.future;
    } finally {
      isolate?.kill(priority: Isolate.immediate);
      receivePort.close();
    }
  }

  static void _transcribeEntry(List<Object?> args) {
    final sendPort = args[0] as SendPort;
    try {
      final result = _transcribeCore(
        encoder: args[1] as String,
        decoder: args[2] as String,
        tokens: args[3] as String,
        wavPath: args[4] as String,
        language: args[5] as String,
        numThreads: args[6] as int,
        punctModel: args[7] as String?,
        punctVocab: args[8] as String?,
        offsetMs: args[9] as int,
        onProgress: (done, total) {
          sendPort.send(<String, Object>{
            'type': 'progress',
            'done': done,
            'total': total,
          });
        },
      );
      sendPort.send(<String, Object>{'type': 'done', 'result': result});
    } catch (e) {
      sendPort.send(<String, Object>{'type': 'error', 'error': '$e'});
    }
  }

  static List<({int startMs, int endMs, String text})> _transcribeCore({
    required String encoder,
    required String decoder,
    required String tokens,
    required String wavPath,
    required String language,
    required int numThreads,
    String? punctModel,
    String? punctVocab,
    int offsetMs = 0,
    void Function(int done, int total)? onProgress,
  }) {
    sherpa.initBindings();
    final wave = sherpa.readWave(wavPath);
    if (wave.samples.isEmpty || wave.sampleRate <= 0) return const [];

    final config = sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        whisper: sherpa.OfflineWhisperModelConfig(
          encoder: encoder,
          decoder: decoder,
          language: language,
          task: 'transcribe',
        ),
        tokens: tokens,
        numThreads: numThreads,
        debug: false,
        provider: 'cpu',
      ),
    );

    sherpa.OfflineRecognizer? recognizer;
    sherpa.OnlinePunctuation? punct;
    final results = <({int startMs, int endMs, String text})>[];
    try {
      recognizer = sherpa.OfflineRecognizer(config);
      if (punctModel != null && punctVocab != null) {
        try {
          punct = sherpa.OnlinePunctuation(
            config: sherpa.OnlinePunctuationConfig(
              model: sherpa.OnlinePunctuationModelConfig(
                cnnBiLstm: punctModel,
                bpeVocab: punctVocab,
                numThreads: 1,
                debug: false,
              ),
            ),
          );
        } catch (_) {
          punct = null;
        }
      }

      final chunkLen = wave.sampleRate * _chunkSeconds;
      final totalChunks = (wave.samples.length / chunkLen).ceil().clamp(
        1,
        1 << 20,
      );
      int doneChunks = 0;
      onProgress?.call(doneChunks, totalChunks);

      for (int offset = 0; offset < wave.samples.length; offset += chunkLen) {
        final end = (offset + chunkLen).clamp(0, wave.samples.length);
        final slice = Float32List.sublistView(wave.samples, offset, end);
        if (slice.length < wave.sampleRate ~/ 4) {
          doneChunks++;
          onProgress?.call(doneChunks, totalChunks);
          continue;
        }

        final stream = recognizer.createStream();
        try {
          stream.acceptWaveform(samples: slice, sampleRate: wave.sampleRate);
          recognizer.decode(stream);
          final res = recognizer.getResult(stream);
          final text = res.text.trim();
          if (text.isNotEmpty) {
            final startMs =
                (offset * 1000 / wave.sampleRate).round() + offsetMs;
            final endMs = (end * 1000 / wave.sampleRate).round() + offsetMs;
            final cues = _buildCaptionCues(
              tokens: res.tokens,
              timestamps: res.timestamps,
              fallbackText: text,
              chunkStartMs: startMs,
              chunkEndMs: endMs,
            );
            for (final cue in cues) {
              var cueText = cue.text;
              if (punct != null) {
                try {
                  final fixed = punct.addPunct(cueText).trim();
                  if (fixed.isNotEmpty) cueText = fixed;
                } catch (_) {}
              }
              results.add((
                startMs: cue.startMs,
                endMs: cue.endMs,
                text: cueText,
              ));
            }
          }
        } finally {
          stream.free();
        }
        doneChunks++;
        onProgress?.call(doneChunks, totalChunks);
      }
      return results;
    } finally {
      punct?.free();
      recognizer?.free();
    }
  }

  /// Splits a Whisper chunk into short subtitle cues using the token-level
  /// timestamps returned by sherpa-ONNX, so subtitles appear when each phrase
  /// is actually spoken instead of spanning the whole 30 s decode chunk.
  static List<({int startMs, int endMs, String text})> _buildCaptionCues({
    required List<String> tokens,
    required List<double> timestamps,
    required String fallbackText,
    required int chunkStartMs,
    required int chunkEndMs,
  }) {
    if (tokens.isEmpty || timestamps.length != tokens.length) {
      return [(startMs: chunkStartMs, endMs: chunkEndMs, text: fallbackText)];
    }

    final spanMs = (chunkEndMs - chunkStartMs).clamp(1, 1 << 30);
    final spanSec = spanMs / 1000.0;
    var maxTs = 0.0;
    for (final t in timestamps) {
      if (t.isFinite && t > maxTs) maxTs = t;
    }
    // sherpa-ONNX uses seconds; guard against millisecond payloads.
    final scale = maxTs > spanSec * 1.5 + 0.5 ? 0.001 : 1.0;

    final tokenTimes = <int>[];
    var prev = 0;
    for (final t in timestamps) {
      final ms = ((t.isFinite ? t : 0.0) * scale * 1000).round().clamp(
        0,
        spanMs,
      );
      final abs = chunkStartMs + ms;
      tokenTimes.add(abs < prev ? prev : abs);
      prev = tokenTimes.last;
    }

    final cues = <({int startMs, int endMs, String text})>[];
    final buf = StringBuffer();
    int? cueFirstToken;
    int cueLastToken = 0;
    int cueWordCount = 0;

    void flush(int nextTokenMs) {
      if (cueFirstToken == null) return;
      final raw = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      if (raw.isNotEmpty) {
        final start = tokenTimes[cueFirstToken!];
        // Keep the cue on screen until shortly after the last token; don't
        // stretch it across a long pause before the next phrase.
        var end = tokenTimes[cueLastToken] + 650;
        if (nextTokenMs > start && nextTokenMs < end) end = nextTokenMs;
        final minEnd = start + 150;
        final maxEnd = chunkEndMs > minEnd ? chunkEndMs : minEnd;
        end = end.clamp(minEnd, maxEnd);
        cues.add((startMs: start, endMs: end, text: raw));
      }
      buf.clear();
      cueFirstToken = null;
      cueWordCount = 0;
    }

    for (int i = 0; i < tokens.length; i++) {
      final normalized = tokens[i]
          .replaceAll('\u0120', ' ')
          .replaceAll('\u2581', ' ');
      final leadingSpace =
          normalized.isNotEmpty && normalized.trimLeft() != normalized;
      final piece = normalized.trim();
      if (piece.isEmpty) continue;

      final tokenMs = tokenTimes[i];
      if (cueFirstToken == null) {
        cueFirstToken = i;
        cueLastToken = i;
        cueWordCount = 1;
        buf.write(piece);
        continue;
      }

      final current = buf.toString().trimRight();
      final atSentenceEnd = RegExp(
        r'[.!?\u2026\u3002\uFF01\uFF1F]$',
      ).hasMatch(current);
      final durationMs = tokenMs - tokenTimes[cueFirstToken!];
      final gapMs = tokenMs - tokenTimes[cueLastToken];
      final shouldBreak =
          leadingSpace &&
          (atSentenceEnd ||
              durationMs >= 3200 ||
              gapMs >= 750 ||
              cueWordCount >= 8 ||
              current.length >= 44);
      if (shouldBreak) flush(tokenMs);

      if (cueFirstToken == null) {
        cueFirstToken = i;
        cueWordCount = 1;
        buf.write(piece);
      } else {
        if (leadingSpace) cueWordCount++;
        buf.write(normalized);
      }
      cueLastToken = i;
    }
    flush(chunkEndMs);
    return cues.isEmpty
        ? [(startMs: chunkStartMs, endMs: chunkEndMs, text: fallbackText)]
        : cues;
  }

  // ── 4. Sound / Event Detection (CED Tiny Audio Tagging) ──────────────────

  Future<AiTaskResult<List<DetectedSoundEvent>>> detectSoundEvents({
    required String videoPath,
    int topK = 5,
  }) async {
    if (_busy) {
      return const AiTaskResult.fail('Another AI task is already running.');
    }
    final archivePath = await AiModelManager.instance.getLocalPathIfDownloaded(
      'sound_events_ced_tiny',
    );
    if (archivePath == null) {
      return const AiTaskResult.fail(
        'Sound Detection model not downloaded. Open Settings → AI Models.',
      );
    }
    if (videoPath.isEmpty || !await File(videoPath).exists()) {
      return const AiTaskResult.fail('Source video file not found.');
    }
    _busy = true;
    final tmpDir = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final inWav = '${tmpDir.path}/ai_tag_in_$stamp.wav';

    try {
      final modelsDir = await AiModelManager.instance.getModelsDirectory();
      final paths = await ModelArchiveExtractor.ensureCedExtractedIsolated(
        archivePath: archivePath,
        extractDir: ModelArchiveExtractor.extractDirPath(
          modelId: 'sound_events_ced_tiny',
          modelsDirPath: modelsDir.path,
        ),
      );
      if (paths == null) {
        return const AiTaskResult.fail(
          'Failed to extract Sound Detection model files.',
        );
      }

      // Audio tagging analyses the first 30 seconds only; extract just that
      // window so long videos never load into RAM in full.
      final extracted = await _extractMonoWav(videoPath, inWav, maxSeconds: 30);
      if (!extracted) {
        return const AiTaskResult.fail('Video has no readable audio track.');
      }

      final raw = await Isolate.run(
        () => _audioTagIsolate(
          cedModel: paths.model,
          labels: paths.labels,
          wavPath: inWav,
          topK: topK,
        ),
      );

      final events = [
        for (final r in raw)
          DetectedSoundEvent(name: r.name, probability: r.prob),
      ];
      if (events.isEmpty) {
        return const AiTaskResult.fail('No distinct sound events detected.');
      }
      return AiTaskResult.ok(events);
    } catch (e) {
      debugPrint('detectSoundEvents error: $e');
      return AiTaskResult.fail('Sound detection error: $e');
    } finally {
      await _safeDelete(inWav);
      _busy = false;
    }
  }

  static List<({String name, double prob})> _audioTagIsolate({
    required String cedModel,
    required String labels,
    required String wavPath,
    required int topK,
  }) {
    sherpa.initBindings();
    final wave = sherpa.readWave(wavPath);
    if (wave.samples.isEmpty || wave.sampleRate <= 0) return const [];

    // Analyze first 30 seconds max to bound RAM on very long videos.
    final maxSamples = wave.sampleRate * 30;
    final sampleSlice = wave.samples.length > maxSamples
        ? Float32List.sublistView(wave.samples, 0, maxSamples)
        : wave.samples;

    sherpa.AudioTagging? tagger;
    sherpa.OfflineStream? stream;
    try {
      tagger = sherpa.AudioTagging(
        config: sherpa.AudioTaggingConfig(
          model: sherpa.AudioTaggingModelConfig(
            ced: cedModel,
            numThreads: 2,
            debug: false,
            provider: 'cpu',
          ),
          labels: labels,
        ),
      );
      stream = tagger.createStream();
      stream.acceptWaveform(samples: sampleSlice, sampleRate: wave.sampleRate);
      final events = tagger.compute(stream: stream, topK: topK);
      return [for (final e in events) (name: e.name, prob: e.prob)];
    } finally {
      stream?.free();
      tagger?.free();
    }
  }

  // ── 5. Audio Voice Enhancer (FFmpeg, zero model needed) ──────────────────

  Future<AiTaskResult<String>> enhanceVoiceAudio({
    required String inputPath,
    required String outputM4aPath,
  }) async {
    if (_busy) {
      return const AiTaskResult.fail('Another processing task is running.');
    }
    if (inputPath.isEmpty || !await File(inputPath).exists()) {
      return const AiTaskResult.fail('Audio file not found.');
    }
    _busy = true;
    try {
      // Studio vocal chain: rumble cut + presence boost + gentle compression + normalize.
      const af =
          'highpass=f=80,lowpass=f=8000,equalizer=f=3000:t=q:w=1.5:g=3,'
          'acompressor=threshold=-20dB:ratio=3:attack=5:release=50,'
          'dynaudnorm=f=150:g=15';
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-i',
        inputPath,
        '-vn',
        '-af',
        af,
        '-c:a',
        'aac',
        '-b:a',
        '128k',
        outputM4aPath,
      ]);
      final rc = await session.getReturnCode();
      if (!ReturnCode.isSuccess(rc) || !await File(outputM4aPath).exists()) {
        return const AiTaskResult.fail('Voice enhancement failed.');
      }
      return AiTaskResult.ok(outputM4aPath);
    } catch (e) {
      debugPrint('enhanceVoiceAudio error: $e');
      return AiTaskResult.fail('Voice enhancement error: $e');
    } finally {
      _busy = false;
    }
  }

  // ── 6. Image Enhancement Tools (FFmpeg, non-destructive) ─────────────────

  Future<AiTaskResult<String>> autoToneImage({
    required String inputPath,
    required String outputPath,
  }) => _processImageFilter(
    inputPath: inputPath,
    outputPath: outputPath,
    vf: 'eq=contrast=1.10:brightness=0.03:saturation=1.12',
    label: 'Auto tone',
  );

  Future<AiTaskResult<String>> denoiseImage({
    required String inputPath,
    required String outputPath,
  }) => _processImageFilter(
    inputPath: inputPath,
    outputPath: outputPath,
    vf: 'hqdn3d=2.0:2.0:6:6',
    label: 'Image denoise',
  );

  Future<AiTaskResult<String>> colorBalanceImage({
    required String inputPath,
    required String outputPath,
    required double r,
    required double g,
    required double b,
  }) {
    final sr = r.clamp(-1.0, 1.0).toStringAsFixed(2);
    final sg = g.clamp(-1.0, 1.0).toStringAsFixed(2);
    final sb = b.clamp(-1.0, 1.0).toStringAsFixed(2);
    return _processImageFilter(
      inputPath: inputPath,
      outputPath: outputPath,
      vf: 'colorbalance=rm=$sr:gm=$sg:bm=$sb',
      label: 'Color balance',
    );
  }

  Future<AiTaskResult<String>> _processImageFilter({
    required String inputPath,
    required String outputPath,
    required String vf,
    required String label,
  }) async {
    if (_busy) {
      return const AiTaskResult.fail('Another processing task is running.');
    }
    if (inputPath.isEmpty || !await File(inputPath).exists()) {
      return const AiTaskResult.fail('Image file not found.');
    }
    _busy = true;
    try {
      // Preserve alpha channel (e.g. after Remove BG): filters like `eq` and
      // `hqdn3d` drop alpha internally, which would restore hidden background
      // RGB pixels in transparent PNGs.
      final filterComplex =
          '[0:v]format=rgba,split[fg][a];'
          '[fg]$vf,format=rgba[fgf];'
          '[a]alphaextract[alpha];'
          '[fgf][alpha]alphamerge[out]';
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-i',
        inputPath,
        '-filter_complex',
        filterComplex,
        '-map',
        '[out]',
        '-frames:v',
        '1',
        '-pix_fmt',
        'rgba',
        outputPath,
      ]);
      final rc = await session.getReturnCode();
      if (!ReturnCode.isSuccess(rc) || !await File(outputPath).exists()) {
        return AiTaskResult.fail('$label failed.');
      }
      return AiTaskResult.ok(outputPath);
    } catch (e) {
      debugPrint('$label error: $e');
      return AiTaskResult.fail('$label error: $e');
    } finally {
      _busy = false;
    }
  }

  // ── 7. Status check helper ───────────────────────────────────────────────

  Future<bool> isModelReady(AiModelCategory category) async {
    for (final spec in AiModelSpec.catalog) {
      if (spec.category == category) {
        return (await AiModelManager.instance.getLocalPathIfDownloaded(
              spec.id,
            )) !=
            null;
      }
    }
    return false;
  }

  // ── FFmpeg helpers ───────────────────────────────────────────────────────

  Future<bool> _extractMonoWav(
    String inputPath,
    String outWav, {
    int? startSeconds,
    int? maxSeconds,
  }) async {
    final info = await _extractMonoWavInfo(
      inputPath,
      outWav,
      startSeconds: startSeconds,
      maxSeconds: maxSeconds,
    );
    return info.ok;
  }

  /// Extracts 16 kHz mono PCM audio and also reports the input duration parsed
  /// from the same FFmpeg run (no extra probe process) and the actual WAV
  /// length that was produced.
  Future<({bool ok, int? durationSec, double? extractedSec})>
  _extractMonoWavInfo(
    String inputPath,
    String outWav, {
    int? startSeconds,
    int? maxSeconds,
  }) async {
    final limit = maxSeconds ?? _maxAudioSeconds;
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      if (startSeconds != null && startSeconds > 0) ...['-ss', '$startSeconds'],
      '-i',
      inputPath,
      '-t',
      '$limit',
      '-vn',
      '-ac',
      '1',
      '-ar',
      '$_sampleRate',
      '-f',
      'wav',
      outWav,
    ]);
    final rc = await session.getReturnCode();
    final ok = ReturnCode.isSuccess(rc) && await File(outWav).exists();
    if (!ok) return (ok: false, durationSec: null, extractedSec: null);
    int? durationSec;
    try {
      final logs = await session.getAllLogsAsString() ?? '';
      durationSec = _parseDurationSeconds(logs);
    } catch (_) {
      durationSec = null;
    }
    return (
      ok: true,
      durationSec: durationSec,
      extractedSec: _wavDurationSeconds(outWav),
    );
  }

  Future<bool> _encodeWavToM4a(String inWav, String outM4a) async {
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-i',
      inWav,
      '-c:a',
      'aac',
      '-b:a',
      '128k',
      outM4a,
    ]);
    final rc = await session.getReturnCode();
    return ReturnCode.isSuccess(rc) && await File(outM4a).exists();
  }

  Future<void> _safeDelete(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
