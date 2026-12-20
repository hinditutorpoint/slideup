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
  final Object? copiedObject;

  bool get hasClipboard => copiedObject != null;

  const ReelTimelineState({
    this.currentPosition = Duration.zero,
    this.zoomLevel = 1.0,
    this.selectedId,
    this.lockedIds = const {},
    this.hiddenIds = const {},
    this.copiedObject,
  });
  ReelTimelineState copyWith({
    Duration? currentPosition,
    double? zoomLevel,
    String? selectedId,
    bool clearSel = false,
    Set<String>? lockedIds,
    Set<String>? hiddenIds,
    Object? copiedObject,
    bool clearClipboard = false,
  }) => ReelTimelineState(
    currentPosition: currentPosition ?? this.currentPosition,
    zoomLevel: zoomLevel ?? this.zoomLevel,
    selectedId: clearSel ? null : selectedId ?? this.selectedId,
    lockedIds: lockedIds ?? this.lockedIds,
    hiddenIds: hiddenIds ?? this.hiddenIds,
    copiedObject: clearClipboard ? null : copiedObject ?? this.copiedObject,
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
      copiedObject: state.copiedObject,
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

  /// Delete any selected timeline object (video, audio, overlay, text,
  /// sticker, or shape) and clean up its transitions.
  bool deleteSelected(String id) {
    final p = _project;
    if (p == null) return false;

    final nextVideos = p.videoTracks.where((e) => e.id != id).toList();
    if (nextVideos.length != p.videoTracks.length) {
      deleteClip(id);
      return true;
    }

    final nextAudio = p.audioTracks.where((e) => e.id != id).toList();
    final nextOverlays = p.overlayTracks.where((e) => e.id != id).toList();
    final nextTexts = p.textLayers.where((e) => e.id != id).toList();
    final nextStickers = p.stickerLayers.where((e) => e.id != id).toList();
    final nextShapes = p.shapeLayers.where((e) => e.id != id).toList();

    final changed = nextAudio.length != p.audioTracks.length ||
        nextOverlays.length != p.overlayTracks.length ||
        nextTexts.length != p.textLayers.length ||
        nextStickers.length != p.stickerLayers.length ||
        nextShapes.length != p.shapeLayers.length;
    if (!changed) return false;

    final nextTransitions =
        p.transitions.where((tr) => tr.targetId != id).toList();

    _pushHistory();
    _project = p.copyWith(
      audioTracks: nextAudio,
      overlayTracks: nextOverlays,
      textLayers: nextTexts,
      stickerLayers: nextStickers,
      shapeLayers: nextShapes,
      transitions: nextTransitions,
    );
    state = state.copyWith(clearSel: state.selectedId == id);
    onProjectChanged?.call(_project!);
    return true;
  }

  /// Copy any timeline object (video, audio, overlay, text, sticker, or shape)
  /// to the in-editor clipboard so the Paste icon appears.
  bool copySelected(String id) {
    final p = _project;
    if (p == null) return false;

    final Object? found =
        p.videoTracks.where((e) => e.id == id).firstOrNull ??
        p.audioTracks.where((e) => e.id == id).firstOrNull ??
        p.overlayTracks.where((e) => e.id == id).firstOrNull ??
        p.textLayers.where((e) => e.id == id).firstOrNull ??
        p.stickerLayers.where((e) => e.id == id).firstOrNull ??
        p.shapeLayers.where((e) => e.id == id).firstOrNull;
    if (found == null) return false;

    state = state.copyWith(copiedObject: found);
    return true;
  }

  /// Paste the last copied object at the current playhead position.
  String? pasteAtPlayhead() {
    final p = _project;
    final copied = state.copiedObject;
    if (p == null || copied == null) return null;

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final pos = state.currentPosition;
    String? newId;
    ReelProject updated;

    if (copied is ReelVideoTrack) {
      newId = 'vid_paste_$stamp';
      final dup = copied.copyWith(
        id: newId,
        startTime: copied.startTime + copied.trimmedDuration,
      );
      final list = [...p.videoTracks, dup];
      _reflow(list);
      updated = p.copyWith(videoTracks: list);
    } else if (copied is ReelAudioTrack) {
      newId = 'aud_paste_$stamp';
      final dup = ReelAudioTrack(
        id: newId,
        sourcePath: copied.sourcePath,
        startTime: pos,
        trimStart: copied.trimStart,
        trimEnd: copied.trimEnd,
        volume: copied.volume,
        mute: copied.mute,
        fadeIn: copied.fadeIn,
        fadeOut: copied.fadeOut,
      );
      updated = p.copyWith(audioTracks: [...p.audioTracks, dup]);
    } else if (copied is ReelOverlayTrack) {
      newId = 'ovl_paste_$stamp';
      final dur = copied.endTime > copied.startTime
          ? copied.endTime - copied.startTime
          : const Duration(seconds: 3);
      final dup = copied.copyWith(
        id: newId,
        startTime: pos,
        endTime: pos + dur,
        zIndex: copied.zIndex + 1,
      );
      updated = p.copyWith(overlayTracks: [...p.overlayTracks, dup]);
    } else if (copied is ReelTextLayer) {
      newId = 'txt_paste_$stamp';
      final dur = copied.endTime > copied.startTime
          ? copied.endTime - copied.startTime
          : const Duration(seconds: 3);
      final dup = copied.copyWith(
        id: newId,
        startTime: pos,
        endTime: pos + dur,
        zIndex: copied.zIndex + 1,
      );
      updated = p.copyWith(textLayers: [...p.textLayers, dup]);
    } else if (copied is ReelStickerLayer) {
      newId = 'stk_paste_$stamp';
      final dur = copied.endTime > copied.startTime
          ? copied.endTime - copied.startTime
          : const Duration(seconds: 3);
      final dup = copied.copyWith(
        id: newId,
        startTime: pos,
        endTime: pos + dur,
        zIndex: copied.zIndex + 1,
      );
      updated = p.copyWith(stickerLayers: [...p.stickerLayers, dup]);
    } else if (copied is ReelShapeLayer) {
      newId = 'shp_paste_$stamp';
      final dur = copied.endTime > copied.startTime
          ? copied.endTime - copied.startTime
          : const Duration(seconds: 3);
      final dup = ReelShapeLayer(
        id: newId,
        shapeType: copied.shapeType,
        startTime: pos,
        endTime: pos + dur,
        x: copied.x,
        y: copied.y,
        scale: copied.scale,
        rotation: copied.rotation,
        opacity: copied.opacity,
        fillColor: copied.fillColor,
        strokeColor: copied.strokeColor,
        strokeWidth: copied.strokeWidth,
        zIndex: copied.zIndex + 1,
      );
      updated = p.copyWith(shapeLayers: [...p.shapeLayers, dup]);
    } else {
      return null;
    }

    _pushHistory();
    _project = updated;
    state = state.copyWith(selectedId: newId);
    onProjectChanged?.call(_project!);
    return newId;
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
