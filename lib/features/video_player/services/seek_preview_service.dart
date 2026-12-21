import 'dart:typed_data';

import 'storyboard_service.dart';

/// Resolves seek-preview frames for the player.
///
/// The player depends on this small facade instead of importing
/// [StoryboardService] directly, keeping playback and background frame
/// generation decoupled.
class SeekPreviewService {
  SeekPreviewService._();

  static final SeekPreviewService instance = SeekPreviewService._();

  /// Instant storyboard frame for [position], or null when no storyboard is
  /// available (callers fall back to a single FFmpeg thumbnail).
  Uint8List? storyboardFrameFor({
    required String videoPath,
    required Duration position,
    required Duration duration,
  }) {
    StoryboardService.instance.ensureStarted();
    if (!StoryboardService.instance.isSupportedLocalPath(videoPath)) {
      return null;
    }
    return StoryboardService.instance.getFrameForPosition(
      videoPath: videoPath,
      position: position,
      duration: duration,
    );
  }
}
