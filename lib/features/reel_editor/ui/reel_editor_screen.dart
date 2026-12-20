import 'dart:io';
import 'dart:math' as math;
import 'package:disk_space_plus/disk_space_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../engine/preview_engine.dart';
import '../models/canvas_preset.dart';
import '../models/reel_project.dart';
import '../providers/canvas_provider.dart';
import '../providers/playback_provider.dart';
import '../providers/history_provider.dart';
import '../providers/timeline_provider.dart';
import '../providers/autosave_provider.dart';
import '../providers/overlay_provider.dart';
import '../providers/audio_provider.dart';
import '../providers/selection_provider.dart';
import '../providers/export_provider.dart';
import '../core/validation/numeric_guard.dart';
import '../core/errors/reel_exceptions.dart';
import '../services/media_import_service.dart';
import 'preview/preview_canvas.dart';
import 'sheets/text_sheet.dart';
import 'sheets/image_sheet.dart';
import 'sheets/clip_edit_sheet.dart';
import 'sheets/projects_sheet.dart';
import 'sheets/asset_chooser_sheet.dart';
import 'panels/properties_panel.dart';
import 'panels/layers_panel.dart';
import 'panels/transition_panel.dart';
import '../../ai_models/models/ai_model_spec.dart';
import '../../ai_models/models/ai_edit_action.dart';
import '../../ai_models/services/ai_edit_planner_service.dart';
import '../../ai_models/services/ai_media_service.dart';
import '../../ai_models/services/vision_onnx_service.dart';
import '../../ai_models/services/ai_model_manager.dart';
import '../models/text_preset.dart';
import '../../speaker_player/screens/models_screen.dart';
import '../../speaker_player/services/tts_service.dart';
import '../../speaker_player/tts_controller.dart';
import '../../speaker_player/providers/model_download_provider.dart';
import '../../speaker_player/models/download_model.dart';
import '../../../screens/settings_screen.dart';
import 'canvas/canvas_editor.dart';
import 'timeline/timeline_editor.dart';

enum EditorMode { reel, video }

enum _Tool {
  none,
  trim,
  text,
  assets,
  filter,
  speed,
  canvas,
  layers,
  transition,
  ai,
  tracks,
  properties,
}

// Studio design tokens (CapCut / VN inspired dark palette)
const _kBg = Color(0xFF070709);
const _kSurface = Color(0xFF111116);
const _kSurfaceElevated = Color(0xFF1A1A22);
const _kBorder = Color(0x18FFFFFF);
const _kAccent = Color(0xFF5B8CFF);
const _kAccent2 = Color(0xFF7B5CFF);
const _kDanger = Color(0xFFEF4444);

class ReelEditorScreen extends ConsumerStatefulWidget {
  final EditorMode mode;
  final String? videoPath;
  const ReelEditorScreen({
    super.key,
    this.mode = EditorMode.reel,
    this.videoPath,
  });

  @override
  ConsumerState<ReelEditorScreen> createState() => _ReelEditorScreenState();
}

class _ReelEditorScreenState extends ConsumerState<ReelEditorScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final PreviewEngine _engine;
  late final AnimationController _panelCtrl;
  late final Animation<double> _panelAnim;
  _Tool _tool = _Tool.none;
  bool _loaded = false;
  bool _loading = false;
  bool _aiBusy = false;
  String? _aiStatus;
  String _selectedFilter = 'None';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setWakelock(true);
    _engine = PreviewEngine();
    _panelCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _panelAnim = CurvedAnimation(parent: _panelCtrl, curve: Curves.easeOutCubic);
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    // The timeline is the single source of truth. Mirror every project
    // mutation into autosave and the overlay/audio providers used by the
    // properties panel and the text/image sheets, so their edits are no
    // longer written to a detached, always-null state.
    final timeline = ref.read(reelTimelineProvider.notifier);
    timeline.onProjectChanged = (p) {
      // The preview engine must see every edit, otherwise multi-clip seeking
      // and per-clip rotation/flip/volume keep using a stale project.
      _engine.setProject(p);
      ref.read(autosaveProvider).schedule(p);
      ref.read(overlayProvider.notifier).load(p);
      ref.read(audioProvider.notifier).load(p);
    };
    ref.read(overlayProvider.notifier).onChanged =
        (p) => timeline.updateProject(p);
    ref.read(audioProvider.notifier).onChanged =
        (p) => timeline.updateProject(p);

    // Drive the playhead and transport bar from the real player position.
    _engine.onPositionChanged = (pos) {
      ref.read(playbackProvider.notifier).syncPosition(pos);
      ref.read(reelTimelineProvider.notifier).setPosition(pos);
    };

    if (widget.videoPath != null) {
      await _loadVideo(widget.videoPath!);
    }
    if (widget.mode == EditorMode.video) {
      ref.read(canvasProvider.notifier).setPreset(CanvasPreset.landscape169);
    }
  }

  Future<void> _loadVideo(String path, {bool append = false}) async {
    if (!mounted || _loading) return;
    setState(() => _loading = true);
    try {
      final notifier = ref.read(reelTimelineProvider.notifier);
      final existingProj = notifier.project;

      // Probe streams/codec/fps first: a file without a video stream or a
      // wildly variable frame rate should be reported now, not deep in FFmpeg.
      final probe = await MediaImportService().probe(path);
      if (probe != null) {
        if (!probe.hasVideo) {
          throw const MediaImportException('no_video', 'No video stream found');
        }
        if (probe.variableFrameRate && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Variable frame rate (${probe.fps?.toStringAsFixed(1) ?? '?'} fps avg) - timing may drift',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }

      if (append && existingProj != null && existingProj.videoTracks.isNotEmpty) {
        final probe = PreviewEngine();
        Duration clipDur = const Duration(seconds: 5);
        try {
          await probe.load(path);
          if (probe.duration > Duration.zero) clipDur = probe.duration;
        } finally {
          await probe.dispose();
        }
        if (!mounted) return;
        final newTrack = ReelVideoTrack(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          sourcePath: path,
          sourceDuration: clipDur,
          startTime: existingProj.computedDuration,
          trimEnd: clipDur,
        );
        final updated = existingProj.copyWith(
          videoTracks: [...existingProj.videoTracks, newTrack],
        );
        notifier.updateProject(updated);
        _engine.setProject(updated);
        ref.read(playbackProvider.notifier).setDuration(updated.computedDuration);
        setState(() {
          _loaded = true;
          _loading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Clip added (${updated.videoTracks.length} clips total)'),
            duration: const Duration(milliseconds: 1100),
          ),
        );
        return;
      }

      await _engine.load(path);
      if (!mounted) return;

      ref.read(playbackProvider.notifier).setDuration(_engine.duration);

      final track = ReelVideoTrack(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        sourcePath: path,
        sourceDuration: _engine.duration,
        trimEnd: _engine.duration,
      );
      final project = ReelProject.create(
        'Reel ${DateTime.now().hour}:${DateTime.now().minute.toString().padLeft(2, '0')}',
      ).copyWith(videoTracks: [track]);

      ref.read(historyProvider.notifier).clear();
      notifier.loadProject(project);
      _engine.setProject(project);
      ref.read(overlayProvider.notifier).load(project);
      ref.read(audioProvider.notifier).load(project);

      if (_engine.controller != null) {
        final size = _engine.controller!.value.size;
        if (size.height > size.width) {
          ref.read(canvasProvider.notifier).setPreset(CanvasPreset.reel916);
        } else {
          ref.read(canvasProvider.notifier).setPreset(CanvasPreset.landscape169);
        }
      }

      setState(() {
        _loaded = true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to load video: ${MediaImportService.friendly(e)}'),
          backgroundColor: _kDanger,
        ),
      );
    }
  }

  Future<void> _pickVideo({bool append = false}) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.video,
        allowMultiple: true,
      );
      if (result == null || result.files.isEmpty) return;
      for (int i = 0; i < result.files.length; i++) {
        final path = result.files[i].path;
        if (path == null) continue;
        await _loadVideo(path, append: append || i > 0);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to pick video: $e'),
          backgroundColor: _kDanger,
        ),
      );
    }
  }

  Future<void> _importAudio() async {
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Import a video first to add audio tracks'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        allowMultiple: true,
      );
      if (result == null || result.files.isEmpty) return;
      final added = <ReelAudioTrack>[];
      final defaultEnd = proj.computedDuration > Duration.zero
          ? proj.computedDuration
          : const Duration(seconds: 30);
      for (final f in result.files) {
        final path = f.path;
        if (path == null) continue;
        try {
          await MediaImportService().validate(path);
          final probe = await MediaImportService().probe(path);
          // Skip files ffprobe proves have no audio stream; a null probe is
          // inconclusive and still allowed through.
          if (probe != null && !probe.hasAudio) continue;
        } on MediaImportException catch (e) {
          debugPrint('audio import skipped: ${e.code} ${e.message}');
          continue;
        }
        added.add(
          ReelAudioTrack(
            id: '${DateTime.now().microsecondsSinceEpoch}_${added.length}',
            sourcePath: path,
            startTime: ref.read(reelTimelineProvider).currentPosition,
            trimEnd: defaultEnd,
          ),
        );
      }
      if (added.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No valid audio files selected')),
        );
        return;
      }
      final updated = proj.copyWith(audioTracks: [...proj.audioTracks, ...added]);
      notifier.updateProject(updated);
      HapticFeedback.selectionClick();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${added.length} audio track${added.length == 1 ? '' : 's'} added'),
          duration: const Duration(milliseconds: 1100),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to import audio: $e'),
          backgroundColor: _kDanger,
        ),
      );
    }
  }

  void _setWakelock(bool enable) {
    final future = enable ? WakelockPlus.enable() : WakelockPlus.disable();
    future.catchError((Object e) {
      debugPrint('Failed to ${enable ? 'enable' : 'disable'} wakelock: $e');
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _setWakelock(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _setWakelock(false);
    }
  }

  @override
  void dispose() {
    _setWakelock(false);
    WidgetsBinding.instance.removeObserver(this);
    // Detach every callback that can outlive this widget. Otherwise a late
    // player tick or provider edit can call ref.read on a disposed ref.
    _engine.onPositionChanged = null;
    try {
      ref.read(reelTimelineProvider.notifier).onProjectChanged = null;
      ref.read(overlayProvider.notifier).onChanged = null;
      ref.read(audioProvider.notifier).onChanged = null;
    } catch (_) {}
    // Persist the last debounced edits before the editor goes away: dispose
    // runs after the route pops, but the autosave provider is app-scoped.
    try {
      ref.read(autosaveProvider).flush();
    } catch (_) {}
    _engine.dispose();
    _panelCtrl.dispose();
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    // Android may kill the process right after this signal: persist the
    // debounced edits and drop cached images while we still can.
    try {
      ref.read(autosaveProvider).flush();
    } catch (_) {}
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    super.didHaveMemoryPressure();
  }

  void _tap(_Tool t) {
    setState(() {
      if (_tool == t) {
        _tool = _Tool.none;
        _panelCtrl.reverse();
      } else {
        _tool = t;
        _panelCtrl.forward();
      }
    });
    HapticFeedback.selectionClick();
  }

  void _undo() {
    final h = ref.read(historyProvider.notifier);
    final hs = ref.read(historyProvider);
    final p = ref.read(reelTimelineProvider.notifier).project;
    if (hs.canUndo && p != null) {
      final prev = h.undo(p);
      if (prev != null) {
        ref.read(reelTimelineProvider.notifier).restoreProject(prev);
        _engine.setProject(prev);
        ref.read(playbackProvider.notifier).setDuration(prev.computedDuration);
      }
    }
    HapticFeedback.selectionClick();
  }

  void _redo() {
    final h = ref.read(historyProvider.notifier);
    final hs = ref.read(historyProvider);
    final p = ref.read(reelTimelineProvider.notifier).project;
    if (hs.canRedo && p != null) {
      final next = h.redo(p);
      if (next != null) {
        ref.read(reelTimelineProvider.notifier).restoreProject(next);
        _engine.setProject(next);
        ref.read(playbackProvider.notifier).setDuration(next.computedDuration);
      }
    }
    HapticFeedback.selectionClick();
  }

  @override
  Widget build(BuildContext context) {
    final ls = MediaQuery.of(context).orientation == Orientation.landscape;
    final tab = MediaQuery.of(context).size.shortestSide > 600;
    return Scaffold(
      backgroundColor: _kBg,
      body: SafeArea(child: (ls && tab) ? _landscape() : _portrait()),
    );
  }

  void _openProjectsSheet() {
    showReelProjectsSheet(
      context,
      ref,
      onOpenProject: _openSavedProject,
      onClearWorkspace: _clearWorkspace,
    );
  }

  Future<void> _openSavedProject(ReelProject proj) async {
    if (!mounted) return;
    final repo = ref.read(reelProjectRepositoryProvider);
    var toOpen = proj;
    final recovered = repo.loadAutosave(proj.id);
    if (recovered != null && recovered.modifiedAt.isAfter(proj.modifiedAt)) {
      final restore = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _kSurfaceElevated,
          title: const Text('Unsaved changes found',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          content: Text(
            'A crash-recovery autosave of "${proj.name}" is newer than the saved project. Restore it?',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Discard'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (restore == true) {
        toOpen = recovered;
      } else {
        await repo.clearAutosave(proj.id);
      }
    }
    if (!mounted) return;
    // Media paths come from the project file, so check them before opening:
    // a missing source should warn now instead of failing the FFmpeg export.
    final missing = <String>[];
    for (final v in toOpen.videoTracks) {
      if (v.sourcePath.isNotEmpty && !await File(v.sourcePath).exists()) {
        missing.add(v.sourcePath);
      }
    }
    for (final a in toOpen.audioTracks) {
      if (a.sourcePath.isNotEmpty && !await File(a.sourcePath).exists()) {
        missing.add(a.sourcePath);
      }
    }
    for (final o in toOpen.overlayTracks) {
      if (o.imagePath.isNotEmpty && !await File(o.imagePath).exists()) {
        missing.add(o.imagePath);
      }
    }
    if (!mounted) return;
    if (missing.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${missing.length} media file(s) missing - affected clips will be skipped on export',
          ),
          backgroundColor: _kDanger,
        ),
      );
    }
    // A marker left behind by a killed process means the last export never
    // finished; FFmpeg cannot resume, so just tell the user.
    final exportMarker = repo.readExportMarker();
    if (exportMarker != null &&
        exportMarker['projectId'] == toOpen.id &&
        mounted) {
      await repo.clearExportMarker();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Your last export was interrupted')),
      );
    }
    setState(() => _loading = true);
    try {
      ref.read(historyProvider.notifier).clear();
      ref.read(selectionProvider.notifier).clear();
      ref.read(reelTimelineProvider.notifier).loadProject(toOpen);
      ref.read(overlayProvider.notifier).load(toOpen);
      ref.read(audioProvider.notifier).load(toOpen);
      ref.read(canvasProvider.notifier).setPreset(toOpen.canvas.preset);
      _engine.setProject(toOpen);

      if (toOpen.videoTracks.isNotEmpty) {
        final firstPath = toOpen.videoTracks.first.sourcePath;
        if (firstPath.isNotEmpty && await File(firstPath).exists()) {
          await _engine.load(firstPath);
        }
      }
      if (!mounted) return;
      ref.read(playbackProvider.notifier).setDuration(toOpen.computedDuration);
      setState(() {
        _loaded = toOpen.videoTracks.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to open project: $e')),
      );
    }
  }

  Future<void> _clearWorkspace() async {
    await _engine.pause();
    final fresh = ReelProject.create('Untitled Reel');
    ref.read(historyProvider.notifier).clear();
    ref.read(selectionProvider.notifier).clear();
    ref.read(reelTimelineProvider.notifier).loadProject(fresh);
    ref.read(overlayProvider.notifier).load(fresh);
    ref.read(audioProvider.notifier).load(fresh);
    ref.read(playbackProvider.notifier).setDuration(Duration.zero);
    if (!mounted) return;
    setState(() {
      _loaded = false;
      _loading = false;
      _selectedFilter = 'None';
    });
  }

  Future<void> _openAssetChooser() async {
    final picked = await showAssetChooserSheet(context);
    if (picked == null || !mounted) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    switch (picked.kind) {
      case AssetKind.video:
        for (int i = 0; i < picked.paths.length; i++) {
          await _loadVideo(
            picked.paths[i],
            append: _loaded || i > 0,
          );
        }
      case AssetKind.image:
        final proj = notifier.project;
        if (proj == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Import a video first to add images')),
          );
          return;
        }
        final pos = ref.read(reelTimelineProvider).currentPosition;
        final total = proj.computedDuration > Duration.zero
            ? proj.computedDuration
            : const Duration(seconds: 10);
        final end = (pos + const Duration(seconds: 4)) <= total
            ? pos + const Duration(seconds: 4)
            : total;
        final maxZ = [
          0,
          for (final o in proj.overlayTracks) o.zIndex,
          for (final s in proj.stickerLayers) s.zIndex,
          for (final t in proj.textLayers) t.zIndex,
        ].reduce(math.max);
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final added = [
          for (int i = 0; i < picked.paths.length; i++)
            ReelOverlayTrack(
              id: 'img_${stamp}_$i',
              imagePath: picked.paths[i],
              startTime: pos,
              endTime: end > pos ? end : pos + const Duration(seconds: 3),
              zIndex: maxZ + 1 + i,
            ),
        ];
        notifier.updateProject(
          proj.copyWith(overlayTracks: [...proj.overlayTracks, ...added]),
        );
      case AssetKind.audio:
        final proj = notifier.project;
        if (proj == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Import a video first to add audio')),
          );
          return;
        }
        final pos = ref.read(reelTimelineProvider).currentPosition;
        final defaultEnd = proj.computedDuration > Duration.zero
            ? proj.computedDuration
            : const Duration(seconds: 30);
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final added = [
          for (int i = 0; i < picked.paths.length; i++)
            ReelAudioTrack(
              id: 'aud_${stamp}_$i',
              sourcePath: picked.paths[i],
              startTime: pos,
              trimEnd: (picked.durations != null &&
                      i < picked.durations!.length &&
                      picked.durations![i] > Duration.zero)
                  ? picked.durations![i]
                  : defaultEnd,
            ),
        ];
        notifier.updateProject(
          proj.copyWith(audioTracks: [...proj.audioTracks, ...added]),
        );
      case AssetKind.sticker:
        for (final asset in picked.paths) {
          _addSticker(asset);
        }
    }
  }

  Widget _portrait() => Column(
        children: [
          _TopBar(
            mode: widget.mode,
            onBack: () => Navigator.maybePop(context),
            onUndo: _undo,
            onRedo: _redo,
            onProjects: _openProjectsSheet,
            onImport: _openAssetChooser,
          ),
          Expanded(child: _canvas()),
          _PlaybackBar(engine: _engine),
          _TimelineDock(engine: _engine, onAddClip: _pickVideo),
          SizeTransition(
            sizeFactor: _panelAnim,
            axisAlignment: -1,
            child: _panel(),
          ),
          _BottomToolDock(active: _tool, onTap: _tap),
        ],
      );

  Widget _landscape() => Row(
        children: [
          Expanded(
            child: Column(
              children: [
                _TopBar(
                  mode: widget.mode,
                  onBack: () => Navigator.maybePop(context),
                  onUndo: _undo,
                  onRedo: _redo,
                  onProjects: _openProjectsSheet,
                  onImport: _openAssetChooser,
                ),
                Expanded(child: _canvas()),
                _PlaybackBar(engine: _engine),
                _TimelineDock(engine: _engine, onAddClip: _pickVideo),
                _BottomToolDock(active: _tool, onTap: _tap),
              ],
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            width: _tool != _Tool.none ? 280 : 0,
            decoration: const BoxDecoration(
              color: _kSurface,
              border: Border(left: BorderSide(color: _kBorder)),
            ),
            child: _tool != _Tool.none ? _panel() : const SizedBox.shrink(),
          ),
        ],
      );

  Widget _canvas() {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: _kSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _kBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PreviewCanvas(engine: _engine),
            if (!_loaded && !_loading) _EmptyStudio(onImport: _pickVideo),
            if (_loading)
              Container(
                color: _kBg.withValues(alpha: 0.85),
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: _kAccent,
                        ),
                      ),
                      SizedBox(height: 12),
                      Text(
                        'Preparing studio...',
                        style: TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: _ExportProgressPill(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panel() {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: _kSurface,
        border: Border(
          top: BorderSide(color: _kBorder),
        ),
      ),
      constraints: switch (_tool) {
        // Tight height + scrollable children prevents RenderFlex overflow on
        // short screens for the newly wired full-height panels.
        _Tool.canvas ||
        _Tool.layers ||
        _Tool.transition ||
        _Tool.tracks ||
        _Tool.properties =>
          const BoxConstraints(
            minHeight: 230,
            maxHeight: 230,
          ),
        _ => const BoxConstraints(maxHeight: 165),
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: switch (_tool) {
          _Tool.trim => _trimP(),
          _Tool.text => _textP(),
          _Tool.assets => _assetsP(),
          _Tool.filter => _filterP(),
          _Tool.speed => _speedP(),
          // Previously-unwired modules are now reachable from the tool dock.
          _Tool.canvas => CanvasEditor(engine: _engine),
          _Tool.layers => LayersPanel(onClose: () => _tap(_tool)),
          _Tool.transition => TransitionPanel(onClose: () => _tap(_tool)),
          _Tool.ai => _aiP(),
          _Tool.tracks => TimelineEditor(
              duration:
                  ref.watch(reelTimelineProvider.notifier).project?.computedDuration ??
                  const Duration(minutes: 1),
              engine: _engine,
            ),
          _Tool.properties => const PropertiesPanel(),
          _ => const SizedBox.shrink(),
        },
      ),
    );
  }

  Widget _trimP() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PanelHeader(title: 'Trim & Split', onClose: () => _tap(_tool)),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _ActionPill(
                  icon: Icons.content_cut_rounded,
                  label: 'Split',
                  onTap: () {
                    ref.read(reelTimelineProvider.notifier).splitAtPlayhead();
                    HapticFeedback.mediumImpact();
                  },
                ),
                const SizedBox(width: 8),
                _ActionPill(
                  icon: Icons.copy_rounded,
                  label: 'Duplicate',
                  onTap: () {
                    final s = ref.read(reelTimelineProvider).selectedId ??
                        ref.read(selectionProvider).id;
                    if (s != null) {
                      ref.read(reelTimelineProvider.notifier).duplicateClip(s);
                    }
                  },
                ),
                const SizedBox(width: 8),
                _ActionPill(
                  icon: Icons.tune_rounded,
                  label: 'Edit clip',
                  onTap: () {
                    final tlState = ref.read(reelTimelineProvider);
                    final id = tlState.selectedId ?? ref.read(selectionProvider).id;
                    final clip = ref
                        .read(reelTimelineProvider.notifier)
                        .project
                        ?.videoTracks
                        .where((c) => c.id == id)
                        .firstOrNull;
                    if (clip == null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Tap a clip on the timeline to select it first'),
                          duration: Duration(milliseconds: 1400),
                        ),
                      );
                      return;
                    }
                    showClipEditSheet(context, ref, clip);
                  },
                ),
                const SizedBox(width: 8),
                _ActionPill(
                  icon: Icons.add_photo_alternate_outlined,
                  label: 'Add Clip',
                  onTap: () => _pickVideo(append: true),
                ),
                const SizedBox(width: 8),
                _ActionPill(
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete',
                  color: _kDanger,
                  onTap: () {
                    final tl = ref.read(reelTimelineProvider);
                    final s = tl.selectedId ?? ref.read(selectionProvider).id;
                    if (s != null) {
                      ref.read(reelTimelineProvider.notifier).deleteClip(s);
                      HapticFeedback.mediumImpact();
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Tap a clip on the timeline to select it first'),
                          duration: Duration(milliseconds: 1400),
                        ),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      );

  Widget _textP() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PanelHeader(title: 'Text Overlay', onClose: () => _tap(_tool)),
          const SizedBox(height: 10),
          Row(
            children: [
              _ActionPill(
                icon: Icons.title_rounded,
                label: 'Add Text',
                onTap: () {
                  // Open TextSheet directly without popping ReelEditorScreen.
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: _kSurfaceElevated,
                    shape: const RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(18)),
                    ),
                    builder: (_) => const TextSheet(),
                  );
                },
              ),
            ],
          ),
        ],
      );

  void _addSticker(String assetPath) {
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Import a video first to add stickers'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final pos = ref.read(reelTimelineProvider).currentPosition;
    final total = proj.computedDuration;
    final end = (pos + const Duration(seconds: 3)) <= total
        ? pos + const Duration(seconds: 3)
        : total;
    final maxZ = [
      0,
      for (final o in proj.overlayTracks) o.zIndex,
      for (final s in proj.stickerLayers) s.zIndex,
      for (final t in proj.textLayers) t.zIndex,
    ].reduce(math.max);
    final layer = ReelStickerLayer(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      asset: assetPath,
      startTime: pos,
      endTime: end > pos ? end : pos + const Duration(seconds: 2),
      zIndex: maxZ + 1,
    );
    notifier.updateProject(
      proj.copyWith(stickerLayers: [...proj.stickerLayers, layer]),
    );
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Sticker added to timeline'),
        duration: Duration(milliseconds: 900),
      ),
    );
  }

  Future<void> _pickLocalVideos() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;
    final paths = result.files
        .map((f) => f.path)
        .whereType<String>()
        .where((p) => p.isNotEmpty)
        .toList();
    for (int i = 0; i < paths.length; i++) {
      await _loadVideo(paths[i], append: _loaded || i > 0);
    }
  }

  Future<void> _pickPixabayVideo() async {
    final video = await showPixabayVideoSheet(context);
    if (video == null || !mounted) return;
    final localPath = video.localPath;
    if (localPath == null || localPath.isEmpty) return;
    await _loadVideo(localPath, append: _loaded);
  }

  void _openImageSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: _kSurfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const ReelImageSheet(),
    );
  }

  Future<void> _pickLocalSticker() async {
    final asset = await showLocalStickersSheet(context);
    if (asset != null && mounted) _addSticker(asset);
  }

  Future<void> _pickPixabaySticker() async {
    final path = await showPixabayStickerSheet(context);
    if (path == null || !mounted) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first to add stickers')),
      );
      return;
    }
    final pos = ref.read(reelTimelineProvider).currentPosition;
    final total = proj.computedDuration > Duration.zero
        ? proj.computedDuration
        : const Duration(seconds: 10);
    final end = (pos + const Duration(seconds: 4)) <= total
        ? pos + const Duration(seconds: 4)
        : total;
    final maxZ = [
      0,
      for (final o in proj.overlayTracks) o.zIndex,
      for (final s in proj.stickerLayers) s.zIndex,
      for (final t in proj.textLayers) t.zIndex,
    ].reduce(math.max);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    notifier.updateProject(
      proj.copyWith(
        overlayTracks: [
          ...proj.overlayTracks,
          ReelOverlayTrack(
            id: 'pxstk_$stamp',
            imagePath: path,
            startTime: pos,
            endTime: end > pos ? end : pos + const Duration(seconds: 3),
            scale: 0.65,
            zIndex: maxZ + 1,
          ),
        ],
      ),
    );
  }

  Widget _assetGroup({
    required IconData icon,
    required String title,
    required Color color,
    required VoidCallback onLocal,
    required VoidCallback onPixabay,
  }) {
    return Container(
      width: 152,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _kSurfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 5),
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: onLocal,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Text(
                      'Device',
                      style: TextStyle(color: Colors.white70, fontSize: 10.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: onPixabay,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      'Stock',
                      style: TextStyle(
                        color: color,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _assetsP() {
    ref.watch(reelTimelineProvider);
    final tracks =
        ref.read(reelTimelineProvider.notifier).project?.audioTracks ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PanelHeader(title: 'Assets', onClose: () => _tap(_tool)),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _assetGroup(
                icon: Icons.videocam_rounded,
                title: 'Videos',
                color: _kAccent,
                onLocal: _pickLocalVideos,
                onPixabay: _pickPixabayVideo,
              ),
              const SizedBox(width: 8),
              _assetGroup(
                icon: Icons.image_rounded,
                title: 'Images',
                color: const Color(0xFF06B6D4),
                onLocal: _openImageSheet,
                onPixabay: _openImageSheet,
              ),
              const SizedBox(width: 8),
              _assetGroup(
                icon: Icons.music_note_rounded,
                title: tracks.isEmpty ? 'Audios' : 'Audios (${tracks.length})',
                color: const Color(0xFFE040FB),
                onLocal: _importAudio,
                onPixabay: _importPixabayAudio,
              ),
              const SizedBox(width: 8),
              _assetGroup(
                icon: Icons.sticky_note_2_outlined,
                title: 'Stickers',
                color: const Color(0xFF10B981),
                onLocal: _pickLocalSticker,
                onPixabay: _pickPixabaySticker,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _importPixabayAudio() async {
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first to add audio')),
      );
      return;
    }
    final track = await showPixabayMusicSheet(context);
    if (!mounted || track == null) return;
    final localPath = track.localPath;
    if (localPath == null || localPath.isEmpty) return;

    final latest = notifier.project ?? proj;
    final pos = ref.read(reelTimelineProvider).currentPosition;
    final defaultEnd = latest.computedDuration > Duration.zero
        ? latest.computedDuration
        : const Duration(seconds: 30);
    final audioTrack = ReelAudioTrack(
      id: 'pxb_${DateTime.now().microsecondsSinceEpoch}',
      sourcePath: localPath,
      startTime: pos,
      trimEnd: track.duration > Duration.zero ? track.duration : defaultEnd,
    );
    notifier.updateProject(
      latest.copyWith(audioTracks: [...latest.audioTracks, audioTrack]),
    );
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Added "${track.title}" to timeline'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Widget _filterP() {
    const filters = [
      ('None', Color(0xFF33333E)),
      ('Warm', Color(0xFFB45309)),
      ('Cool', Color(0xFF1D4ED8)),
      ('Vintage', Color(0xFF78350F)),
      ('B&W', Color(0xFF52525B)),
      ('Vivid', Color(0xFF7C3AED)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PanelHeader(title: 'Color Filters', onClose: () => _tap(_tool)),
        const SizedBox(height: 10),
        SizedBox(
          height: 62,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: filters.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final (label, swatch) = filters[i];
              final selected = _selectedFilter == label;
              return GestureDetector(
                onTap: () {
                  setState(() => _selectedFilter = label);
                  final notifier = ref.read(reelTimelineProvider.notifier);
                  final proj = notifier.project;
                  if (proj != null) {
                    notifier.updateProject(
                      proj.copyWith(
                        filterSettings: ReelFilterSettings(
                          filterId: label == 'None' ? null : label,
                          intensity: 1.0,
                        ),
                      ),
                    );
                  }
                  HapticFeedback.selectionClick();
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 52,
                      height: 40,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            swatch,
                            swatch.withValues(alpha: 0.45),
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: selected ? _kAccent : Colors.white12,
                          width: selected ? 2 : 1,
                        ),
                      ),
                      child: selected
                          ? const Icon(Icons.check_rounded,
                              size: 16, color: Colors.white)
                          : null,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? Colors.white : Colors.white54,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _speedP() {
    final sel = ref.watch(selectionProvider).id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PanelHeader(title: 'Speed', onClose: () => _tap(_tool)),
        const SizedBox(height: 6),
        if (sel != null)
          _SpeedSlider(
            onChanged: (v) =>
                ref.read(reelTimelineProvider.notifier).updateSpeed(sel, v),
          )
        else
          const Text(
            'Select a clip on the timeline to adjust speed',
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
      ],
    );
  }

  void _openAiSettings() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  Future<void> _runAutoCaptions() async {
    if (_aiBusy) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null || proj.videoTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first for Auto-Captions')),
      );
      return;
    }

    final readyEn = await AiMediaService.instance
        .isModelReady(AiModelCategory.captions);
    final readyMulti = await AiMediaService.instance
        .isModelReady(AiModelCategory.captionsMulti);
    if (!mounted) return;
    if (!readyEn && !readyMulti) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Download Whisper Tiny (Hindi/Multi or EN) in Settings → AI Models',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: _openAiSettings,
          ),
        ),
      );
      return;
    }

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Generating captions...';
    });

    try {
      final clip = proj.videoTracks.first;
      final res = await AiMediaService.instance.generateCaptions(
        videoPath: clip.sourcePath,
      );
      if (!mounted) return;

      if (!res.success || res.data == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.error ?? 'Auto-captions failed'),
            backgroundColor: _kDanger,
          ),
        );
        return;
      }

      final latest = notifier.project ?? proj;
      final maxZ = [
        0,
        for (final o in latest.overlayTracks) o.zIndex,
        for (final s in latest.stickerLayers) s.zIndex,
        for (final t in latest.textLayers) t.zIndex,
      ].reduce(math.max);

      final added = <ReelTextLayer>[
        for (int i = 0; i < res.data!.length; i++)
          ReelTextLayer(
            id: 'cap_${DateTime.now().microsecondsSinceEpoch}_$i',
            text: res.data![i].text,
            startTime: res.data![i].start,
            endTime: res.data![i].end,
            x: 0.5,
            y: 0.82,
            fontSize: 18,
            color: 0xFFFFFFFF,
            bgColor: 0xCC000000,
            bold: true,
            zIndex: maxZ + 1 + i,
          ),
      ];

      notifier.updateProject(
        latest.copyWith(textLayers: [...latest.textLayers, ...added]),
      );
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${added.length} caption segments added'),
          duration: const Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  Future<void> _runNoiseReduction() async {
    if (_aiBusy) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null || proj.videoTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first for Noise Reduction')),
      );
      return;
    }

    final ready = await AiMediaService.instance
        .isModelReady(AiModelCategory.noiseReduction);
    if (!mounted) return;
    if (!ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Download GTCRN model in Settings → AI Models first',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: _openAiSettings,
          ),
        ),
      );
      return;
    }

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Cleaning audio...';
    });

    try {
      final clip = proj.videoTracks.first;
      final dir = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final outDir = Directory('${dir.path}/ai_audio');
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outPath =
          '${outDir.path}/denoised_${DateTime.now().millisecondsSinceEpoch}.m4a';

      final res = await AiMediaService.instance.denoiseVideoAudio(
        videoPath: clip.sourcePath,
        outputM4aPath: outPath,
      );
      if (!mounted) return;

      if (!res.success || res.data == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.error ?? 'Noise reduction failed'),
            backgroundColor: _kDanger,
          ),
        );
        return;
      }

      final latest = notifier.project ?? proj;
      final cleanedTrack = ReelAudioTrack(
        id: 'denoise_${DateTime.now().microsecondsSinceEpoch}',
        sourcePath: res.data!,
        startTime: Duration.zero,
        trimEnd: latest.computedDuration > Duration.zero
            ? latest.computedDuration
            : const Duration(seconds: 30),
      );
      final mutedClips = [
        for (int i = 0; i < latest.videoTracks.length; i++)
          i == 0 ? latest.videoTracks[i].copyWith(mute: true) : latest.videoTracks[i],
      ];
      notifier.updateProject(
        latest.copyWith(
          videoTracks: mutedClips,
          audioTracks: [...latest.audioTracks, cleanedTrack],
        ),
      );
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Noise removed! Cleaned audio track added.'),
          duration: Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  Future<void> _handleVisionFeature(AiModelCategory category, String name) async {
    final modelId = category == AiModelCategory.bgRemoval
        ? 'bg_removal_u2netp'
        : 'upscaling_realesrgan_x2';
    final path = await AiModelManager.instance.getLocalPathIfDownloaded(modelId);
    if (!mounted) return;
    if (path == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Download $name model in Settings → AI Models'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: _openAiSettings,
          ),
        ),
      );
      return;
    }
    if (category != AiModelCategory.bgRemoval) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$name is not available yet.'),
          duration: const Duration(seconds: 4),
        ),
      );
      return;
    }

    final selected = ref.read(selectionProvider);
    final selectedOverlayId =
        selected.type == ReelSelectionType.overlay ? selected.id : null;
    final overlay = (ref.read(overlayProvider)?.overlayTracks ?? const [])
        .where((o) {
      if (selectedOverlayId == null) return true;
      return o.id == selectedOverlayId;
    }).firstOrNull;
    final overlayPath = overlay?.imagePath ?? '';
    if (overlayPath.isEmpty || !File(overlayPath).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select an image overlay on the timeline first.'),
        ),
      );
      return;
    }

    if (_aiBusy) return;
    setState(() {
      _aiBusy = true;
      _aiStatus = 'Removing background';
    });
    try {
      final bytes = await File(overlayPath).readAsBytes();
      final png = await VisionOnnxService.instance.removeBackground(bytes, path);
      if (!mounted) return;
      final dir = await getTemporaryDirectory();
      final outDir = Directory('${dir.path}/reel_image_fx');
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outPath =
          '${outDir.path}/remove_bg_${DateTime.now().microsecondsSinceEpoch}.png';
      await File(outPath).writeAsBytes(png, flush: true);
      if (!mounted) return;
      ref.read(overlayProvider.notifier).replaceOverlay(overlay!.id, outPath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Background removed'),
          duration: Duration(milliseconds: 1400),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Background removal failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  Future<void> _runRemoveSilence() async {
    if (_aiBusy) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null || proj.videoTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first to remove silence')),
      );
      return;
    }

    final ready =
        await AiMediaService.instance.isModelReady(AiModelCategory.vad);
    if (!mounted) return;
    if (!ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Download Auto-Cut Silence (Silero VAD) in Settings → AI Models',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: _openAiSettings,
          ),
        ),
      );
      return;
    }

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Detecting pauses...';
    });

    try {
      final clip = proj.videoTracks.first;
      final res = await AiMediaService.instance.detectSpeechSpans(
        videoPath: clip.sourcePath,
      );
      if (!mounted) return;

      if (!res.success || res.data == null || res.data!.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.error ?? 'No speech segments found'),
            backgroundColor: _kDanger,
          ),
        );
        return;
      }

      // Build sequential trimmed jump-cut clips for every speech span.
      final newClips = <ReelVideoTrack>[];
      Duration cursor = Duration.zero;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      for (int i = 0; i < res.data!.length; i++) {
        final span = res.data![i];
        final start = span.start < Duration.zero ? Duration.zero : span.start;
        final end = span.end > clip.sourceDuration
            ? clip.sourceDuration
            : span.end;
        if (end <= start) continue;
        final piece = clip.copyWith(
          id: 'vad_${stamp}_$i',
          startTime: cursor,
          trimStart: start,
          trimEnd: end,
        );
        newClips.add(piece);
        cursor += piece.trimmedDuration;
      }

      if (newClips.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No valid clips after silence removal')),
        );
        return;
      }

      final latest = notifier.project ?? proj;
      final remaining = latest.videoTracks.length > 1
          ? latest.videoTracks.sublist(1)
          : const <ReelVideoTrack>[];
      final combined = [...newClips, ...remaining];
      // Reflow remaining clips sequentially.
      Duration flow = Duration.zero;
      final reflowed = <ReelVideoTrack>[];
      for (final c in combined) {
        final shifted = c.copyWith(startTime: flow);
        reflowed.add(shifted);
        flow += shifted.trimmedDuration;
      }

      notifier.updateProject(latest.copyWith(videoTracks: reflowed));
      ref.read(playbackProvider.notifier).setDuration(flow);
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Removed silence! Split into ${newClips.length} speech clips.',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  Future<void> _runDetectSounds() async {
    if (_aiBusy) return;
    final proj = ref.read(reelTimelineProvider.notifier).project;
    if (proj == null || proj.videoTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first to detect sounds')),
      );
      return;
    }

    final ready = await AiMediaService.instance
        .isModelReady(AiModelCategory.audioTagging);
    if (!mounted) return;
    if (!ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Download Sound Detection (CED Tiny) in Settings → AI Models',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: _openAiSettings,
          ),
        ),
      );
      return;
    }

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Analyzing sounds...';
    });

    try {
      final res = await AiMediaService.instance.detectSoundEvents(
        videoPath: proj.videoTracks.first.sourcePath,
      );
      if (!mounted) return;

      if (!res.success || res.data == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res.error ?? 'Sound detection failed'),
            backgroundColor: _kDanger,
          ),
        );
        return;
      }

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _kSurfaceElevated,
          title: const Text(
            'Detected Sounds',
            style: TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in res.data!)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.name,
                          style: const TextStyle(color: Colors.white70),
                        ),
                      ),
                      Text(
                        '${(e.probability * 100).round()}%',
                        style: const TextStyle(
                          color: _kAccent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  /// Resolves a usable local TTS model without depending on TtsController state.
  ///
  /// The controller is only initialised by the ePUB audiobook feature, so a
  /// model imported/downloaded from the Models screen is otherwise invisible
  /// to the reel editor. We read the model repository directly and fall back
  /// to scanning local folders for real sherpa-onnx TTS files in case an
  /// imported archive was misclassified as STT.
  Future<({String path, String name})?> _resolveTtsModel() async {
    await ref.read(modelServiceInitProvider.future);
    final service = ref.read(modelDownloadServiceProvider);

    Future<bool> dirExists(String path) async {
      if (path.isEmpty) return false;
      try {
        return await Directory(path).exists();
      } catch (_) {
        return false;
      }
    }

    String? path;
    String? name;

    // 1. Model explicitly activated for TTS in the Models screen.
    try {
      final active = await service.getActiveModelForType(SherpaModelType.tts);
      if (active != null && await dirExists(active.localPath)) {
        path = active.localPath;
        name = active.name;
      }
    } catch (_) {
      // Repository may be empty/corrupt; fall through to other candidates.
    }

    // 2. Model already loaded by another feature (e.g. ePUB audiobook).
    final controllerPath = TtsController.instance.currentModelPath;
    if (path == null &&
        controllerPath != null &&
        await dirExists(controllerPath)) {
      path = controllerPath;
      name = TtsController.instance.currentModelName;
    }

    if (path == null) {
      List<DownloadedModel> models = const [];
      try {
        models = await service.getAllModels();
      } catch (_) {
        // Fall through with no repository entries.
      }
      final usable = models.where((m) => m.isDownloaded || m.isLocal).toList();

      // 3. Any downloaded TTS-typed model.
      for (final model in usable) {
        if (model.modelType != SherpaModelType.tts) continue;
        if (await dirExists(model.localPath)) {
          path = model.localPath;
          name = model.name;
          break;
        }
      }

      // 4. Any local folder that actually contains sherpa-onnx TTS files.
      if (path == null) {
        for (final model in usable) {
          if (!await dirExists(model.localPath)) continue;
          if (await _containsTtsFiles(model.localPath)) {
            path = model.localPath;
            name = model.name;
            break;
          }
        }
      }
    }

    if (path == null) return null;
    final resolvedName = name?.trim() ?? '';
    return (
      path: path,
      name: resolvedName.isEmpty ? 'Selected model' : resolvedName,
    );
  }

  Future<bool> _containsTtsFiles(String path) async {
    try {
      var hasOnnx = false;
      var hasTokens = false;
      await for (final entity in Directory(path).list(recursive: true)) {
        if (entity is! File) continue;
        final fileName = entity.path.split(Platform.pathSeparator).last.toLowerCase();
        if (fileName.endsWith('.onnx')) hasOnnx = true;
        if (fileName.contains('token') || fileName.endsWith('.txt')) {
          hasTokens = true;
        }
        if (hasOnnx && hasTokens) return true;
      }
    } catch (_) {
      // Unreadable folder is not a usable model.
    }
    return false;
  }

  Future<void> _runVoiceoverTts() async {
    if (_aiBusy) return;
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null || proj.videoTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Import a video first to add voiceover')),
      );
      return;
    }

    final model = await _resolveTtsModel();
    if (!mounted) return;
    if (model == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'No local TTS voice model found. Import/download one in Models.',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ModelsScreen()),
            ),
          ),
        ),
      );
      return;
    }
    final modelPath = model.path;

    final result = await showModalBottomSheet<({String text, double speed})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _kSurfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _VoiceoverDialog(modelName: model.name),
    );

    if (result == null || !mounted) return;

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Generating voiceover...';
    });

    try {
      final dir = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final outDir = Directory('${dir.path}/ai_voiceover');
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outPath =
          '${outDir.path}/vo_${DateTime.now().millisecondsSinceEpoch}.wav';

      final gen = await TtsService.instance.generateAudio(
        text: result.text,
        modelPath: modelPath,
        speed: result.speed,
        outputPath: outPath,
      );
      if (!mounted) return;

      final genPath = gen?.filePath;
      final genFileExists =
          genPath == null ? false : await File(genPath).exists();
      if (!mounted) return;
      if (gen == null || genPath == null || !genFileExists) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Voiceover generation failed'),
            backgroundColor: _kDanger,
          ),
        );
        return;
      }

      final latest = notifier.project ?? proj;
      final start = ref.read(reelTimelineProvider).currentPosition;
      final track = ReelAudioTrack(
        id: 'tts_${DateTime.now().microsecondsSinceEpoch}',
        sourcePath: genPath,
        startTime: start,
        trimEnd: gen.duration > Duration.zero
            ? gen.duration
            : const Duration(seconds: 5),
      );
      notifier.updateProject(
        latest.copyWith(audioTracks: [...latest.audioTracks, track]),
      );
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Voiceover added to timeline!'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Voiceover error: $e'),
          backgroundColor: _kDanger,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
  }

  Future<void> _runAiPrompt() async {
    if (_aiBusy) return;
    final prompt = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _kSurfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const _AiPromptSheet(),
    );

    if (prompt == null || prompt.isEmpty || !mounted) return;

    setState(() {
      _aiBusy = true;
      _aiStatus = 'Planning edits...';
    });

    AiEditPlan plan;
    try {
      plan = await AiEditPlannerService.instance.planFromPrompt(prompt);
    } finally {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }

    if (!mounted) return;
    if (plan.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            plan.note ?? 'No editing steps understood from that prompt.',
          ),
        ),
      );
      return;
    }

    final apply = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kSurfaceElevated,
        title: const Text(
          'Apply AI Edit Plan?',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Planner: ${plan.providerLabel}',
                style: const TextStyle(color: _kAccent, fontSize: 11),
              ),
              if (plan.note != null) ...[
                const SizedBox(height: 4),
                Text(
                  plan.note!,
                  style: const TextStyle(color: Colors.amber, fontSize: 11),
                ),
              ],
              const SizedBox(height: 8),
              for (int i = 0; i < plan.actions.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${i + 1}. ',
                        style: const TextStyle(
                          color: _kAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          plan.actions[i].summary,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Apply ${plan.actions.length}'),
          ),
        ],
      ),
    );

    if (apply != true || !mounted) return;
    await _executeAiPlan(plan);
  }

  ReelTextPreset _findTextPreset(String? id) {
    if (id != null) {
      for (final p in ReelTextPreset.all) {
        if (p.id == id) return p;
      }
    }
    return ReelTextPreset.all.first;
  }

  Future<void> _executeAiPlan(AiEditPlan plan) async {
    int applied = 0;
    final notifier = ref.read(reelTimelineProvider.notifier);

    for (int i = 0; i < plan.actions.length; i++) {
      if (!mounted) break;
      final action = plan.actions[i];
      try {
        switch (action.tool) {
          case AiEditTool.setCanvas:
            final pid = action.params['preset'] as String?;
            if (pid != null) {
              ref
                  .read(canvasProvider.notifier)
                  .setPreset(CanvasPreset.byId(pid));
              applied++;
            }
          case AiEditTool.setFilter:
            final fid = action.params['filterId'] as String?;
            if (fid != null) {
              setState(() => _selectedFilter = fid);
              final proj = notifier.project;
              if (proj != null) {
                notifier.updateProject(
                  proj.copyWith(
                    filterSettings: ReelFilterSettings(
                      filterId: fid == 'None' ? null : fid,
                      intensity: 1.0,
                    ),
                  ),
                );
              }
              applied++;
            }
          case AiEditTool.removeSilence:
            await _runRemoveSilence();
            applied++;
          case AiEditTool.removeNoise:
            await _runNoiseReduction();
            applied++;
          case AiEditTool.enhanceVoice:
            final proj = notifier.project;
            if (proj != null && proj.videoTracks.isNotEmpty) {
              setState(() {
                _aiBusy = true;
                _aiStatus = 'Enhancing voice...';
              });
              try {
                final dir = await getExternalStorageDirectory() ??
                    await getApplicationDocumentsDirectory();
                final outDir = Directory('${dir.path}/ai_audio');
                if (!await outDir.exists()) await outDir.create(recursive: true);
                final outPath =
                    '${outDir.path}/enh_${DateTime.now().millisecondsSinceEpoch}.m4a';
                final res = await AiMediaService.instance.enhanceVoiceAudio(
                  inputPath: proj.videoTracks.first.sourcePath,
                  outputM4aPath: outPath,
                );
                if (res.success && res.data != null && mounted) {
                  final latest = notifier.project ?? proj;
                  final track = ReelAudioTrack(
                    id: 'enh_${DateTime.now().microsecondsSinceEpoch}',
                    sourcePath: res.data!,
                    startTime: Duration.zero,
                    trimEnd: latest.computedDuration > Duration.zero
                        ? latest.computedDuration
                        : const Duration(seconds: 30),
                  );
                  final muted = [
                    for (int k = 0; k < latest.videoTracks.length; k++)
                      k == 0
                          ? latest.videoTracks[k].copyWith(mute: true)
                          : latest.videoTracks[k],
                  ];
                  notifier.updateProject(
                    latest.copyWith(
                      videoTracks: muted,
                      audioTracks: [...latest.audioTracks, track],
                    ),
                  );
                  applied++;
                }
              } finally {
                if (mounted) {
                  setState(() {
                    _aiBusy = false;
                    _aiStatus = null;
                  });
                }
              }
            }
          case AiEditTool.generateCaptions:
            await _runAutoCaptions();
            applied++;
          case AiEditTool.generateVoiceover:
            final text = (action.params['text'] as String?)?.trim() ?? '';
            final speed =
                ((action.params['speed'] as num?)?.toDouble() ?? 1.0)
                    .clamp(0.7, 1.5);
            final model = await _resolveTtsModel();
            final proj = notifier.project;
            if (text.isNotEmpty && model != null && proj != null) {
              setState(() {
                _aiBusy = true;
                _aiStatus = 'Generating voiceover...';
              });
              try {
                final dir = await getExternalStorageDirectory() ??
                    await getApplicationDocumentsDirectory();
                final outDir = Directory('${dir.path}/ai_voiceover');
                if (!await outDir.exists()) await outDir.create(recursive: true);
                final outPath =
                    '${outDir.path}/vo_${DateTime.now().millisecondsSinceEpoch}.wav';
                final gen = await TtsService.instance.generateAudio(
                  text: text,
                  modelPath: model.path,
                  speed: speed,
                  outputPath: outPath,
                );
                final genPath = gen?.filePath;
                if (gen != null &&
                    genPath != null &&
                    await File(genPath).exists()) {
                  final latest = notifier.project ?? proj;
                  notifier.updateProject(
                    latest.copyWith(
                      audioTracks: [
                        ...latest.audioTracks,
                        ReelAudioTrack(
                          id: 'tts_${DateTime.now().microsecondsSinceEpoch}',
                          sourcePath: genPath,
                          startTime:
                              ref.read(reelTimelineProvider).currentPosition,
                          trimEnd: gen.duration > Duration.zero
                              ? gen.duration
                              : const Duration(seconds: 5),
                        ),
                      ],
                    ),
                  );
                  applied++;
                }
              } finally {
                if (mounted) {
                  setState(() {
                    _aiBusy = false;
                    _aiStatus = null;
                  });
                }
              }
            }
          case AiEditTool.addText:
            final proj = notifier.project;
            final text = (action.params['text'] as String?)?.trim() ?? '';
            if (proj != null && text.isNotEmpty) {
              final preset = _findTextPreset(action.params['preset'] as String?);
              final startMs =
                  (((action.params['startSec'] as num?)?.toDouble() ?? 0) *
                          1000)
                      .round();
              final endMs =
                  (((action.params['endSec'] as num?)?.toDouble() ?? 5) * 1000)
                      .round();
              final maxZ = [
                0,
                for (final o in proj.overlayTracks) o.zIndex,
                for (final s in proj.stickerLayers) s.zIndex,
                for (final t in proj.textLayers) t.zIndex,
              ].reduce(math.max);
              notifier.updateProject(
                proj.copyWith(
                  textLayers: [
                    ...proj.textLayers,
                    ReelTextLayer(
                      id: 'aitxt_${DateTime.now().microsecondsSinceEpoch}',
                      text: text,
                      startTime: Duration(milliseconds: startMs),
                      endTime: Duration(
                        milliseconds: endMs > startMs ? endMs : startMs + 5000,
                      ),
                      x: ((action.params['x'] as num?)?.toDouble() ?? 0.5)
                          .clamp(0.1, 0.9),
                      y: ((action.params['y'] as num?)?.toDouble() ?? 0.5)
                          .clamp(0.1, 0.9),
                      fontSize: preset.fontSize,
                      fontFamily: preset.fontFamily,
                      color: preset.color,
                      bgColor: preset.bgColor,
                      bold: preset.bold,
                      italic: preset.italic,
                      letterSpacing: preset.letterSpacing,
                      zIndex: maxZ + 1,
                    ),
                  ],
                ),
              );
              applied++;
            }
          case AiEditTool.setSpeed:
            final proj = notifier.project;
            final speed = (action.params['speed'] as num?)?.toDouble();
            if (proj != null && proj.videoTracks.isNotEmpty && speed != null) {
              final targetId = ref.read(selectionProvider).id ??
                  proj.videoTracks.first.id;
              notifier.updateSpeed(targetId, speed);
              applied++;
            }
          case AiEditTool.trimClip:
            final proj = notifier.project;
            final start = (action.params['startSec'] as num?)?.toDouble();
            final end = (action.params['endSec'] as num?)?.toDouble();
            if (proj != null &&
                proj.videoTracks.isNotEmpty &&
                start != null &&
                end != null) {
              final clip = proj.videoTracks.first;
              notifier.updateTrim(
                clip.id,
                Duration(milliseconds: (start * 1000).round()),
                Duration(milliseconds: (end * 1000).round()),
              );
              applied++;
            }
          case AiEditTool.splitAt:
            final at = (action.params['atSec'] as num?)?.toDouble();
            if (at != null && at > 0) {
              notifier.setPosition(
                Duration(milliseconds: (at * 1000).round()),
              );
              notifier.splitAtPlayhead();
              applied++;
            }
          case AiEditTool.muteOriginal:
            final proj = notifier.project;
            final mute = (action.params['mute'] as bool?) ?? true;
            if (proj != null && proj.videoTracks.isNotEmpty) {
              notifier.updateMute(proj.videoTracks.first.id, mute);
              applied++;
            }
          case AiEditTool.detectSounds:
            await _runDetectSounds();
            applied++;
          case AiEditTool.exportVideo:
            // Notify user rather than auto-launching heavy encode unexpectedly.
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Plan ready! Tap Export in the top bar when ready.'),
                ),
              );
            }
        }
      } catch (e) {
        debugPrint('AI plan step failed (${action.tool}): $e');
      }
    }

    if (mounted) {
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Applied $applied/${plan.actions.length} AI steps'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _aiP() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PanelHeader(title: 'AI Tools', onClose: () => _tap(_tool)),
          const SizedBox(height: 10),
          if (_aiBusy)
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _kAccent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _aiStatus ?? 'Processing...',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
              ],
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _ActionPill(
                    icon: Icons.auto_awesome_rounded,
                    label: 'AI Prompt',
                    onTap: _runAiPrompt,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.record_voice_over_rounded,
                    label: 'Voiceover',
                    onTap: _runVoiceoverTts,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.content_cut_rounded,
                    label: 'Remove Silence',
                    onTap: _runRemoveSilence,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.closed_caption_rounded,
                    label: 'Auto-Captions',
                    onTap: _runAutoCaptions,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.graphic_eq_rounded,
                    label: 'Noise Reduction',
                    onTap: _runNoiseReduction,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.hearing_rounded,
                    label: 'Detect Sounds',
                    onTap: _runDetectSounds,
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.auto_fix_high_rounded,
                    label: 'BG Removal',
                    onTap: () => _handleVisionFeature(
                      AiModelCategory.bgRemoval,
                      'Background Removal',
                    ),
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.hd_rounded,
                    label: 'Upscale 2×',
                    onTap: () => _handleVisionFeature(
                      AiModelCategory.upscaling,
                      'Upscaling',
                    ),
                  ),
                  const SizedBox(width: 8),
                  _ActionPill(
                    icon: Icons.download_rounded,
                    label: 'Models',
                    onTap: _openAiSettings,
                  ),
                ],
              ),
            ),
        ],
      );
}

// ═══════ TOP BAR ═══════
class _TopBar extends ConsumerWidget {
  final EditorMode mode;
  final VoidCallback onBack, onUndo, onRedo, onProjects, onImport;
  const _TopBar({
    required this.mode,
    required this.onBack,
    required this.onUndo,
    required this.onRedo,
    required this.onProjects,
    required this.onImport,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final h = ref.watch(historyProvider);
    final canvas = ref.watch(canvasProvider);
    final exportState = ref.watch(reelExportProvider);
    final ratioLabel = switch (canvas.config.preset) {
      CanvasPreset.reel916 => '9:16',
      CanvasPreset.landscape169 => '16:9',
      CanvasPreset.square11 => '1:1',
      CanvasPreset.portrait45 => '4:5',
      _ => '9:16',
    };
    // On narrow phones the full top bar (ratio chip + five icon buttons +
    // labelled export button) is wider than the viewport, so drop the chip
    // and the export label there instead of overflowing md:94-140.
    final compact = MediaQuery.sizeOf(context).width < 380;

    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        color: _kBg,
        border: Border(bottom: BorderSide(color: _kBorder)),
      ),
      child: Row(
        children: [
          _IconBtn(
            icon: Icons.close_rounded,
            tooltip: 'Close',
            onTap: onBack,
          ),
          const SizedBox(width: 4),
          if (!compact)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: _kSurfaceElevated,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _kBorder),
              ),
              child: Text(
                ratioLabel,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                ),
              ),
            ),
          const Spacer(),
          _IconBtn(
            icon: Icons.undo_rounded,
            enabled: h.canUndo,
            onTap: onUndo,
          ),
          const SizedBox(width: 2),
          _IconBtn(
            icon: Icons.redo_rounded,
            enabled: h.canRedo,
            onTap: onRedo,
          ),
          const SizedBox(width: 6),
          _IconBtn(
            icon: Icons.folder_outlined,
            tooltip: 'Projects',
            onTap: onProjects,
          ),
          const SizedBox(width: 2),
          _IconBtn(
            icon: Icons.add_rounded,
            tooltip: 'Import video',
            onTap: onImport,
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () async {
              // While an export is active the same button becomes Stop: there
              // is no other place in the UI to cancel a long encode.
              if (exportState.isActive) {
                HapticFeedback.mediumImpact();
                ref.read(reelExportProvider.notifier).cancel();
                return;
              }
              final project =
                  ref.read(reelTimelineProvider.notifier).project;
              if (project == null || project.videoTracks.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Import a video first to export'),
                    duration: Duration(seconds: 2),
                  ),
                );
                return;
              }
              HapticFeedback.mediumImpact();
                    try {
                      // Two-pass export writes one temp MP4 per clip/join/overlay
                      // batch, so a fixed 50 MB check is not enough.
                      try {
                        final freeMb = await DiskSpacePlus().getFreeDiskSpace;
                        final passes = project.videoTracks.length +
                            project.overlayTracks.length +
                            project.stickerLayers.length +
                            project.textLayers.length +
                            2;
                        final neededMb = 100 +
                            (project.computedDuration.inSeconds * passes * 1.5)
                                .round();
                        if (freeMb != null && freeMb < neededMb) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Low storage (${freeMb.round()} MB free). Need about $neededMb MB for this export.',
                              ),
                              backgroundColor: _kDanger,
                            ),
                          );
                          return;
                        }
                      } catch (_) {}

                      final dir = await getExternalStorageDirectory() ??
                          await getApplicationDocumentsDirectory();
                      final exports = Directory('${dir.path}/exports');
                      if (!await exports.exists()) {
                        await exports.create(recursive: true);
                      }
                      final outPath =
                          '${exports.path}/reel_${DateTime.now().millisecondsSinceEpoch}.mp4';
                      final canvasConfig = ref.read(canvasProvider).config;
                      final result = await ref
                          .read(reelExportProvider.notifier)
                          .startExport(
                            project,
                            outPath,
                            canvasConfig: canvasConfig,
                            previewWidth: PreviewCanvas.lastCanvasWidth,
                          );
                      if (!context.mounted) return;
                      final errMsg = ref.read(reelExportProvider).error;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(result != null
                              ? 'Saved to $result'
                              : (errMsg == 'Cancelled'
                                  ? 'Export cancelled'
                                  : (errMsg != null && errMsg.isNotEmpty
                                      ? 'Export failed: ${errMsg.length > 180 ? errMsg.substring(errMsg.length - 180) : errMsg}'
                                      : 'Export failed or was cancelled'))),
                          duration: const Duration(seconds: 4),
                        ),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Export error: $e')),
                      );
                    }
                  },
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14, vertical: 7),
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [_kAccent, _kAccent2]),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: _kAccent.withValues(alpha: 0.35),
                    blurRadius: 10,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!compact || exportState.isActive)
                    Text(
                      exportState.isActive
                          ? '${(exportState.progress * 100).round()}%'
                          : 'Export',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                    ),
                  if (!compact || exportState.isActive) SizedBox(width: 4),
                  Icon(
                      exportState.isActive
                          ? Icons.stop_rounded
                          : Icons.arrow_upward_rounded,
                      size: 14,
                      color: Colors.white),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _IconBtn extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final String? tooltip;
  final VoidCallback onTap;
  const _IconBtn({
    required this.icon,
    this.enabled = true,
    this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final btn = InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 34,
        height: 34,
        child: Icon(
          icon,
          size: 20,
          color: enabled ? Colors.white : Colors.white24,
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

// ═══════ PLAYBACK TRANSPORT BAR ═══════
class _PlaybackBar extends ConsumerWidget {
  final PreviewEngine engine;
  const _PlaybackBar({required this.engine});

  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    final ms = ((d.inMilliseconds % 1000) ~/ 100).toString();
    return '$m:$s.$ms';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pb = ref.watch(playbackProvider);
    final dur = engine.duration;

    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: RichText(
                text: TextSpan(
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  children: [
                    TextSpan(
                      text: _fmt(pb.position),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextSpan(
                      text: ' / ${_fmt(dur)}',
                      style: const TextStyle(color: Colors.white38),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Spacer(),
          _IconBtn(
            icon: Icons.skip_previous_rounded,
            onTap: () {
              ref.read(playbackProvider.notifier).seekTo(Duration.zero);
              engine.seekPosition(Duration.zero);
            },
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () async {
              if (!engine.isInitialized) return;
              if (pb.isPlaying) {
                await engine.pause();
              } else {
                await engine.play();
              }
              ref.read(playbackProvider.notifier).setPlaying(!pb.isPlaying);
              HapticFeedback.lightImpact();
            },
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.white.withValues(alpha: 0.2),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Icon(
                pb.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: _kBg,
                size: 24,
              ),
            ),
          ),
          const SizedBox(width: 6),
          _IconBtn(
            icon: pb.isMuted
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
            onTap: () {
              ref.read(playbackProvider.notifier).toggleMute();
              // Read the NEW state — the old closure value would invert the
              // switch and clobber any non-default volume with 1.0.
              final isMuted = ref.read(playbackProvider).isMuted;
              engine.setMute(isMuted);
            },
          ),
        ],
      ),
    );
  }
}

// ═══════ EXPORT PROGRESS PILL ═══════
class _ExportProgressPill extends ConsumerWidget {
  const _ExportProgressPill();

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final e = ref.watch(reelExportProvider);
    if (!e.isActive) return const SizedBox.shrink();
    final details = <String>[
      if (e.total > Duration.zero) '${_fmt(e.processed)} / ${_fmt(e.total)}',
      if (e.eta != null) 'ETA ${_fmt(e.eta!)}',
      if (e.speed > 0) '${e.speed.toStringAsFixed(1)}x',
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: _kSurface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kBorder),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              value: e.progress.clamp(0.0, 1.0).toDouble(),
              strokeWidth: 2,
              color: _kAccent,
              backgroundColor: Colors.white12,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${e.message ?? 'Exporting'}'
              '${details.isEmpty ? '' : ' · ${details.join(' · ')}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 10.5),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════ STUDIO TIMELINE DOCK ═══════
class _TimelineDock extends ConsumerWidget {
  final PreviewEngine engine;
  final VoidCallback onAddClip;
  const _TimelineDock({required this.engine, required this.onAddClip});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tl = ref.watch(reelTimelineProvider);
    final proj = ref.read(reelTimelineProvider.notifier).project;

    if (proj == null || proj.videoTracks.isEmpty) {
      return Container(
        height: 68,
        margin: const EdgeInsets.fromLTRB(12, 2, 12, 8),
        decoration: BoxDecoration(
          color: _kSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _kBorder),
        ),
        child: Center(
          child: TextButton.icon(
            onPressed: onAddClip,
            icon: const Icon(Icons.add_rounded, size: 18, color: _kAccent),
            label: const Text(
              'Add video clip to timeline',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
        ),
      );
    }

    final total = proj.computedDuration;
    final pos = tl.currentPosition;
    final frac = total.inMilliseconds > 0
        ? (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    void scrub(double dx, double width) {
      if (width <= 0 || total.inMilliseconds <= 0) return;
      final f = (dx / width).clamp(0.0, 1.0);
      final target = Duration(milliseconds: (f * total.inMilliseconds).round());
      ref.read(reelTimelineProvider.notifier).setPosition(target);
      final hit = proj.videoTracks
          .where((c) => target >= c.startTime && target <= c.startTime + c.trimmedDuration)
          .firstOrNull;
      if (hit != null) {
        ref.read(reelTimelineProvider.notifier).select(hit.id);
      }
      ref.read(playbackProvider.notifier).seekTo(target);
      engine.seekPosition(target);
    }

    return Container(
      height: 82,
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 8),
      decoration: BoxDecoration(
        color: _kSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 5, 10, 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${proj.videoTracks.length} ${proj.videoTracks.length == 1 ? 'clip' : 'clips'}',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  '${total.inMinutes}:${(total.inSeconds % 60).toString().padLeft(2, '0')}',
                  style: const TextStyle(
                    color: Colors.white38,
                    fontSize: 10,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
              child: LayoutBuilder(
                builder: (ctx, c) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => scrub(d.localPosition.dx, c.maxWidth),
                  onHorizontalDragUpdate: (d) =>
                      scrub(d.localPosition.dx, c.maxWidth),
                  child: CustomPaint(
                    size: Size(c.maxWidth, c.maxHeight),
                    painter: _StudioTimelinePainter(
                      tracks: proj.videoTracks,
                      total: total,
                      frac: frac,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StudioTimelinePainter extends CustomPainter {
  final List tracks;
  final Duration total;
  final double frac;
  _StudioTimelinePainter({
    required this.tracks,
    required this.total,
    required this.frac,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Ruler ticks
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 1;
    const tickCount = 24;
    for (int i = 0; i <= tickCount; i++) {
      final tx = (i / tickCount) * size.width;
      final th = i % 4 == 0 ? 7.0 : 4.0;
      canvas.drawLine(Offset(tx, 0), Offset(tx, th), tickPaint);
    }

    final trackTop = 12.0;
    final trackH = (size.height - trackTop).clamp(18.0, 48.0);
    final colors = [
      const Color(0xFF3B82F6),
      const Color(0xFF8B5CF6),
      const Color(0xFF10B981),
      const Color(0xFFF59E0B),
    ];

    final maxMs = math.max(1, total.inMilliseconds);
    for (int i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      final sf = (t.startTime.inMilliseconds / maxMs).clamp(0.0, 1.0);
      final df = (t.trimmedDuration.inMilliseconds / maxMs).clamp(0.02, 1.0);
      final left = sf * size.width;
      final w = (df * size.width).clamp(6.0, size.width - left);
      final rect = Rect.fromLTWH(left, trackTop, w - 2, trackH);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(6));
      final color = colors[i % colors.length];

      canvas.drawRRect(rr, Paint()..color = color.withValues(alpha: 0.35));
      canvas.drawRRect(
        rr,
        Paint()
          ..color = color.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );

      // Trim handle bars
      final handlePaint = Paint()..color = Colors.white.withValues(alpha: 0.75);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left + 2, trackTop + 6, 2.5, trackH - 12),
          const Radius.circular(2),
        ),
        handlePaint,
      );
      if (w > 14) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(left + w - 6.5, trackTop + 6, 2.5, trackH - 12),
            const Radius.circular(2),
          ),
          handlePaint,
        );
      }
    }

    // Playhead needle
    final px = (frac * size.width).clamp(0.0, size.width);
    canvas.drawLine(
      Offset(px, 0),
      Offset(px, size.height),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(px, 4), width: 10, height: 8),
        const Radius.circular(2),
      ),
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _StudioTimelinePainter o) =>
      o.frac != frac || o.tracks.length != tracks.length;
}

// ═══════ BOTTOM CAPCUT-STYLE ICON DOCK ═══════
class _BottomToolDock extends StatelessWidget {
  final _Tool active;
  final ValueChanged<_Tool> onTap;
  const _BottomToolDock({required this.active, required this.onTap});

  static const _items = [
    (_Tool.trim, Icons.content_cut_rounded, 'Edit'),
    (_Tool.text, Icons.title_rounded, 'Text'),
    (_Tool.assets, Icons.perm_media_outlined, 'Assets'),
    (_Tool.filter, Icons.palette_outlined, 'Filter'),
    (_Tool.speed, Icons.speed_rounded, 'Speed'),
    (_Tool.canvas, Icons.crop_rounded, 'Canvas'),
    (_Tool.layers, Icons.layers_rounded, 'Layers'),
    (_Tool.transition, Icons.animation_rounded, 'Trans.'),
    (_Tool.ai, Icons.auto_awesome_rounded, 'AI'),
    (_Tool.tracks, Icons.timeline_rounded, 'Tracks'),
    (_Tool.properties, Icons.tune_rounded, 'Props'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      decoration: const BoxDecoration(
        color: _kSurface,
        border: Border(top: BorderSide(color: _kBorder)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: _items.map((item) {
            final (tool, icon, label) = item;
            final selected = active == tool;
            return SizedBox(
              width: 52,
              child: InkWell(
                onTap: () => onTap(tool),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? _kAccent.withValues(alpha: 0.22)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        icon,
                        size: 17,
                        color: selected ? _kAccent : Colors.white70,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? _kAccent : Colors.white54,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

// ═══════ SHARED PANEL WIDGETS ═══════
class _PanelHeader extends StatelessWidget {
  final String title;
  final VoidCallback onClose;
  const _PanelHeader({required this.title, required this.onClose});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [_kAccent, _kAccent2]),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
              ),
            ),
          ),
          GestureDetector(
            onTap: onClose,
            child: const Icon(
              Icons.keyboard_arrow_down_rounded,
              color: Colors.white54,
              size: 22,
            ),
          ),
        ],
      );
}

class _ActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final VoidCallback onTap;
  const _ActionPill({
    required this.icon,
    required this.label,
    this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = color ?? Colors.white;
    return Material(
      color: _kSurfaceElevated,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: color != null
                  ? c.withValues(alpha: 0.35)
                  : _kBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: c),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: c,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpeedSlider extends StatefulWidget {
  final ValueChanged<double> onChanged;
  const _SpeedSlider({required this.onChanged});

  @override
  State<_SpeedSlider> createState() => _SpeedSliderState();
}

class _SpeedSliderState extends State<_SpeedSlider> {
  double _v = 1.0;
  static const _presets = [0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0];

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                '${_v.toStringAsFixed(2)}x',
                style: const TextStyle(
                  color: _kAccent,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                ),
              ),
              const Spacer(),
              Text(
                _v < 1.0
                    ? 'Slow-Mo'
                    : _v > 1.0
                        ? 'Fast'
                        : 'Normal',
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              activeTrackColor: _kAccent,
              inactiveTrackColor: Colors.white12,
              thumbColor: Colors.white,
            ),
            child: Slider(
              value: _v,
              min: 0.25,
              max: 4.0,
              onChanged: (v) => setState(() {
                _v = NumericGuard.sanitizeSpeed(v);
                widget.onChanged(_v);
              }),
            ),
          ),
          Wrap(
            spacing: 6,
            children: _presets.map((e) {
              final s = (_v - e).abs() < 0.01;
              return GestureDetector(
                onTap: () => setState(() {
                  _v = e;
                  widget.onChanged(e);
                }),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: s ? _kAccent.withValues(alpha: 0.24) : _kSurfaceElevated,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: s ? _kAccent : _kBorder,
                    ),
                  ),
                  child: Text(
                    '${e}x',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: s ? FontWeight.w600 : FontWeight.w400,
                      color: s ? _kAccent : Colors.white54,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      );
}

// ═══════ EMPTY STUDIO STATE ═══════
class _EmptyStudio extends StatelessWidget {
  final VoidCallback onImport;
  const _EmptyStudio({required this.onImport});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          colors: [Color(0xFF1A1E30), _kBg],
          radius: 0.9,
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      _kAccent.withValues(alpha: 0.25),
                      _kAccent2.withValues(alpha: 0.25),
                    ],
                  ),
                  shape: BoxShape.circle,
                  border: Border.all(color: _kAccent.withValues(alpha: 0.45)),
                ),
                child: const Icon(
                  Icons.movie_creation_outlined,
                  size: 28,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Create Your Reel',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Import a video to trim, add text, filters & speed effects',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white38, fontSize: 11.5),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: onImport,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                  decoration: BoxDecoration(
                    gradient:
                        const LinearGradient(colors: [_kAccent, _kAccent2]),
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: _kAccent.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add_rounded, size: 18, color: Colors.white),
                      SizedBox(width: 6),
                      Text(
                        'New Project',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceoverDialog extends StatefulWidget {
  final String modelName;
  const _VoiceoverDialog({required this.modelName});

  @override
  State<_VoiceoverDialog> createState() => _VoiceoverDialogState();
}

class _VoiceoverDialogState extends State<_VoiceoverDialog> {
  final TextEditingController _ctrl = TextEditingController();
  double _speed = 1.0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 14 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 3.5,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'AI Voiceover (TTS)',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Voice: ${widget.modelName}',
              style: const TextStyle(color: _kAccent, fontSize: 11.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctrl,
              maxLines: 3,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: const InputDecoration(
                hintText: 'Type your voiceover script...',
                hintStyle: TextStyle(color: Colors.white38),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'Speed ${_speed.toStringAsFixed(1)}×',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                Expanded(
                  child: Slider(
                    value: _speed,
                    min: 0.7,
                    max: 1.5,
                    divisions: 8,
                    onChanged: (v) => setState(() => _speed = v),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final text = _ctrl.text.trim();
                    if (text.isEmpty) return;
                    Navigator.pop(context, (text: text, speed: _speed));
                  },
                  child: const Text('Generate'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AiPromptSheet extends StatefulWidget {
  const _AiPromptSheet();

  @override
  State<_AiPromptSheet> createState() => _AiPromptSheetState();
}

class _AiPromptSheetState extends State<_AiPromptSheet> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 14 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 3.5,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'AI Edit Prompt',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            const Text(
              'Describe your edit in English, Hindi, or Hinglish.',
              style: TextStyle(color: Colors.white54, fontSize: 11.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctrl,
              maxLines: 3,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: const InputDecoration(
                hintText:
                    'e.g. Silence hata do, warm filter, captions highlight style, 9:16',
                hintStyle: TextStyle(color: Colors.white30, fontSize: 12),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final ex in const [
                  'Remove silence, warm filter, 9:16',
                  'Noise clean, enhance voice, captions',
                  'Speed 1.5x, add text "Subscribe!" at top',
                ])
                  ActionChip(
                    label: Text(ex, style: const TextStyle(fontSize: 9.5)),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _ctrl.text = ex,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: () {
                    final t = _ctrl.text.trim();
                    if (t.isEmpty) return;
                    Navigator.pop(context, t);
                  },
                  icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                  label: const Text('Plan'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
