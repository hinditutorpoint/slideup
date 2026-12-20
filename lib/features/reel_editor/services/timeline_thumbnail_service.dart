import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Renders one frame per timeline clip on demand and keeps a bounded cache of
/// the resulting futures, so rebuilding the timeline never re-runs FFmpeg for
/// a frame it already asked for.
class TimelineThumbnailService {
  TimelineThumbnailService._();

  static final TimelineThumbnailService instance = TimelineThumbnailService._();

  static const int _maxEntries = 120;

  final Map<String, Future<Uint8List?>> _futures = {};

  Future<Uint8List?> thumbnail(String sourcePath, Duration position) {
    final key = '$sourcePath|${position.inMilliseconds}';
    final cached = _futures[key];
    if (cached != null) return cached;
    if (_futures.length >= _maxEntries) {
      _futures.remove(_futures.keys.first);
    }
    final future = _extract(sourcePath, position);
    _futures[key] = future;
    return future;
  }

  Future<Uint8List?> _extract(String sourcePath, Duration position) async {
    File? outFile;
    try {
      if (sourcePath.isEmpty) return null;
      if (!await File(sourcePath).exists()) return null;
      final dir = await getTemporaryDirectory();
      outFile = File(
        '${dir.path}/reel_thumb_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );
      // Argument list instead of a shell string: source paths may contain
      // spaces, quotes or Unicode (spec section 32).
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-ss',
        (position.inMilliseconds / 1000).toStringAsFixed(3),
        '-i',
        sourcePath,
        '-frames:v',
        '1',
        '-vf',
        'scale=160:-2',
        '-q:v',
        '4',
        outFile.path,
      ]);
      final code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code)) return null;
      if (!await outFile.exists()) return null;
      return await outFile.readAsBytes();
    } catch (e) {
      // Thumbnails are cosmetic: never let one break the timeline.
      debugPrint('Timeline thumbnail failed: $e');
      return null;
    } finally {
      try {
        if (outFile != null && await outFile.exists()) {
          await outFile.delete();
        }
      } catch (_) {}
    }
  }

  void clear() => _futures.clear();
}
