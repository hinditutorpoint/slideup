import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/ai_model_spec.dart';
import 'ai_model_manager.dart';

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

  static const int _chunkSeconds = 15;
  static const int _sampleRate = 16000;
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
      final extracted = await _extractMonoWav(videoPath, inWav);
      if (!extracted) {
        return const AiTaskResult.fail('Video has no readable audio track.');
      }

      final raw = await Isolate.run(
        () => _vadIsolate(
          modelPath: modelPath,
          wavPath: inWav,
          minSilenceSeconds: minSilenceSeconds,
          minSpeechSeconds: minSpeechSeconds,
        ),
      );

      final spans = [
        for (final r in raw)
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
              results.add((startMs: startMs, endMs: endMs));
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
            results.add((startMs: startMs, endMs: endMs));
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
  }) async {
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
      final extractDir = isMulti
          ? '${modelsDir.path}/whisper_tiny_multi'
          : '${modelsDir.path}/whisper_tiny_en';

      final paths = await Isolate.run(
        () => _ensureWhisperExtracted(
          archivePath: archivePath,
          extractDir: extractDir,
        ),
      );
      if (paths == null) {
        return const AiTaskResult.fail(
          'Failed to extract Whisper model files.',
        );
      }

      ({String model, String vocab})? punctPaths;
      if (punctArchivePath != null && language == 'en') {
        punctPaths = await Isolate.run(
          () => _ensurePunctExtracted(
            archivePath: punctArchivePath,
            extractDir: '${modelsDir.path}/online_punct_en',
          ),
        );
      }

      final extracted = await _extractMonoWav(videoPath, inWav);
      if (!extracted) {
        return const AiTaskResult.fail('Video has no readable audio track.');
      }

      final raw = await Isolate.run(
        () => _transcribeIsolate(
          encoder: paths.encoder,
          decoder: paths.decoder,
          tokens: paths.tokens,
          wavPath: inWav,
          language: isMulti ? '' : 'en',
          punctModel: punctPaths?.model,
          punctVocab: punctPaths?.vocab,
        ),
      );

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
      return AiTaskResult.ok(segments);
    } catch (e) {
      debugPrint('generateCaptions error: $e');
      return AiTaskResult.fail('Auto-captions error: $e');
    } finally {
      await _safeDelete(inWav);
      _busy = false;
    }
  }

  static void _extractTarBz2(String archivePath, String extractDir) {
    final dir = Directory(extractDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final bzBytes = File(archivePath).readAsBytesSync();
    final tarBytes = BZip2Decoder().decodeBytes(bzBytes);
    final archive = TarDecoder().decodeBytes(tarBytes);
    for (final file in archive) {
      if (!file.isFile) continue;
      final outFile = File('${dir.path}/${file.name}');
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(file.content as List<int>, flush: true);
    }
  }

  static ({String encoder, String decoder, String tokens})?
  _ensureWhisperExtracted({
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
    if (existing != null) return existing;
    _extractTarBz2(archivePath, extractDir);
    return findFiles();
  }

  static ({String model, String vocab})? _ensurePunctExtracted({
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
    if (existing != null) return existing;
    _extractTarBz2(archivePath, extractDir);
    return findFiles();
  }

  static List<({int startMs, int endMs, String text})> _transcribeIsolate({
    required String encoder,
    required String decoder,
    required String tokens,
    required String wavPath,
    required String language,
    String? punctModel,
    String? punctVocab,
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
        numThreads: 2,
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

      for (int offset = 0; offset < wave.samples.length; offset += chunkLen) {
        final end = (offset + chunkLen).clamp(0, wave.samples.length);
        final slice = Float32List.sublistView(wave.samples, offset, end);
        if (slice.length < wave.sampleRate ~/ 4) continue;

        final stream = recognizer.createStream();
        try {
          stream.acceptWaveform(samples: slice, sampleRate: wave.sampleRate);
          recognizer.decode(stream);
          final res = recognizer.getResult(stream);
          var text = res.text.trim();
          if (text.isNotEmpty) {
            if (punct != null) {
              try {
                final fixed = punct.addPunct(text).trim();
                if (fixed.isNotEmpty) text = fixed;
              } catch (_) {}
            }
            final startMs = (offset * 1000 / wave.sampleRate).round();
            final endMs = (end * 1000 / wave.sampleRate).round();
            results.add((startMs: startMs, endMs: endMs, text: text));
          }
        } finally {
          stream.free();
        }
      }
      return results;
    } finally {
      punct?.free();
      recognizer?.free();
    }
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
      final paths = await Isolate.run(
        () => _ensureCedExtracted(
          archivePath: archivePath,
          extractDir: '${modelsDir.path}/ced_tiny',
        ),
      );
      if (paths == null) {
        return const AiTaskResult.fail(
          'Failed to extract Sound Detection model files.',
        );
      }

      final extracted = await _extractMonoWav(videoPath, inWav);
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

  static ({String model, String labels})? _ensureCedExtracted({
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
    if (existing != null) return existing;
    _extractTarBz2(archivePath, extractDir);
    return findFiles();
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

  Future<bool> _extractMonoWav(String inputPath, String outWav) async {
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-i',
      inputPath,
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
    return ReturnCode.isSuccess(rc) && await File(outWav).exists();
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
