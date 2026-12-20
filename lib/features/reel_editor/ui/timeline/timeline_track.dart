import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/reel_project.dart';
import '../../providers/timeline_provider.dart';
import '../../providers/selection_provider.dart';
import '../../services/timeline_thumbnail_service.dart';

Duration _clampDuration(Duration value, Duration lo, Duration hi) =>
    value < lo ? lo : (value > hi ? hi : value);

class TimelineTrack extends ConsumerWidget {
  final List<ReelVideoTrack> clips;
  final double pps;
  final List<ReelAudioTrack>? audioClips;
  final List<ReelTextLayer>? textLayers;
  final List<ReelOverlayTrack>? overlays;
  final List<ReelStickerLayer>? stickers;
  final List<ReelShapeLayer>? shapes;

  const TimelineTrack({
    super.key,
    required this.clips,
    required this.pps,
    this.audioClips,
    this.textLayers,
    this.overlays,
    this.stickers,
    this.shapes,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sel = ref.watch(reelTimelineProvider.select((s) => s.selectedId));
    final tl = ref.read(reelTimelineProvider.notifier);

    final audio = audioClips ?? const <ReelAudioTrack>[];
    final texts = textLayers ?? const <ReelTextLayer>[];
    final ovs = overlays ?? const <ReelOverlayTrack>[];
    final stks = stickers ?? const <ReelStickerLayer>[];
    final shps = shapes ?? const <ReelShapeLayer>[];

    if (clips.isEmpty &&
        audio.isEmpty &&
        texts.isEmpty &&
        ovs.isEmpty &&
        stks.isEmpty &&
        shps.isEmpty) {
      return SizedBox(
        height: 36,
        child: Center(
          child: Text(
            'No clips — import to start',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
          ),
        ),
      );
    }

    Widget clipBox(
      String id,
      String label,
      double w,
      Color base,
      bool isSel,
      ReelSelectionType type,
      IconData ico, {
      String? thumbSource,
      Duration thumbTime = Duration.zero,
    }) {
      final isVideo = type == ReelSelectionType.clip;

      // Drag the body of a video clip to trim its end; drag the left handle to
      // trim its start. updateTrim re-flows the following clips and coalesces
      // undo entries while the gesture is in progress.
      void trimBy(double dx, {required bool fromStart}) {
        final proj = tl.project;
        if (proj == null) return;
        final idx = proj.videoTracks.indexWhere((c) => c.id == id);
        if (idx < 0) return;
        final clip = proj.videoTracks[idx];
        final step = Duration(milliseconds: (dx / pps * 1000).round());
        if (step == Duration.zero) return;
        const minLen = Duration(milliseconds: 200);
        if (fromStart) {
          final hi = clip.trimEnd - minLen;
          if (hi <= Duration.zero) return;
          final start =
              _clampDuration(clip.trimStart + step, Duration.zero, hi);
          tl.updateTrim(id, start, clip.trimEnd);
        } else {
          final lo = clip.trimStart + minLen;
          final hi = clip.sourceDuration > Duration.zero
              ? clip.sourceDuration
              : clip.trimEnd + step;
          if (hi <= lo) return;
          final end = _clampDuration(clip.trimEnd + step, lo, hi);
          tl.updateTrim(id, clip.trimStart, end);
        }
      }

      return GestureDetector(
        onTap: () {
          tl.select(id);
          ref.read(selectionProvider.notifier).select(id, type);
        },
        onHorizontalDragUpdate:
            isVideo ? (d) => trimBy(d.delta.dx, fromStart: false) : null,
        child: Stack(
          children: [
            Container(
              width: w.clamp(38.0, 600.0),
              height: 24,
              margin: const EdgeInsets.only(right: 3),
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                color: isSel ? base : base.withValues(alpha: 0.78),
                border: Border.all(
                  color: isSel ? Colors.white : Colors.white12,
                  width: isSel ? 1.2 : 0.6,
                ),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (isVideo)
                    Positioned.fill(
                      child: FutureBuilder<Uint8List?>(
                        future: TimelineThumbnailService.instance.thumbnail(
                          thumbSource ?? '',
                          thumbTime,
                        ),
                        builder: (context, snap) {
                          final bytes = snap.data;
                          if (bytes == null) return const SizedBox.shrink();
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.memory(
                                  bytes,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  filterQuality: FilterQuality.low,
                                ),
                                Container(color: Colors.black38),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(ico, size: 11, color: Colors.white),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 9.5,
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (isVideo)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 14,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (d) =>
                      trimBy(d.delta.dx, fromStart: true),
                  child: Center(
                    child: Container(
                      width: 3,
                      height: 12,
                      decoration: BoxDecoration(
                        color: Colors.white70,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    Widget lane(
      String label,
      IconData icon,
      Color col,
      List<Widget> children, {
      Widget? scrollChild,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: SizedBox(
          height: 26,
          child: Row(
            children: [
              SizedBox(
                width: 48,
                child: Row(
                  children: [
                    Icon(icon, size: 11, color: col),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9,
                          color: col,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: scrollChild ??
                    (children.isEmpty
                        ? Text(
                            '—',
                            style: TextStyle(
                              fontSize: 10,
                              color: Colors.white.withValues(alpha: 0.2),
                            ),
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(children: children),
                          )),
              ),
            ],
          ),
        ),
      );
    }

    void moveClip(String id, int delta) {
      final proj = tl.project;
      if (proj == null) return;
      final idx = proj.videoTracks.indexWhere((c) => c.id == id);
      if (idx < 0) return;
      if (delta > 0 && idx >= proj.videoTracks.length - 1) return;
      if (delta < 0 && idx <= 0) return;
      tl.reorderClips(idx, delta > 0 ? idx + 2 : idx - 1);
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        lane(
          'VID',
          Icons.movie_rounded,
          Colors.deepPurpleAccent,
          const [],
          // Lazily builds clip boxes (and therefore thumbnails) as they scroll
          // into view instead of eagerly laying out the whole project.
          scrollChild: clips.isEmpty
              ? null
              : ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.zero,
                  itemCount: clips.length,
                  itemBuilder: (context, i) {
                    final clip = clips[i];
                    return _MoveDrag(
                      key: ValueKey(clip.id),
                      step: clip.trimmedDuration.inMilliseconds / 1000 * pps + 3,
                      onMove: (delta) => moveClip(clip.id, delta),
                      child: clipBox(
                        clip.id,
                        'C${i + 1}',
                        clip.trimmedDuration.inMilliseconds / 1000 * pps,
                        Colors.deepPurpleAccent,
                        sel == clip.id,
                        ReelSelectionType.clip,
                        Icons.play_arrow_rounded,
                        thumbSource: clip.sourcePath,
                        thumbTime: clip.trimStart,
                      ),
                    );
                  },
                ),
        ),
        if (audio.isNotEmpty)
          lane(
            'AUD',
            Icons.music_note_rounded,
            Colors.teal,
            [
              for (final a in audio)
                clipBox(
                  a.id,
                  a.sourcePath.split(RegExp(r'[/\\]')).last,
                  (a.trimEnd - a.trimStart).inMilliseconds / 1000 * pps * 0.6,
                  Colors.teal,
                  sel == a.id,
                  ReelSelectionType.audio,
                  Icons.graphic_eq_rounded,
                ),
            ],
          ),
        if (texts.isNotEmpty)
          lane(
            'TXT',
            Icons.text_fields_rounded,
            Colors.orange,
            [
              for (final t in texts)
                clipBox(
                  t.id,
                  t.text.trim().isEmpty ? 'Text' : t.text.trim(),
                  (t.endTime - t.startTime).inMilliseconds / 1000 * pps * 0.5,
                  Colors.orange,
                  sel == t.id,
                  ReelSelectionType.text,
                  Icons.title_rounded,
                ),
            ],
          ),
        if (ovs.isNotEmpty)
          lane(
            'IMG',
            Icons.image_rounded,
            Colors.lightBlueAccent,
            [
              for (final o in ovs)
                clipBox(
                  o.id,
                  o.imagePath.isEmpty
                      ? 'Image'
                      : o.imagePath.split(RegExp(r'[/\\]')).last,
                  (o.endTime - o.startTime).inMilliseconds / 1000 * pps * 0.5,
                  Colors.lightBlueAccent,
                  sel == o.id,
                  ReelSelectionType.overlay,
                  Icons.image_outlined,
                ),
            ],
          ),
        if (stks.isNotEmpty || shps.isNotEmpty)
          lane(
            'OBJ',
            Icons.emoji_emotions_rounded,
            Colors.pinkAccent,
            [
              for (final s in stks)
                clipBox(
                  s.id,
                  s.asset.split('/').last.replaceAll('.png', ''),
                  (s.endTime - s.startTime).inMilliseconds / 1000 * pps * 0.4,
                  Colors.pinkAccent,
                  sel == s.id,
                  ReelSelectionType.sticker,
                  Icons.celebration_rounded,
                ),
              for (final sh in shps)
                clipBox(
                  sh.id,
                  sh.shapeType,
                  (sh.endTime - sh.startTime).inMilliseconds / 1000 * pps * 0.4,
                  Colors.amber,
                  sel == sh.id,
                  ReelSelectionType.shape,
                  Icons.category_rounded,
                ),
            ],
          ),
      ],
    );
  }
}

/// Long-press + horizontal drag to reorder a clip. Keeps the accumulated
/// shift in its own state so rebuilds during the drag do not reset it.
class _MoveDrag extends StatefulWidget {
  final Widget child;
  final double step;
  final void Function(int delta) onMove;

  const _MoveDrag({
    super.key,
    required this.child,
    required this.step,
    required this.onMove,
  });

  @override
  State<_MoveDrag> createState() => _MoveDragState();
}

class _MoveDragState extends State<_MoveDrag> {
  int _lastShift = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPressStart: (_) {
        _lastShift = 0;
        HapticFeedback.selectionClick();
      },
      onLongPressMoveUpdate: (d) {
        final step = widget.step <= 0 ? 60.0 : widget.step;
        final shift = (d.offsetFromOrigin.dx / step).round();
        if (shift == _lastShift) return;
        final delta = shift > _lastShift ? 1 : -1;
        _lastShift = shift;
        widget.onMove(delta);
        HapticFeedback.selectionClick();
      },
      onLongPressEnd: (_) => _lastShift = 0,
      child: widget.child,
    );
  }
}
