import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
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
import 'preview/preview_canvas.dart';
import 'sheets/text_sheet.dart';
import 'sheets/image_sheet.dart';
import 'sheets/clip_edit_sheet.dart';
import 'panels/properties_panel.dart';
import 'canvas/canvas_editor.dart';
import 'timeline/timeline_editor.dart';

enum EditorMode { reel, video }

enum _Tool {
  none,
  trim,
  text,
  sticker,
  audio,
  filter,
  speed,
  canvas,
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
    with SingleTickerProviderStateMixin {
  late final PreviewEngine _engine;
  late final AnimationController _panelCtrl;
  late final Animation<double> _panelAnim;
  _Tool _tool = _Tool.none;
  bool _loaded = false;
  bool _loading = false;
  String _selectedFilter = 'None';

  @override
  void initState() {
    super.initState();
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
          content: Text('Failed to load video: $e'),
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
        added.add(
          ReelAudioTrack(
            id: '${DateTime.now().microsecondsSinceEpoch}_${added.length}',
            sourcePath: path,
            startTime: ref.read(reelTimelineProvider).currentPosition,
            trimEnd: defaultEnd,
          ),
        );
      }
      if (added.isEmpty) return;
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

  void _removeAudioTrack(String id) {
    final notifier = ref.read(reelTimelineProvider.notifier);
    final proj = notifier.project;
    if (proj == null) return;
    notifier.updateProject(
      proj.copyWith(
        audioTracks: proj.audioTracks.where((a) => a.id != id).toList(),
      ),
    );
    HapticFeedback.selectionClick();
  }

  @override
  void dispose() {
    // Detach every callback that can outlive this widget. Otherwise a late
    // player tick or provider edit can call ref.read on a disposed ref.
    _engine.onPositionChanged = null;
    try {
      ref.read(reelTimelineProvider.notifier).onProjectChanged = null;
      ref.read(overlayProvider.notifier).onChanged = null;
      ref.read(audioProvider.notifier).onChanged = null;
    } catch (_) {}
    _engine.dispose();
    _panelCtrl.dispose();
    super.dispose();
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

  Widget _portrait() => Column(
        children: [
          _TopBar(
            mode: widget.mode,
            onBack: () => Navigator.maybePop(context),
            onUndo: _undo,
            onRedo: _redo,
            onImport: _pickVideo,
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
                  onImport: _pickVideo,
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
        _Tool.canvas || _Tool.tracks || _Tool.properties => const BoxConstraints(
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
          _Tool.sticker => _stickerP(),
          _Tool.audio => _audioP(),
          _Tool.filter => _filterP(),
          _Tool.speed => _speedP(),
          // Previously-unwired modules are now reachable from the tool dock.
          _Tool.canvas => CanvasEditor(engine: _engine),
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

  static const List<String> _bundledStickers = [
    // Reactions & Vibes
    'assets/stickers/fire.png',
    'assets/stickers/sparkles.png',
    'assets/stickers/star.png',
    'assets/stickers/lightning.png',
    'assets/stickers/hundred.png',
    'assets/stickers/check.png',
    'assets/stickers/party.png',
    'assets/stickers/confetti.png',
    'assets/stickers/rocket.png',
    'assets/stickers/crown.png',
    'assets/stickers/trophy.png',
    'assets/stickers/gem.png',
    'assets/stickers/gift.png',
    // Emojis & Faces
    'assets/stickers/smile.png',
    'assets/stickers/laugh.png',
    'assets/stickers/love_eyes.png',
    'assets/stickers/star_struck.png',
    'assets/stickers/cool.png',
    'assets/stickers/wink.png',
    'assets/stickers/kiss.png',
    'assets/stickers/halo.png',
    'assets/stickers/mind_blown.png',
    'assets/stickers/thinking.png',
    'assets/stickers/shush.png',
    'assets/stickers/shocked.png',
    'assets/stickers/cry.png',
    // Hearts & Hands
    'assets/stickers/heart.png',
    'assets/stickers/sparkling_heart.png',
    'assets/stickers/two_hearts.png',
    'assets/stickers/broken_heart.png',
    'assets/stickers/clap.png',
    'assets/stickers/thumbs_up.png',
    'assets/stickers/folded_hands.png',
    'assets/stickers/flex.png',
    'assets/stickers/wave.png',
    'assets/stickers/eyes.png',
    // Lifestyle & Media
    'assets/stickers/music.png',
    'assets/stickers/headphones.png',
    'assets/stickers/camera.png',
    'assets/stickers/rainbow.png',
    'assets/stickers/coffee.png',
  ];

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
    final layer = ReelStickerLayer(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      asset: assetPath,
      startTime: pos,
      endTime: end > pos ? end : pos + const Duration(seconds: 2),
      zIndex: proj.stickerLayers.length + 1,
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

  Widget _stickerP() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PanelHeader(title: 'Stickers & Images', onClose: () => _tap(_tool)),
          const SizedBox(height: 10),
          Row(
            children: [
              _ActionPill(
                icon: Icons.add_photo_alternate_rounded,
                label: 'Add Image',
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    backgroundColor: _kSurfaceElevated,
                    shape: const RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(18)),
                    ),
                    builder: (_) => const ReelImageSheet(),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 58,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _bundledStickers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final asset = _bundledStickers[i];
                return GestureDetector(
                  onTap: () => _addSticker(asset),
                  child: Container(
                    width: 54,
                    height: 54,
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: _kSurfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _kBorder),
                    ),
                    child: Image.asset(
                      asset,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Icon(
                        Icons.sticky_note_2_outlined,
                        color: Colors.white38,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );

  Widget _audioP() {
    ref.watch(reelTimelineProvider);
    final tracks = ref.read(reelTimelineProvider.notifier).project?.audioTracks ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PanelHeader(
          title: tracks.isEmpty ? 'Audio' : 'Audio (${tracks.length})',
          onClose: () => _tap(_tool),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _ActionPill(
                icon: Icons.library_music_rounded,
                label: 'Add Audio',
                onTap: _importAudio,
              ),
              for (final a in tracks) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: _kSurfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: _kAccent.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.audiotrack_rounded, size: 14, color: _kAccent),
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 110),
                        child: Text(
                          a.sourcePath.split(RegExp(r'[/\\]')).last,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => _removeAudioTrack(a.id),
                        child: const Icon(Icons.close_rounded, size: 14, color: Colors.white54),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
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
}

// ═══════ TOP BAR ═══════
class _TopBar extends ConsumerWidget {
  final EditorMode mode;
  final VoidCallback onBack, onUndo, onRedo, onImport;
  const _TopBar({
    required this.mode,
    required this.onBack,
    required this.onUndo,
    required this.onRedo,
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
            icon: Icons.add_rounded,
            tooltip: 'Import video',
            onTap: onImport,
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: exportState.isExporting
                ? null
                : () async {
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
                      final dir = await getExternalStorageDirectory();
                      if (dir == null) throw Exception('Storage unavailable');
                      final exports = Directory('${dir.path}/exports');
                      if (!await exports.exists()) {
                        await exports.create(recursive: true);
                      }
                      final outPath =
                          '${exports.path}/reel_${DateTime.now().millisecondsSinceEpoch}.mp4';
                      final result = await ref
                          .read(reelExportProvider.notifier)
                          .startExport(project, outPath);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(result != null
                              ? 'Saved to $result'
                              : 'Export failed or was cancelled'),
                          duration: const Duration(seconds: 3),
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
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
                  Text(
                    exportState.isExporting
                        ? '${(exportState.progress * 100).round()}%'
                        : 'Export',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                    ),
                  ),
                  SizedBox(width: 4),
                  Icon(Icons.arrow_upward_rounded,
                      size: 14, color: Colors.white),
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
          RichText(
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
          const Spacer(),
          const SizedBox(width: 48),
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
    (_Tool.sticker, Icons.sticky_note_2_outlined, 'Sticker'),
    (_Tool.audio, Icons.music_note_rounded, 'Audio'),
    (_Tool.filter, Icons.auto_awesome_rounded, 'Filter'),
    (_Tool.speed, Icons.speed_rounded, 'Speed'),
    (_Tool.canvas, Icons.crop_rounded, 'Canvas'),
    (_Tool.tracks, Icons.timeline_rounded, 'Tracks'),
    (_Tool.properties, Icons.tune_rounded, 'Props'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 62,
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
              width: 64,
              child: InkWell(
              onTap: () => onTap(tool),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: selected
                          ? _kAccent.withValues(alpha: 0.22)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: selected ? _kAccent : Colors.white70,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 10,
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
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
          const Spacer(),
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
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 78,
                height: 78,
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
                  size: 34,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Create Your Reel',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Import a video to trim, add text, filters & speed effects',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
              const SizedBox(height: 22),
              GestureDetector(
                onTap: onImport,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 26, vertical: 12),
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
