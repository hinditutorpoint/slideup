import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../providers/playback_provider.dart';
import '../../engine/preview_engine.dart';
import '../../providers/timeline_provider.dart';
import '../../models/reel_project.dart';
import 'timeline_ruler.dart';
import 'timeline_track.dart';

class TimelineEditor extends ConsumerWidget {
  final Duration duration;
  final PreviewEngine? engine;

  const TimelineEditor({
    super.key,
    required this.duration,
    this.engine,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tlState = ref.watch(reelTimelineProvider);
    final tl = ref.read(reelTimelineProvider.notifier);
    final project = tl.project;

    // Slider and ruler require a strictly positive range. A freshly imported
    // or zero-trim project can report 0ms, which would assert/crash the widget.
    final safeDuration = duration > Duration.zero
        ? duration
        : const Duration(seconds: 1);

    final pps = 60 * tlState.zoomLevel; // 60 px/sec base
    final clips = project?.videoTracks ?? const <ReelVideoTrack>[];

    void scrub(Duration pos) {
      final target = tl.snap(pos);
      tl.setPosition(target);
      ref.read(playbackProvider.notifier).seekTo(target);
      engine?.seekPosition(target);
    }

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Zoom controls — Wrap avoids overflow.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  children: [
                    ActionChip(
                      label: const Text('−'),
                      onPressed: () =>
                          tl.setZoom(tlState.zoomLevel - 0.25),
                    ),
                    ActionChip(
                      label: Text('${tlState.zoomLevel.toStringAsFixed(1)}x'),
                      onPressed: () {},
                    ),
                    ActionChip(
                      label: const Text('+'),
                      onPressed: () =>
                          tl.setZoom(tlState.zoomLevel + 0.25),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.content_cut, size: 18),
                        tooltip: 'Split at playhead',
                        onPressed: tl.splitAtPlayhead,
                      ),
                      IconButton(
                        icon: const Icon(Icons.copy, size: 18),
                        tooltip: 'Duplicate',
                        onPressed: tlState.selectedId == null
                            ? null
                            : () => tl.duplicateClip(tlState.selectedId!),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        tooltip: 'Delete',
                        onPressed: tlState.selectedId == null
                            ? null
                            : () => tl.deleteClip(tlState.selectedId!),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        TimelineRuler(
          duration: safeDuration,
          pixelsPerSecond: pps,
          position: tlState.currentPosition,
        ),
        SizedBox(
          height: 56,
          child: Stack(
            children: [
              TimelineTrack(clips: clips, pps: pps),
              // Isolated playhead repaint.
              RepaintBoundary(
                child: Positioned(
                  left: tlState.currentPosition.inMilliseconds / 1000 * pps - 1,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 2,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
        ),
        Slider(
          value: tlState.currentPosition.inMilliseconds.toDouble().clamp(
            0.0,
            safeDuration.inMilliseconds.toDouble(),
          ),
          min: 0,
          max: safeDuration.inMilliseconds.toDouble(),
          onChanged: (v) => scrub(Duration(milliseconds: v.round())),
        ),
      ],
    );

    // The host panel caps this widget's height. A plain Column overflows on
    // short screens (RenderFlex overflow), so let the content scroll while
    // still filling the available height when it is shorter.
    return LayoutBuilder(
      builder: (context, constraints) {
        final minH = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minH),
            child: content,
          ),
        );
      },
    );
  }
}
