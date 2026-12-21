import 'package:flutter/foundation.dart';

/// Immutable snapshot of what the video player is doing.
///
/// Published on [PlaybackActivityBus] so background services (storyboards,
/// thumbnails, ...) can react to playback without the player knowing about
/// them.
@immutable
class PlaybackActivity {
  final bool isPlaying;
  final String videoPath;
  final Duration position;
  final Duration duration;

  const PlaybackActivity({
    this.isPlaying = false,
    this.videoPath = '',
    this.position = Duration.zero,
    this.duration = Duration.zero,
  });

  bool sameAs(PlaybackActivity other) =>
      isPlaying == other.isPlaying &&
      videoPath == other.videoPath &&
      position == other.position &&
      duration == other.duration;
}

/// One-way playback state fan-out.
///
/// `VideoPlayerService` only publishes; consumers subscribe. This keeps the
/// playback path independent of storyboard/thumbnail generation.
class PlaybackActivityBus {
  PlaybackActivityBus._();

  static final PlaybackActivityBus instance = PlaybackActivityBus._();

  final ValueNotifier<PlaybackActivity> activity =
      ValueNotifier<PlaybackActivity>(const PlaybackActivity());

  void publish(PlaybackActivity next) {
    if (activity.value.sameAs(next)) return;
    activity.value = next;
  }
}
