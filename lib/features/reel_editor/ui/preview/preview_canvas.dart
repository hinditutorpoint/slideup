import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';
import '../../providers/canvas_provider.dart';
import '../../providers/timeline_provider.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/selection_provider.dart';
import '../../models/reel_project.dart';
import '../../engine/preview_engine.dart';

/// Preview canvas — constrained, no hardcoded dims, zero overflow.
class PreviewCanvas extends ConsumerStatefulWidget {
  final PreviewEngine engine;
  final bool enableInteraction;

  /// Actual logical width of the last rendered preview canvas so FFmpeg
  /// export can scale text/stickers identically to what the user sees.
  static double lastCanvasWidth = 340.0;

  /// One-shot trigger fired when a transition preset is selected so the canvas
  /// previews the animation immediately even if the playhead is past startTime.
  static final ValueNotifier<({String targetId, int nonce})?>
      transitionPreviewTrigger = ValueNotifier(null);
  static int _previewNonce = 0;

  static void triggerTransitionPreview(String targetId) {
    transitionPreviewTrigger.value = (
      targetId: targetId,
      nonce: ++_previewNonce,
    );
  }

  const PreviewCanvas({super.key, required this.engine, this.enableInteraction = true});

  @override
  ConsumerState<PreviewCanvas> createState() => _PreviewCanvasState();
}

class _LayeredObject {
  final int z;
  final Widget widget;
  const _LayeredObject(this.z, this.widget);
}

class _PreviewCanvasState extends ConsumerState<PreviewCanvas>
    with SingleTickerProviderStateMixin {
  double _scale = 1.0;
  double _rotation = 0;
  final Offset _offset = Offset.zero;

  // Gesture baselines for object move/resize/rotate (one gesture active at a time).
  Offset _objectPos = const Offset(0.5, 0.5);
  Offset _gestureStartFocal = Offset.zero;
  double _objectScale = 1;
  double _objectRotation = 0;

  // Object currently showing 4-corner resize handles (toggled via double-tap).
  String? _resizeHandlesId;
  double _handleStartScale = 1;
  Offset _handleStartFocal = Offset.zero;

  // One-shot animation controller for instant transition preview on tap.
  late final AnimationController _transitionPreviewCtrl;
  String? _previewTargetId;

  @override
  void initState() {
    super.initState();
    _transitionPreviewCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    )
      ..addListener(() {
        if (mounted) setState(() {});
      })
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) {
          if (mounted && _previewTargetId != null) {
            setState(() => _previewTargetId = null);
          }
        }
      });
    PreviewCanvas.transitionPreviewTrigger.addListener(
      _onTransitionPreviewTrigger,
    );
    widget.engine.addListener(_onEngineChanged);
  }

  void _onTransitionPreviewTrigger() {
    final trig = PreviewCanvas.transitionPreviewTrigger.value;
    if (trig == null || !mounted) return;
    final project = ref.read(overlayProvider) ??
        ref.read(reelTimelineProvider.notifier).project;
    final tr = project?.transitions
        .where((e) => e.targetId == trig.targetId)
        .firstOrNull;
    if (tr == null || tr.type == 'none' || tr.duration <= Duration.zero) {
      _transitionPreviewCtrl.stop();
      setState(() => _previewTargetId = null);
      return;
    }
    _transitionPreviewCtrl.duration = Duration(
      milliseconds: tr.duration.inMilliseconds.clamp(200, 2000),
    );
    setState(() => _previewTargetId = trig.targetId);
    _transitionPreviewCtrl.forward(from: 0.0);
  }

  @override
  void didUpdateWidget(covariant PreviewCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine) {
      oldWidget.engine.removeListener(_onEngineChanged);
      widget.engine.addListener(_onEngineChanged);
    }
  }

  void _onEngineChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PreviewCanvas.transitionPreviewTrigger.removeListener(
      _onTransitionPreviewTrigger,
    );
    _transitionPreviewCtrl.dispose();
    widget.engine.removeListener(_onEngineChanged);
    super.dispose();
  }

  void _select(String id, ReelSelectionType type) {
    if (_resizeHandlesId != null && _resizeHandlesId != id) {
      setState(() => _resizeHandlesId = null);
    }
    HapticFeedback.selectionClick();
    ref.read(selectionProvider.notifier).select(id, type);
    ref.read(reelTimelineProvider.notifier).select(id);
  }

  void _toggleResizeHandles(String id, ReelSelectionType type) {
    HapticFeedback.mediumImpact();
    ref.read(selectionProvider.notifier).select(id, type);
    ref.read(reelTimelineProvider.notifier).select(id);
    setState(() {
      _resizeHandlesId = _resizeHandlesId == id ? null : id;
    });
  }

  Widget _cornerHandle({
    required Alignment alignment,
    required double dirX,
    required double dirY,
    required double x,
    required double y,
    required double scale,
    required double rotation,
    required void Function(double x, double y, double scale, double rotation)
        onTransform,
  }) {
    return Positioned.fill(
      child: Align(
        alignment: alignment,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) {
            _handleStartScale = scale;
            _handleStartFocal = d.globalPosition;
          },
          onPanUpdate: (d) {
            if (!mounted) return;
            final delta = d.globalPosition - _handleStartFocal;
            // Project drag along the corner's outward diagonal.
            final outward = (delta.dx * dirX + delta.dy * dirY) / 140.0;
            final newScale = (_handleStartScale + outward).clamp(0.2, 5.0);
            onTransform(x, y, newScale, rotation);
          },
          child: SizedBox(
            width: 24,
            height: 24,
            child: Center(
              child: Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.cyanAccent, width: 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black54, blurRadius: 3),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canvasState = ref.watch(canvasProvider);
    final tlState = ref.watch(reelTimelineProvider);
    final selection = ref.watch(selectionProvider);
    // Watch overlayProvider so every drag/resize/rotate/zIndex edit rebuilds
    // the canvas immediately (timeline.updateProject mirrors into it).
    final project = ref.watch(overlayProvider) ??
        ref.read(reelTimelineProvider.notifier).project;
    final preset = canvasState.config.preset;
    final ratio = canvasState.config.effectiveRatio;
    final pos = tlState.currentPosition;

    // Always build a fresh, mutable list before sorting. A cascade binds to
    // the whole conditional expression, so `..sort` on `const <...>[]` (the
    // no-project state when the editor first opens) throws
    // "Cannot modify an unmodifiable list".
    final visibleStickers = [
      for (final s in project?.stickerLayers ?? const <ReelStickerLayer>[])
        if (pos >= s.startTime && pos <= s.endTime) s,
    ]..sort((a, b) => a.zIndex.compareTo(b.zIndex));

    final visibleTexts = [
      for (final t in project?.textLayers ?? const <ReelTextLayer>[])
        if (pos >= t.startTime && pos <= t.endTime) t,
    ]..sort((a, b) => a.zIndex.compareTo(b.zIndex));

    // Image overlays added from the "Add Image" sheet were never rendered.
    final visibleOverlays = [
      for (final o in project?.overlayTracks ?? const <ReelOverlayTrack>[])
        if (pos >= o.startTime && pos <= o.endTime) o,
    ]..sort((a, b) => a.zIndex.compareTo(b.zIndex));

    final colorFilter = _colorFilterFor(project?.filterSettings.filterId);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        final safeW = maxW.isFinite ? maxW : 360.0;
        final safeH = maxH.isFinite ? maxH : 640.0;
        final size = preset.calcSize(safeW, safeH, customRatio: ratio);

        Widget videoLayer = _buildVideo();
        if (colorFilter != null) {
          videoLayer = ColorFiltered(colorFilter: colorFilter, child: videoLayer);
        }

        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: size.width, maxHeight: size.height),
            child: AspectRatio(
              aspectRatio: ratio,
              child: Container(
                color: Color(canvasState.config.backgroundColor),
                child: LayoutBuilder(
                  builder: (ctx, box) {
                    final cw = box.maxWidth.isFinite && box.maxWidth > 0
                        ? box.maxWidth
                        : size.width;
                    final ch = box.maxHeight.isFinite && box.maxHeight > 0
                        ? box.maxHeight
                        : size.height;
                    if (cw > 0) PreviewCanvas.lastCanvasWidth = cw;
                    final objects = <_LayeredObject>[];
                    if (project != null) {
                      for (final o in visibleOverlays) {
                        objects.add(_LayeredObject(
                          o.zIndex,
                          _applyObjectTransition(
                            child: _buildImageOverlay(o, cw, ch, selection),
                            project: project,
                            targetId: o.id,
                            startTime: o.startTime,
                            pos: pos,
                            cw: cw,
                            ch: ch,
                          ),
                        ));
                      }
                      for (final s in visibleStickers) {
                        objects.add(_LayeredObject(
                          s.zIndex,
                          _applyObjectTransition(
                            child: _buildStickerOverlay(s, cw, ch, selection),
                            project: project,
                            targetId: s.id,
                            startTime: s.startTime,
                            pos: pos,
                            cw: cw,
                            ch: ch,
                          ),
                        ));
                      }
                      for (final t in visibleTexts) {
                        objects.add(_LayeredObject(
                          t.zIndex,
                          _applyObjectTransition(
                            child: _buildTextOverlay(t, cw, ch, selection),
                            project: project,
                            targetId: t.id,
                            startTime: t.startTime,
                            pos: pos,
                            cw: cw,
                            ch: ch,
                          ),
                        ));
                      }
                    }
                    objects.sort((a, b) => a.z.compareTo(b.z));
                    final activeClip = widget.engine.activeClip;
                    final renderedVideo = (project != null && activeClip != null)
                        ? _applyObjectTransition(
                            child: videoLayer,
                            project: project,
                            targetId: activeClip.id,
                            startTime: activeClip.startTime,
                            pos: pos,
                            cw: cw,
                            ch: ch,
                          )
                        : videoLayer;
                    return Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.hardEdge,
                      children: [
                        renderedVideo,
                        for (final entry in objects) entry.widget,
                        if (canvasState.showGrid) const _GridOverlay(),
                        if (canvasState.showSafeArea) const _SafeAreaOverlay(),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Live preview animation for per-object transitions (`ReelTransition.targetId`).
  Widget _applyObjectTransition({
    required Widget child,
    required ReelProject project,
    required String targetId,
    required Duration startTime,
    required Duration pos,
    required double cw,
    required double ch,
  }) {
    final tr =
        project.transitions.where((e) => e.targetId == targetId).firstOrNull;
    if (tr == null || tr.type == 'none' || tr.duration <= Duration.zero) {
      return child;
    }
    final double raw;
    if (_previewTargetId == targetId && _transitionPreviewCtrl.isAnimating) {
      raw = _transitionPreviewCtrl.value.clamp(0.0, 1.0);
    } else {
      final elapsedMs = (pos - startTime).inMilliseconds;
      final durMs = tr.duration.inMilliseconds;
      if (elapsedMs < 0 || elapsedMs >= durMs) return child;
      raw = (elapsedMs / durMs).clamp(0.0, 1.0);
    }
    final p = Curves.easeOutCubic.transform(raw);

    switch (tr.type) {
      case 'fade':
        return Opacity(opacity: p, child: child);
      case 'slide_left':
        return Transform.translate(
          offset: Offset((1 - p) * cw * 0.25, 0),
          child: Opacity(opacity: p, child: child),
        );
      case 'slide_right':
        return Transform.translate(
          offset: Offset(-(1 - p) * cw * 0.25, 0),
          child: Opacity(opacity: p, child: child),
        );
      case 'slide_up':
        return Transform.translate(
          offset: Offset(0, (1 - p) * ch * 0.25),
          child: Opacity(opacity: p, child: child),
        );
      case 'slide_down':
        return Transform.translate(
          offset: Offset(0, -(1 - p) * ch * 0.25),
          child: Opacity(opacity: p, child: child),
        );
      case 'zoom_in':
        return Opacity(
          opacity: p,
          child: Transform.scale(scale: 0.3 + 0.7 * p, child: child),
        );
      case 'zoom_out':
        return Opacity(
          opacity: p,
          child: Transform.scale(scale: 1.8 - 0.8 * p, child: child),
        );
      case 'pop':
        final pop = Curves.easeOutBack.transform(raw);
        return Transform.scale(scale: (0.2 + 0.8 * pop).clamp(0.1, 2.0), child: child);
      case 'spin':
        return Opacity(
          opacity: p,
          child: Transform.rotate(angle: (1 - p) * math.pi, child: child),
        );
      default:
        return child;
    }
  }

  ColorFilter? _colorFilterFor(String? id) {
    switch (id) {
      case 'Warm':
        return const ColorFilter.matrix(<double>[
          1.12, 0.04, 0.0, 0, 8,
          0.0, 1.02, 0.0, 0, 2,
          0.0, 0.0, 0.88, 0, -6,
          0, 0, 0, 1, 0,
        ]);
      case 'Cool':
        return const ColorFilter.matrix(<double>[
          0.90, 0.0, 0.0, 0, -4,
          0.0, 1.0, 0.04, 0, 2,
          0.0, 0.04, 1.15, 0, 10,
          0, 0, 0, 1, 0,
        ]);
      case 'Vintage':
        return const ColorFilter.matrix(<double>[
          0.9, 0.25, 0.05, 0, 10,
          0.1, 0.85, 0.05, 0, 6,
          0.05, 0.1, 0.65, 0, 0,
          0, 0, 0, 1, 0,
        ]);
      case 'B&W':
        return const ColorFilter.matrix(<double>[
          0.299, 0.587, 0.114, 0, 0,
          0.299, 0.587, 0.114, 0, 0,
          0.299, 0.587, 0.114, 0, 0,
          0, 0, 0, 1, 0,
        ]);
      case 'Vivid':
        return const ColorFilter.matrix(<double>[
          1.25, -0.1, -0.1, 0, 4,
          -0.1, 1.25, -0.1, 0, 4,
          -0.1, -0.1, 1.25, 0, 4,
          0, 0, 0, 1, 0,
        ]);
      default:
        return null;
    }
  }

  /// Shared interaction wrapper: tap to select, drag to move, pinch to
  /// resize/rotate. Uses [Align] so `(x, y)` in `[0, 1]` centers the object
  /// smoothly across the full canvas regardless of its intrinsic size.
  Widget _wrapObject({
    required String id,
    required ReelSelectionType type,
    required bool selected,
    required double x,
    required double y,
    required double scale,
    required double rotation,
    required double opacity,
    required double canvasW,
    required double canvasH,
    required void Function(double x, double y, double scale, double rotation)
        onTransform,
    required Widget child,
  }) {
    final w = canvasW > 0 ? canvasW : 1.0;
    final h = canvasH > 0 ? canvasH : 1.0;
    final alignX = (x.clamp(0.0, 1.0)) * 2.0 - 1.0;
    final alignY = (y.clamp(0.0, 1.0)) * 2.0 - 1.0;
    final showHandles = _resizeHandlesId == id && selected;
    return Align(
      alignment: Alignment(alignX, alignY),
      child: Opacity(
        opacity: opacity.clamp(0.0, 1.0),
        child: Transform.rotate(
          angle: rotation * math.pi / 180,
          child: Transform.scale(
            scale: scale.clamp(0.2, 5.0),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _select(id, type),
                  onDoubleTap: () => _toggleResizeHandles(id, type),
                  onScaleStart: (d) {
                    if (!selected) _select(id, type);
                    _objectPos = Offset(x, y);
                    _gestureStartFocal = d.focalPoint;
                    _objectScale = scale;
                    _objectRotation = rotation;
                  },
                  onScaleUpdate: (d) {
                    if (!mounted) return;
                    final delta = d.focalPoint - _gestureStartFocal;
                    final newX = (_objectPos.dx + delta.dx / w).clamp(0.0, 1.0);
                    final newY = (_objectPos.dy + delta.dy / h).clamp(0.0, 1.0);
                    final newScale =
                        (d.scale.isFinite && d.scale > 0 && d.pointerCount > 1)
                            ? (_objectScale * d.scale).clamp(0.2, 5.0)
                            : _objectScale;
                    final newRotation =
                        (d.rotation.isFinite && d.pointerCount > 1)
                            ? (_objectRotation + d.rotation * 180 / math.pi)
                                .clamp(-180.0, 180.0)
                            : _objectRotation;
                    onTransform(newX, newY, newScale, newRotation);
                  },
                  child: Container(
                    padding: showHandles ? const EdgeInsets.all(6) : EdgeInsets.zero,
                    decoration: selected || showHandles
                        ? BoxDecoration(
                            border: Border.all(
                              color: Colors.cyanAccent,
                              width: showHandles ? 1.8 : 1.5,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          )
                        : null,
                    child: child,
                  ),
                ),
                if (showHandles) ...[
                  _cornerHandle(
                    alignment: Alignment.topLeft,
                    dirX: -1,
                    dirY: -1,
                    x: x,
                    y: y,
                    scale: scale,
                    rotation: rotation,
                    onTransform: onTransform,
                  ),
                  _cornerHandle(
                    alignment: Alignment.topRight,
                    dirX: 1,
                    dirY: -1,
                    x: x,
                    y: y,
                    scale: scale,
                    rotation: rotation,
                    onTransform: onTransform,
                  ),
                  _cornerHandle(
                    alignment: Alignment.bottomLeft,
                    dirX: -1,
                    dirY: 1,
                    x: x,
                    y: y,
                    scale: scale,
                    rotation: rotation,
                    onTransform: onTransform,
                  ),
                  _cornerHandle(
                    alignment: Alignment.bottomRight,
                    dirX: 1,
                    dirY: 1,
                    x: x,
                    y: y,
                    scale: scale,
                    rotation: rotation,
                    onTransform: onTransform,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStickerOverlay(
    ReelStickerLayer s,
    double canvasW,
    double canvasH,
    ReelSelection selection,
  ) {
    const size = 76.0;
    return _wrapObject(
      id: s.id,
      type: ReelSelectionType.sticker,
      selected: selection.type == ReelSelectionType.sticker && selection.id == s.id,
      x: s.x,
      y: s.y,
      scale: s.scale,
      rotation: s.rotation,
      opacity: s.opacity,
      canvasW: canvasW,
      canvasH: canvasH,
      onTransform: (nx, ny, ns, nr) {
        final notifier = ref.read(reelTimelineProvider.notifier);
        final current = notifier.project;
        if (current == null) return;
        notifier.updateProject(
          current.copyWith(stickerLayers: [
            for (final item in current.stickerLayers)
              item.id == s.id
                  ? item.copyWith(x: nx, y: ny, scale: ns, rotation: nr)
                  : item,
          ]),
          coalesceId: 'transform_sticker_${s.id}',
        );
      },
      child: SizedBox(
        width: size,
        height: size,
        child: Image.asset(
          s.asset,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image, color: Colors.white38),
        ),
      ),
    );
  }

  Widget _buildTextOverlay(
    ReelTextLayer t,
    double canvasW,
    double canvasH,
    ReelSelection selection,
  ) {
    return _wrapObject(
      id: t.id,
      type: ReelSelectionType.text,
      selected: selection.type == ReelSelectionType.text && selection.id == t.id,
      x: t.x,
      y: t.y,
      scale: t.scale,
      rotation: t.rotation,
      opacity: t.opacity,
      canvasW: canvasW,
      canvasH: canvasH,
      onTransform: (nx, ny, ns, nr) {
        final notifier = ref.read(reelTimelineProvider.notifier);
        final current = notifier.project;
        if (current == null) return;
        notifier.updateProject(
          current.copyWith(textLayers: [
            for (final item in current.textLayers)
              item.id == t.id
                  ? item.copyWith(x: nx, y: ny, scale: ns, rotation: nr)
                  : item,
          ]),
          coalesceId: 'transform_text_${t.id}',
        );
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: canvasW > 0 ? canvasW * 0.85 : 240),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: t.bgColor != 0
              ? BoxDecoration(
                  color: Color(t.bgColor),
                  borderRadius: BorderRadius.circular(6),
                )
              : null,
          child: Text(
            t.text,
            style: TextStyle(
              color: Color(t.color),
              fontSize: t.fontSize.clamp(10.0, 64.0),
              fontFamily: t.fontFamily,
              fontWeight: t.bold ? FontWeight.bold : FontWeight.w700,
              fontStyle: t.italic ? FontStyle.italic : FontStyle.normal,
              letterSpacing: t.letterSpacing,
              shadows: const [
                Shadow(color: Colors.black54, blurRadius: 4, offset: Offset(0, 1)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImageOverlay(
    ReelOverlayTrack o,
    double canvasW,
    double canvasH,
    ReelSelection selection,
  ) {
    final base = math.min(canvasW > 0 ? canvasW : 360.0, canvasH > 0 ? canvasH : 640.0) * 0.5;
    return _wrapObject(
      id: o.id,
      type: ReelSelectionType.overlay,
      selected: selection.type == ReelSelectionType.overlay && selection.id == o.id,
      x: o.x,
      y: o.y,
      scale: o.scale,
      rotation: o.rotation,
      opacity: o.opacity,
      canvasW: canvasW,
      canvasH: canvasH,
      onTransform: (nx, ny, ns, nr) {
        final notifier = ref.read(reelTimelineProvider.notifier);
        final current = notifier.project;
        if (current == null) return;
        notifier.updateProject(
          current.copyWith(overlayTracks: [
            for (final item in current.overlayTracks)
              item.id == o.id
                  ? item.copyWith(x: nx, y: ny, scale: ns, rotation: nr)
                  : item,
          ]),
          coalesceId: 'transform_overlay_${o.id}',
        );
      },
      child: o.imagePath.isEmpty
          ? const Icon(Icons.broken_image, color: Colors.white38)
          : Image.file(
              File(o.imagePath),
              width: base,
              height: base,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Icon(Icons.broken_image, color: Colors.white38),
            ),
    );
  }

  Widget _buildVideo() {
    final c = widget.engine.controller;
    if (c == null || !c.value.isInitialized) {
      return const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    Widget video = FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: c.value.size.width,
        height: c.value.size.height,
        child: VideoPlayer(c),
      ),
    );
    if (!widget.enableInteraction) {
      final clip = widget.engine.activeClip;
      return Transform(
        alignment: Alignment.center,
        transform: Matrix4.identity()
          ..scale((clip?.flipH ?? false) ? -1.0 : 1.0,
              (clip?.flipV ?? false) ? -1.0 : 1.0)
          ..rotateZ((clip?.rotation ?? 0) * math.pi / 180),
        child: video,
      );
    }
    final clip = widget.engine.activeClip;
    return RawGestureDetector(
      gestures: {
        ScaleGestureRecognizer: GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(() => ScaleGestureRecognizer(), (inst) {
          inst.onUpdate = (d) {
            if (!mounted) return;
            setState(() {
              if (d.scale.isFinite && d.scale > 0) _scale = d.scale.clamp(0.1, 4.0);
              if (d.rotation.isFinite) _rotation = d.rotation;
            });
          };
        }),
      },
      behavior: HitTestBehavior.opaque,
      child: Transform(
        alignment: Alignment.center,
        transform: Matrix4.identity()
          ..translate(_offset.dx, _offset.dy)
          ..scale(
            _scale * ((clip?.flipH ?? false) ? -1.0 : 1.0),
            _scale * ((clip?.flipV ?? false) ? -1.0 : 1.0),
          )
          ..rotateZ(
            _rotation + (clip?.rotation ?? 0) * math.pi / 180,
          ),
        child: video,
      ),
    );
  }
}

class _GridOverlay extends StatelessWidget {
  const _GridOverlay();
  @override
  Widget build(BuildContext context) {
    return CustomPaint(painter: _GridPainter());
  }
}

class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.white24..strokeWidth = 0.5;
    for (int i = 1; i < 3; i++) {
      final dx = size.width / 3 * i;
      final dy = size.height / 3 * i;
      canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), p);
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _SafeAreaOverlay extends StatelessWidget {
  const _SafeAreaOverlay();
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Container(decoration: BoxDecoration(border: Border.all(color: Colors.yellow.withValues(alpha: 0.6), width: 1))),
    );
  }
}
