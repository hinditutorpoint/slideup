import 'package:flutter/foundation.dart';

import '../features/ai_models/services/ai_media_service.dart';
import '../models/subtitle_segment.dart';

/// Legacy facade kept for backwards compatibility. All transcription is now
/// handled by [AiMediaService] (on-device Whisper through sherpa-ONNX), so
/// there is a single transcription pipeline instead of a second stub.
class WhisperService {
  static final WhisperService instance = WhisperService._();
  WhisperService._();

  bool _isInitialized = false;

  Future<void> initialize() async {
    if (_isInitialized) return;
    _isInitialized = true;
    debugPrint('✅ Transcription facade ready');
  }

  /// Transcribes [videoPath] and returns the plain text, or null on failure.
  Future<String?> transcribeVideo(String videoPath) async {
    final segments = await getTimedTranscription(videoPath);
    if (segments.isEmpty) return null;
    return segments.map((s) => s.text).join(' ');
  }

  Future<List<SubtitleSegment>> getTimedTranscription(String videoPath) async {
    if (!_isInitialized) await initialize();
    try {
      final res = await AiMediaService.instance.generateCaptions(
        videoPath: videoPath,
      );
      if (!res.success || res.data == null) return const [];
      return [
        for (final c in res.data!)
          SubtitleSegment(start: c.start, end: c.end, text: c.text),
      ];
    } catch (e) {
      debugPrint('❌ Transcription error: $e');
      return const [];
    }
  }

  void dispose() {
    _isInitialized = false;
  }
}
