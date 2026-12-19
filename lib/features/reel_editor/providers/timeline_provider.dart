import 'package:flutter_riverpod/legacy.dart';
import '../models/reel_project.dart';
import '../core/validation/numeric_guard.dart';
import 'history_provider.dart';

/// Timeline engine — multi-track, snap, zoom 0.5-5, efficient updates.
class ReelTimelineState {
  final Duration currentPosition;
  final double zoomLevel; // 0.5-5
  final String? selectedId;
  final Set<String> lockedIds;
  final Set<String> hiddenIds;
  const ReelTimelineState({
    this.currentPosition = Duration.zero,
    this.zoomLevel = 1.0,
    this.selectedId,
    this.lockedIds = const {},
    this.hiddenIds = const {},
  });
  ReelTimelineState copyWith({
    Duration? currentPosition,
    double? zoomLevel,
    String? selectedId,
    bool clearSel = false,
    Set<String>? lockedIds,
    Set<String>? hiddenIds,
  }) => ReelTimelineState(
    currentPosition: currentPosition ?? this.currentPosition,
    zoomLevel: zoomLevel ?? this.zoomLevel,
    selectedId: clearSel ? null : selectedId ?? this.selectedId,
    lockedIds: lockedIds ?? this.lockedIds,
    hiddenIds: hiddenIds ?? this.hiddenIds,
  );
}

class ReelTimelineNotifier extends StateNotifier<ReelTimelineState> {
  ReelTimelineNotifier() : super(const ReelTimelineState());
  ReelProject? _project;
  void Function(ReelProject)? onProjectChanged;

  /// Undo/redo history, injected by [reelTimelineProvider]. Every mutation
  /// records the pre-change project so Undo/Redo actually work.
  HistoryNotifier? history;

  void _pushHistory({String? coalesceId}) {
    final p = _project;
    if (p != null) history?.push(p, coalesceId: coalesceId);
  }

  void loadProject(ReelProject p) {
    _project = p;
    state = ReelTimelineState(
      currentPosition: Duration.zero,
      zoomLevel: state.zoomLevel,
    );
  }

  /// Replace the project after an edit, recording the previous state for undo.
  /// Playback position and selection are left untouched so live edits (drag,
  /// filter change, sticker/audio add) don't jump the playhead to zero.
  void updateProject(ReelProject p, {String? coalesceId}) {
    _pushHistory(coalesceId: coalesceId);
    _project = p;
    onProjectChanged?.call(p);
  }

  /// Restore a project from undo/redo without recording new history. Keeps the
  /// playhead (clamped to the restored duration) and any still-valid selection
  /// instead of jumping back to zero.
  void restoreProject(ReelProject p) {
    _project = p;
    final max = p.computedDuration;
    var pos = state.currentPosition;
    if (pos > max) pos = max;
    final ids = <String>{
      ...p.videoTracks.map((e) => e.id),
      ...p.audioTracks.map((e) => e.id),
      ...p.overlayTracks.map((e) => e.id),
      ...p.textLayers.map((e) => e.id),
      ...p.stickerLayers.map((e) => e.id),
      ...p.shapeLayers.map((e) => e.id),
    };
    final sel = state.selectedId != null && ids.contains(state.selectedId)
        ? state.selectedId
        : null;
    state = ReelTimelineState(
      currentPosition: pos,
      zoomLevel: state.zoomLevel,
      selectedId: sel,
      lockedIds: state.lockedIds,
      hiddenIds: state.hiddenIds,
    );
    onProjectChanged?.call(p);
  }

  ReelProject? get project => _project;

  void setPosition(Duration pos) {
    if (!NumericGuard.isValidDuration(pos)) return;
    final max = _project?.computedDuration ?? const Duration(minutes: 10);
    if (pos > max) pos = max;
    state = state.copyWith(currentPosition: pos);
  }

  void setZoom(double z) {
    if (z.isNaN || z.isInfinite) return;
    state = state.copyWith(zoomLevel: z.clamp(0.5, 5.0));
  }

  void select(String? id) =>
      state = state.copyWith(selectedId: id, clearSel: id == null);

  // ── Clip operations ──────────────────────────────────────────────────────

  void addVideoClip(ReelVideoTrack clip) {
    if (_project == null) return;
    _pushHistory();
    _project = _project!.copyWith(
      videoTracks: [..._project!.videoTracks, clip],
    );
    onProjectChanged?.call(_project!);
  }

  /// Reposition clips sequentially while preserving every edit field.
  void _reflow(List<ReelVideoTrack> list) {
    Duration cursor = Duration.zero;
    for (int i = 0; i < list.length; i++) {
      list[i] = list[i].copyWith(startTime: cursor);
      cursor += list[i].trimmedDuration;
    }
  }

  void deleteClip(String id) {
    if (_project == null) return;
    final list = _project!.videoTracks.where((e) => e.id != id).toList();
    if (list.length == _project!.videoTracks.length) return;
    _reflow(list);
    _pushHistory();
    _project = _project!.copyWith(videoTracks: list);
    final newMax = _project!.computedDuration;
    final clampedPos = state.currentPosition > newMax
        ? newMax
        : state.currentPosition;
    state = state.copyWith(
      currentPosition: clampedPos,
      clearSel: state.selectedId == id,
    );
    onProjectChanged?.call(_project!);
  }

  void duplicateClip(String id) {
    if (_project == null) return;
    final src = _project!.videoTracks.where((e) => e.id == id).firstOrNull;
    if (src == null) return;
    final dup = src.copyWith(
      id: '${src.id}_dup_${DateTime.now().millisecondsSinceEpoch}',
      startTime: src.startTime + src.trimmedDuration,
    );
    final list = [..._project!.videoTracks, dup];
    _reflow(list);
    _pushHistory();
    _project = _project!.copyWith(videoTracks: list);
    state = state.copyWith(selectedId: dup.id);
    onProjectChanged?.call(_project!);
  }

  void splitAtPlayhead() {
    if (_project == null) return;
    final pos = state.currentPosition;
    final idx = _project!.videoTracks.indexWhere(
      (c) => pos >= c.startTime && pos < c.startTime + c.trimmedDuration,
    );
    if (idx == -1) return;
    final clip = _project!.videoTracks[idx];
    final offsetInClip = pos - clip.startTime;
    final speed = clip.speed;
    final sourceOffset = Duration(
      milliseconds: (offsetInClip.inMilliseconds * speed).round(),
    );
    final splitPoint = clip.trimStart + sourceOffset;
    if (splitPoint <= clip.trimStart || splitPoint >= clip.trimEnd) return;

    final left = clip.copyWith(trimEnd: splitPoint);
    final right = clip.copyWith(
      id: '${clip.id}_s${DateTime.now().millisecondsSinceEpoch}',
      startTime: pos,
      trimStart: splitPoint,
    );
    final list = [..._project!.videoTracks];
    list[idx] = left;
    list.insert(idx + 1, right);
    _reflow(list);
    _pushHistory();
    _project = _project!.copyWith(videoTracks: list);
    state = state.copyWith(selectedId: right.id);
    onProjectChanged?.call(_project!);
  }

  void reorderClips(int oldIdx, int newIdx) {
    if (_project == null) return;
    final list = [..._project!.videoTracks];
    if (oldIdx < 0 || oldIdx >= list.length || newIdx < 0 || newIdx > list.length) {
      return;
    }
    if (newIdx > oldIdx) newIdx--;
    final item = list.removeAt(oldIdx);
    list.insert(newIdx, item);
    _reflow(list);
    _pushHistory();
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateTrim(String id, Duration trimStart, Duration trimEnd) {
    if (_project == null) return;
    if (!NumericGuard.isValidDuration(trimStart) ||
        !NumericGuard.isValidDuration(trimEnd)) {
      return;
    }
    if (trimEnd <= trimStart) return;
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    final old = list[idx];
    if (trimStart < Duration.zero || trimEnd > old.sourceDuration) return;
    list[idx] = old.copyWith(trimStart: trimStart, trimEnd: trimEnd);
    _reflow(list);
    _pushHistory(coalesceId: 'trim_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateSpeed(String id, double speed) {
    if (_project == null) return;
    if (speed.isNaN || speed.isInfinite) return;
    speed = speed.clamp(0.25, 4.0);
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(speed: speed);
    _reflow(list);
    _pushHistory(coalesceId: 'speed_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateVolume(String id, double vol) {
    if (_project == null) return;
    if (vol.isNaN || vol.isInfinite) return;
    vol = vol.clamp(0.0, 2.0);
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(volume: vol);
    _pushHistory(coalesceId: 'volume_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateRotation(String id, double rotation) {
    if (_project == null) return;
    if (rotation.isNaN || rotation.isInfinite) return;
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(rotation: rotation % 360);
    _pushHistory(coalesceId: 'rotate_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateFlip(String id, {bool? flipH, bool? flipV}) {
    if (_project == null) return;
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(
      flipH: flipH ?? list[idx].flipH,
      flipV: flipV ?? list[idx].flipV,
    );
    _pushHistory(coalesceId: 'flip_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  void updateMute(String id, bool mute) {
    if (_project == null) return;
    final list = [..._project!.videoTracks];
    final idx = list.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(mute: mute);
    _pushHistory(coalesceId: 'mute_$id');
    _project = _project!.copyWith(videoTracks: list);
    onProjectChanged?.call(_project!);
  }

  Duration snap(
    Duration pos, {
    Duration threshold = const Duration(milliseconds: 150),
  }) {
    if (_project == null) return pos;
    final candidates = <Duration>[Duration.zero, _project!.computedDuration];
    for (final c in _project!.videoTracks) {
      candidates.add(c.startTime);
      candidates.add(c.startTime + c.trimmedDuration);
    }
    for (final cand in candidates) {
      if ((pos - cand).inMilliseconds.abs() <= threshold.inMilliseconds) {
        return cand;
      }
    }
    return pos;
  }
}

final reelTimelineProvider =
    StateNotifierProvider<ReelTimelineNotifier, ReelTimelineState>((ref) {
  final notifier = ReelTimelineNotifier();
  notifier.history = ref.read(historyProvider.notifier);
  return notifier;
});
