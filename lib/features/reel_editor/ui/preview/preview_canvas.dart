import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';
import '../../providers/canvas_provider.dart';
import '../../providers/timeline_provider.dart';
import '../../providers/selection_provider.dart';
import '../../models/reel_project.dart';
import '../../engine/preview_engine.dart';

/// Preview canvas — constrained, no hardcoded dims, zero overflow.
class PreviewCanvas extends ConsumerStatefulWidget {
  final PreviewEngine engine;
  final bool enableInteraction;
  const PreviewCanvas({super.key, required this.engine, this.enableInteraction = true});

  @override
  ConsumerState<PreviewCanvas> createState() => _PreviewCanvasState();
}

class _LayeredObject {
  final int z;
  final Widget widget;
  const _LayeredObject(this.z, this.widget);
}

class _PreviewCanvasState extends ConsumerState<PreviewCanvas> {
  double _scale = 1.0;
  double _rotation = 0;
  final Offset _offset = Offset.zero;

  // Gesture baselines for object resize/rotate (one gesture active at a time).
  double _objectScale = 1;
  double _objectRotation = 0;

  @override
  void initState() {
    super.initState();
    widget.engine.addListener(_onEngineChanged);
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
    widget.engine.removeListener(_onEngineChanged);
    super.dispose();
  }

  void _select(String id, ReelSelectionType type) {
    HapticFeedback.selectionClick();
    ref.read(selectionProvider.notifier).select(id, type);
    ref.read(reelTimelineProvider.notifier).select(id);
  }

  @override
  Widget build(BuildContext context) {
    final canvasState = ref.watch(canvasProvider);
    final tlState = ref.watch(reelTimelineProvider);
    final selection = ref.watch(selectionProvider);
    final project = ref.read(reelTimelineProvider.notifier).project;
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

        final objects = <_LayeredObject>[];
        if (project != null) {
          for (final o in visibleOverlays) {
            objects.add(_LayeredObject(
              o.zIndex,
              _buildImageOverlay(o, safeW, safeH, project, selection),
            ));
          }
          for (final s in visibleStickers) {
            objects.add(_LayeredObject(
              s.zIndex,
              _buildStickerOverlay(s, safeW, safeH, project, selection),
            ));
          }
          for (final t in visibleTexts) {
            objects.add(_LayeredObject(
              t.zIndex,
              _buildTextOverlay(t, safeW, safeH, project, selection),
            ));
          }
        }
        objects.sort((a, b) => a.z.compareTo(b.z));

        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: size.width, maxHeight: size.height),
            child: AspectRatio(
              aspectRatio: ratio,
              child: Container(
                color: Color(canvasState.config.backgroundColor),
                child: LayoutBuilder(
                  builder: (ctx, box) => Stack(
                    fit: StackFit.expand,
                    children: [
                      videoLayer,
                      for (final entry in objects) entry.widget,
                      if (canvasState.showGrid) const _GridOverlay(),
                      if (canvasState.showSafeArea) const _SafeAreaOverlay(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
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
  /// resize/rotate. Selection is visible as a cyan outline on the canvas.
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
    required ValueChanged<Offset> onMove,
    required ValueChanged<double> onScale,
    required ValueChanged<double> onRotate,
    required Widget child,
  }) {
    final w = canvasW > 0 ? canvasW : 1.0;
    final h = canvasH > 0 ? canvasH : 1.0;
    return Positioned(
      left: (x * w - w / 2).clamp(0.0, w),
      top: (y * h - h / 2).clamp(0.0, h),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _select(id, type),
        onPanUpdate: (d) => onMove(Offset(d.delta.dx / w, d.delta.dy / h)),
        onScaleStart: (_) {
          _objectScale = scale;
          _objectRotation = rotation;
        },
        onScaleUpdate: (d) {
          if (!mounted) return;
          if (d.scale.isFinite && d.scale > 0) {
            onScale((_objectScale * d.scale).clamp(0.2, 5.0));
          }
          if (d.rotation.isFinite) {
            onRotate(
              (_objectRotation + d.rotation * 180 / math.pi).clamp(-180, 180),
            );
          }
        },
        child: Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.rotate(
            angle: rotation * math.pi / 180,
            child: Transform.scale(
              scale: scale.clamp(0.2, 5.0),
              child: Container(
                decoration: selected
                    ? BoxDecoration(
                        border: Border.all(color: Colors.cyanAccent, width: 1.5),
                        borderRadius: BorderRadius.circular(4),
                      )
                    : null,
                child: child,
              ),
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
    ReelProject project,
    ReelSelection selection,
  ) {
    final size = 76.0;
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
      onMove: (d) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(stickerLayers: [
          for (final item in project.stickerLayers)
            item.id == s.id
                ? item.copyWith(
                    x: (item.x + d.dx).clamp(0.05, 0.95),
                    y: (item.y + d.dy).clamp(0.05, 0.95),
                  )
                : item,
        ]),
        coalesceId: 'drag_sticker_${s.id}',
      ),
      onScale: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(stickerLayers: [
          for (final item in project.stickerLayers)
            item.id == s.id ? item.copyWith(scale: v) : item,
        ]),
        coalesceId: 'scale_sticker_${s.id}',
      ),
      onRotate: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(stickerLayers: [
          for (final item in project.stickerLayers)
            item.id == s.id ? item.copyWith(rotation: v) : item,
        ]),
        coalesceId: 'rotate_sticker_${s.id}',
      ),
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
    ReelProject project,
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
      onMove: (d) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(textLayers: [
          for (final item in project.textLayers)
            item.id == t.id
                ? item.copyWith(
                    x: (item.x + d.dx).clamp(0.05, 0.95),
                    y: (item.y + d.dy).clamp(0.05, 0.95),
                  )
                : item,
        ]),
        coalesceId: 'drag_text_${t.id}',
      ),
      onScale: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(textLayers: [
          for (final item in project.textLayers)
            item.id == t.id ? item.copyWith(scale: v) : item,
        ]),
        coalesceId: 'scale_text_${t.id}',
      ),
      onRotate: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(textLayers: [
          for (final item in project.textLayers)
            item.id == t.id ? item.copyWith(rotation: v) : item,
        ]),
        coalesceId: 'rotate_text_${t.id}',
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: canvasW > 0 ? canvasW * 0.8 : 240),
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
    ReelProject project,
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
      onMove: (d) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(overlayTracks: [
          for (final item in project.overlayTracks)
            item.id == o.id
                ? item.copyWith(
                    x: (item.x + d.dx).clamp(0.05, 0.95),
                    y: (item.y + d.dy).clamp(0.05, 0.95),
                  )
                : item,
        ]),
        coalesceId: 'drag_overlay_${o.id}',
      ),
      onScale: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(overlayTracks: [
          for (final item in project.overlayTracks)
            item.id == o.id ? item.copyWith(scale: v) : item,
        ]),
        coalesceId: 'scale_overlay_${o.id}',
      ),
      onRotate: (v) => ref.read(reelTimelineProvider.notifier).updateProject(
        project.copyWith(overlayTracks: [
          for (final item in project.overlayTracks)
            item.id == o.id ? item.copyWith(rotation: v) : item,
        ]),
        coalesceId: 'rotate_overlay_${o.id}',
      ),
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
