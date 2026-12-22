import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Commands sent to the isolate
enum TtsIsolateCommand { init, loadModel, generate, dispose }

/// Responses received from the isolate
enum TtsIsolateResponse {
  initSuccess,
  initFailure,
  modelLoaded,
  modelLoadFailed,
  generationProgress,
  generationChunk,
  generationSuccess,
  generationFailure,
}

/// Data class for generation request
class GenerationRequest {
  final String id;
  final String text;
  final String modelPath;
  final double speed;
  final int speakerId;

  GenerationRequest({
    required this.id,
    required this.text,
    required this.modelPath,
    required this.speed,
    required this.speakerId,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'text': text,
      'modelPath': modelPath,
      'speed': speed,
      'speakerId': speakerId,
    };
  }

  factory GenerationRequest.fromMap(Map<String, dynamic> map) {
    return GenerationRequest(
      id: map['id'] as String,
      text: map['text'] as String,
      modelPath: map['modelPath'] as String,
      speed: (map['speed'] as num).toDouble(),
      speakerId: map['speakerId'] as int,
    );
  }
}

/// Data class for generation success
class GenerationSuccess {
  final String requestId;
  final Uint8List audioData;
  final int sampleRate;
  final double durationSeconds;

  GenerationSuccess({
    required this.requestId,
    required this.audioData,
    required this.sampleRate,
    required this.durationSeconds,
  });
}

/// Entry point for the isolate
void ttsIsolateEntry(SendPort sendPort) {
  final receivePort = ReceivePort();
  sendPort.send(receivePort.sendPort);

  final isolate = _TtsIsolateHandler(sendPort);

  receivePort.listen((message) {
    if (message is Map<String, dynamic>) {
      final command = message['command'] as TtsIsolateCommand;
      isolate.handleCommand(command, message);
    }
  });
}

class _TtsIsolateHandler {
  final SendPort sendPort;
  final Map<String, sherpa.OfflineTts> _engines = {};
  bool _isInit = false;

  _TtsIsolateHandler(this.sendPort);

  Future<void> handleCommand(
    TtsIsolateCommand command,
    Map<String, dynamic> message,
  ) async {
    try {
      switch (command) {
        case TtsIsolateCommand.init:
          await _initSherpa();
          break;
        case TtsIsolateCommand.loadModel:
          final modelPath = message['modelPath'] as String;
          await _loadModel(modelPath);
          break;
        case TtsIsolateCommand.generate:
          final reqData = message['request'];
          if (reqData == null) {
            throw Exception('Missing request data for generation');
          }
          final request = reqData is Map<String, dynamic>
              ? GenerationRequest.fromMap(reqData)
              : reqData as GenerationRequest;
          await _generate(request);
          break;
        case TtsIsolateCommand.dispose:
          _dispose();
          break;
      }
    } catch (e, st) {
      debugPrint('[TtsIsolate] Unhandled error: $e\n$st');
    }
  }

  Future<void> _initSherpa() async {
    try {
      if (!_isInit) {
        sherpa.initBindings();
        _isInit = true;
      }
      sendPort.send({'type': TtsIsolateResponse.initSuccess});
    } catch (e) {
      sendPort.send({
        'type': TtsIsolateResponse.initFailure,
        'error': e.toString(),
      });
    }
  }

  Future<void> _loadModel(String modelPath) async {
    if (_engines.containsKey(modelPath)) {
      sendPort.send({
        'type': TtsIsolateResponse.modelLoaded,
        'modelPath': modelPath,
      });
      return;
    }

    try {
      final config = await _createConfig(modelPath);
      if (config == null) {
        throw Exception('Failed to create model config');
      }

      final engine = sherpa.OfflineTts(config);
      _engines[modelPath] = engine;

      sendPort.send({
        'type': TtsIsolateResponse.modelLoaded,
        'modelPath': modelPath,
      });
    } catch (e) {
      sendPort.send({
        'type': TtsIsolateResponse.modelLoadFailed,
        'modelPath': modelPath,
        'error': e.toString(),
      });
    }
  }

  Future<sherpa.OfflineTtsConfig?> _createConfig(String modelPath) async {
    final modelDir = Directory(modelPath);
    String? onnxModel;
    String? tokens;
    String? dataDir;
    int tokensScore = 0;
    int dataScore = 0;

    if (await modelDir.exists()) {
      await for (final entity in modelDir.list(recursive: true)) {
        if (entity is File) {
          final name = entity.path
              .split(Platform.pathSeparator)
              .last
              .toLowerCase();
          final ext = name.split('.').last;

          if (ext == 'onnx' || name.startsWith('onnx_')) {
            // Prefer a full-precision model over quantized variants.
            final quantized = name.contains('int8');
            if (onnxModel == null ||
                (quantized == false &&
                    onnxModel.toLowerCase().contains('int8'))) {
              onnxModel = entity.path;
            }
          } else {
            // tokens.txt > any *token* file > other .txt files
            final score = name == 'tokens.txt'
                ? 3
                : name.contains('token')
                ? 2
                : ext == 'txt'
                ? 1
                : 0;
            if (score > tokensScore) {
              tokensScore = score;
              tokens = entity.path;
            }
          }
        } else if (entity is Directory) {
          final name = entity.path
              .split(Platform.pathSeparator)
              .last
              .toLowerCase();
          // espeak-ng-data > other espeak dirs > lexicon dirs > generic data
          final score = name == 'espeak-ng-data'
              ? 4
              : name.contains('espeak')
              ? 3
              : name.contains('lexicon')
              ? 2
              : name.contains('data')
              ? 1
              : 0;
          if (score > dataScore) {
            dataScore = score;
            dataDir = entity.path;
          }
        }
      }
    } else if (modelPath.endsWith('.onnx')) {
      onnxModel = modelPath;
    }

    if (onnxModel == null) return null;

    return sherpa.OfflineTtsConfig(
      model: sherpa.OfflineTtsModelConfig(
        vits: sherpa.OfflineTtsVitsModelConfig(
          model: onnxModel,
          tokens: tokens ?? '',
          dataDir: dataDir ?? '',
        ),
        numThreads: 2,
        debug: false,
      ),
    );
  }

  Future<void> _generate(GenerationRequest request) async {
    final engine = _engines[request.modelPath];
    if (engine == null) {
      sendPort.send({
        'type': TtsIsolateResponse.generationFailure,
        'requestId': request.id,
        'error': 'Engine not loaded for this model',
      });
      return;
    }

    try {
      // Split text into chunks to report progress and allow cancellation check if we implemented it
      // For now, we just chunk to replicate the logic but do it all in one go
      final chunks = _splitTextIntoChunks(request.text, maxChunkLength: 120);
      // PCM16 is accumulated directly (~2 bytes/sample) instead of keeping
      // every float sample and copying them again into a WAV at the end.
      final pcmBuilder = BytesBuilder(copy: false);
      int sampleRate = 22050; // default
      int totalSamples = 0;

      for (int i = 0; i < chunks.length; i++) {
        final chunk = chunks[i];
        if (chunk.trim().isEmpty) continue;

        final audio = engine.generate(
          text: chunk,
          sid: request.speakerId,
          speed: request.speed,
        );

        final chunkPcm = _encodePcm16(audio.samples);
        pcmBuilder.add(chunkPcm);
        totalSamples += audio.samples.length;
        sampleRate = audio.sampleRate;

        // Stream this chunk to the main isolate so playback can start while
        // the rest of the text is still being synthesized.
        sendPort.send({
          'type': TtsIsolateResponse.generationChunk,
          'requestId': request.id,
          'audioData': _createWavFileFromPcm(chunkPcm, sampleRate),
          'progress': (i + 1) / chunks.length,
        });

        // Report progress
        final progress = (i + 1) / chunks.length;
        sendPort.send({
          'type': TtsIsolateResponse.generationProgress,
          'requestId': request.id,
          'progress': progress,
        });
      }

      if (pcmBuilder.isEmpty) {
        throw Exception('No samples generated');
      }

      // Convert to WAV
      final wavBytes = _createWavFileFromPcm(pcmBuilder.takeBytes(), sampleRate);

      final durationSeconds = totalSamples / sampleRate;

      sendPort.send({
        'type': TtsIsolateResponse.generationSuccess,
        'requestId': request.id,
        'success': GenerationSuccess(
          requestId: request.id,
          audioData: wavBytes,
          sampleRate: sampleRate,
          durationSeconds: durationSeconds,
        ),
      });
    } catch (e) {
      sendPort.send({
        'type': TtsIsolateResponse.generationFailure,
        'requestId': request.id,
        'error': e.toString(),
      });
    }
  }

  List<String> _splitTextIntoChunks(String text, {int maxChunkLength = 120}) {
    final chunks = <String>[];
    final sentences = text.split(RegExp(r'(?<=[.!?।॥])\s+'));

    var currentChunk = StringBuffer();

    for (final sentence in sentences) {
      if (currentChunk.length + sentence.length > maxChunkLength) {
        if (currentChunk.isNotEmpty) {
          chunks.add(currentChunk.toString().trim());
          currentChunk.clear();
        }

        if (sentence.length > maxChunkLength) {
          final words = sentence.split(' ');
          for (final word in words) {
            if (currentChunk.length + word.length + 1 > maxChunkLength) {
              if (currentChunk.isNotEmpty) {
                chunks.add(currentChunk.toString().trim());
                currentChunk.clear();
              }
            }
            currentChunk.write('$word ');
          }
        } else {
          currentChunk.write('$sentence ');
        }
      } else {
        currentChunk.write('$sentence ');
      }
    }

    if (currentChunk.isNotEmpty) {
      chunks.add(currentChunk.toString().trim());
    }

    return chunks.where((c) => c.trim().isNotEmpty).toList();
  }

  Uint8List _encodePcm16(List<double> samples) {
    final data = ByteData(samples.length * 2);
    for (var i = 0; i < samples.length; i++) {
      final sample = (samples[i].clamp(-1.0, 1.0) * 32767).round();
      data.setInt16(i * 2, sample, Endian.little);
    }
    return data.buffer.asUint8List();
  }

  Uint8List _createWavFileFromPcm(Uint8List pcm, int sampleRate) {
    try {
      const numChannels = 1;
      const bitsPerSample = 16;
      final byteRate = sampleRate * numChannels * bitsPerSample ~/ 8;
      const blockAlign = numChannels * bitsPerSample ~/ 8;
      final dataSize = pcm.length;
      final fileSize = 36 + dataSize;

      final header = ByteData(44);
      var offset = 0;

      // RIFF header
      header.setUint8(offset++, 0x52); // R
      header.setUint8(offset++, 0x49); // I
      header.setUint8(offset++, 0x46); // F
      header.setUint8(offset++, 0x46); // F
      header.setUint32(offset, fileSize, Endian.little);
      offset += 4;
      header.setUint8(offset++, 0x57); // W
      header.setUint8(offset++, 0x41); // A
      header.setUint8(offset++, 0x56); // V
      header.setUint8(offset++, 0x45); // E

      // fmt chunk
      header.setUint8(offset++, 0x66); // f
      header.setUint8(offset++, 0x6D); // m
      header.setUint8(offset++, 0x74); // t
      header.setUint8(offset++, 0x20); // space
      header.setUint32(offset, 16, Endian.little);
      offset += 4;
      header.setUint16(offset, 1, Endian.little); // PCM
      offset += 2;
      header.setUint16(offset, numChannels, Endian.little);
      offset += 2;
      header.setUint32(offset, sampleRate, Endian.little);
      offset += 4;
      header.setUint32(offset, byteRate, Endian.little);
      offset += 4;
      header.setUint16(offset, blockAlign, Endian.little);
      offset += 2;
      header.setUint16(offset, bitsPerSample, Endian.little);
      offset += 2;

      // data chunk
      header.setUint8(offset++, 0x64); // d
      header.setUint8(offset++, 0x61); // a
      header.setUint8(offset++, 0x74); // t
      header.setUint8(offset++, 0x61); // a
      header.setUint32(offset, dataSize, Endian.little);
      offset += 4;

      final wav = Uint8List(44 + dataSize);
      wav.setRange(0, 44, header.buffer.asUint8List());
      wav.setRange(44, 44 + dataSize, pcm);
      return wav;
    } catch (e) {
      debugPrint('[TtsIsolate] WAV creation error: $e');
      return Uint8List(0);
    }
  }

  void _dispose() {
    // Explicitly release the native engines; GC alone does not free them.
    for (final engine in _engines.values) {
      try {
        engine.free();
      } catch (e) {
        debugPrint('[TtsIsolate] Engine free error: $e');
      }
    }
    _engines.clear();
  }
}
