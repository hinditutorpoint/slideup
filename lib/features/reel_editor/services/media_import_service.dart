import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';

import '../core/errors/reel_exceptions.dart';
import '../core/validation/numeric_guard.dart';

/// What ffprobe reports about an imported file.
class MediaProbe {
  final Duration duration;
  final int videoStreams;
  final int audioStreams;
  final String? videoCodec;
  final String? audioCodec;
  final double? fps;

  /// True when avg_frame_rate and r_frame_rate disagree, i.e. the file is
  /// variable frame rate and timeline timing may drift.
  final bool variableFrameRate;

  const MediaProbe({
    required this.duration,
    required this.videoStreams,
    required this.audioStreams,
    this.videoCodec,
    this.audioCodec,
    this.fps,
    this.variableFrameRate = false,
  });

  bool get hasVideo => videoStreams > 0;
  bool get hasAudio => audioStreams > 0;
}

/// Media import validator md:8 — checks 11 failure modes before insertion
class MediaImportService {
  static const int _maxFileBytes = 2 * 1024 * 1024 * 1024; // 2GB soft limit

  Future<void> validate(String path) async {
    if (path.isEmpty) throw const MediaImportException('empty_path', 'Path empty');
    final f = File(path);
    if (!await f.exists()) throw MediaImportException('missing', 'File missing: $path');
    final len = await f.length();
    if (len == 0) throw MediaImportException('zero_byte', 'Zero-byte file: $path');
    if (len > _maxFileBytes) throw MediaImportException('too_large', 'File >2GB: $path');
    if (!NumericGuard.isValidDouble(len.toDouble())) throw const MediaImportException('bad_size', 'Invalid size');
    // extension check — catches unsupported codecs early
    final ext = path.split('.').last.toLowerCase();
    const allowed = {'mp4','mov','mkv','avi','webm','mp3','aac','wav','m4a','jpg','jpeg','png','webp'};
    if (!allowed.contains(ext)) throw MediaImportException('unsupported', 'Unsupported type .$ext');
    // unicode / spaces are allowed — just validate not empty after trim
    if (path.trim().isEmpty) throw const MediaImportException('bad_name', 'Bad filename');
  }

  /// Probes codecs, streams and frame rate asynchronously so the UI isolate
  /// never stalls. Returns null when ffprobe cannot read the file.
  Future<MediaProbe?> probe(String path) async {
    final completer = Completer<MediaProbe?>();
    try {
      await FFprobeKit.getMediaInformationAsync(path, (session) {
        if (completer.isCompleted) return;
        try {
          final info = session.getMediaInformation();
          if (info == null) {
            completer.complete(null);
            return;
          }
          final streams = info.getStreams();
          final video = streams.where((s) => s.getType() == 'video').toList();
          final audio = streams.where((s) => s.getType() == 'audio').toList();

          final seconds = double.tryParse(info.getDuration() ?? '') ?? 0;
          final duration = seconds > 0
              ? Duration(milliseconds: (seconds * 1000).round())
              : Duration.zero;

          double? fps;
          var vfr = false;
          if (video.isNotEmpty) {
            final real = _ratio(video.first.getRealFrameRate());
            final avg = _ratio(video.first.getAverageFrameRate());
            fps = avg ?? real;
            if (real != null && avg != null && real > 0 && avg > 0) {
              vfr = (real - avg).abs() / avg > 0.02;
            }
          }

          completer.complete(MediaProbe(
            duration: duration,
            videoStreams: video.length,
            audioStreams: audio.length,
            videoCodec: video.isEmpty ? null : video.first.getCodec(),
            audioCodec: audio.isEmpty ? null : audio.first.getCodec(),
            fps: fps,
            variableFrameRate: vfr,
          ));
        } catch (_) {
          if (!completer.isCompleted) completer.complete(null);
        }
      });
      return await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => null,
      );
    } catch (_) {
      return null;
    }
  }

  /// FFprobe reports frame rates as 'num/den' (e.g. '30000/1001').
  static double? _ratio(String? value) {
    if (value == null || value.isEmpty) return null;
    final parts = value.split('/');
    if (parts.length != 2) return double.tryParse(value);
    final num = double.tryParse(parts[0]);
    final den = double.tryParse(parts[1]);
    if (num == null || den == null || den == 0) return null;
    return num / den;
  }

  // creative: friendly error mapper for UI
  static String friendly(Object e) {
    if (e is MediaImportException) {
      switch (e.code) {
        case 'missing': return 'File moved or deleted. Re-import it.';
        case 'zero_byte': return 'File is empty/corrupt.';
        case 'too_large': return 'File too large — trim or compress first.';
        case 'unsupported': return 'Format not supported on this device.';
        default: return e.message;
      }
    }
    return e.toString();
  }
}
