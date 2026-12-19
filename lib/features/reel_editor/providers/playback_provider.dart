import 'package:flutter_riverpod/legacy.dart';
import '../state/reel_editor_state.dart';

/// Transport state for the reel editor.
///
/// Position is no longer invented by a timer: [syncPosition] is called by the
/// preview engine whenever the real video_player advances, so the playhead,
/// timecode and clip switching stay in sync with what is actually on screen.
class PlaybackNotifier extends StateNotifier<PlaybackState> {
  PlaybackNotifier() : super(const PlaybackState());
  Duration _duration = Duration.zero;

  void setDuration(Duration d) {
    if (d.isNegative) d = Duration.zero;
    _duration = d;
    if (state.position > d) seekTo(d);
  }

  void setPlaying(bool playing) {
    if (playing == state.isPlaying) return;
    state = state.copyWith(isPlaying: playing);
  }

  void seekTo(Duration pos) {
    if (pos.isNegative) pos = Duration.zero;
    if (pos > _duration) pos = _duration;
    state = state.copyWith(position: pos);
  }

  /// Called from the preview engine's player listener. Updates the displayed
  /// position to the real one and stops the transport at the end of the reel.
  void syncPosition(Duration pos) {
    if (pos.isNegative) pos = Duration.zero;
    if (pos > _duration) pos = _duration;
    final ended = _duration > Duration.zero && pos >= _duration;
    if (state.position == pos && state.isPlaying == !ended) return;
    state = state.copyWith(
      position: pos,
      isPlaying: ended ? false : state.isPlaying,
    );
  }

  void setVolume(double v) {
    if (v.isNaN || v.isInfinite) return;
    state = state.copyWith(volume: v.clamp(0, 2));
  }

  void toggleMute() => state = state.copyWith(isMuted: !state.isMuted);
}

final playbackProvider =
    StateNotifierProvider<PlaybackNotifier, PlaybackState>((ref) => PlaybackNotifier());
