import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../providers/playback_provider.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/selection_provider.dart';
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
    final project = ref.watch(overlayProvider) ?? tl.project;

    final safeDuration = duration > Duration.zero
        ? duration
        : const Duration(seconds: 1);

    final pps = 60 * tlState.zoomLevel;
    final clips = project?.videoTracks ?? const <ReelVideoTrack>[];

    void scrub(Duration pos) {
      final target = tl.snap(pos);
      tl.setPosition(target);
      ref.read(playbackProvider.notifier).seekTo(target);
      engine?.seekPosition(target);
    }

    Widget miniBtn(IconData icon, String tip, VoidCallback? onTap) => Tooltip(
          message: tip,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: 28,
              height: 26,
              child: Icon(
                icon,
                size: 16,
                color: onTap != null ? Colors.white70 : Colors.white24,
              ),
            ),
          ),
        );

    Widget zoomBtn(String label, VoidCallback onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.white12),
            ),
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 10,
                color: Colors.white70,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Compact toolbar row
        SizedBox(
          height: 28,
          child: Row(
            children: [
              zoomBtn('−', () => tl.setZoom(tlState.zoomLevel - 0.25)),
              const SizedBox(width: 4),
              Text(
                '${tlState.zoomLevel.toStringAsFixed(1)}x',
                style: const TextStyle(
                  fontSize: 10,
                  color: Colors.white60,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              zoomBtn('+', () => tl.setZoom(tlState.zoomLevel + 0.25)),
              const Spacer(),
              miniBtn(Icons.content_cut_rounded, 'Split at playhead',
                  tl.splitAtPlayhead),
              miniBtn(
                Icons.copy_rounded,
                'Copy',
                tlState.selectedId == null
                    ? null
                    : () {
                        final ok = tl.copySelected(tlState.selectedId!);
                        if (ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Copied — tap Paste to place at playhead'),
                              duration: Duration(milliseconds: 1200),
                            ),
                          );
                        }
                      },
              ),
              if (tlState.hasClipboard)
                miniBtn(
                  Icons.paste_rounded,
                  'Paste',
                  () {
                    final pastedId = tl.pasteAtPlayhead();
                    final copied = tlState.copiedObject;
                    if (pastedId != null && copied != null) {
                      final type = copied is ReelVideoTrack
                          ? ReelSelectionType.clip
                          : copied is ReelAudioTrack
                              ? ReelSelectionType.audio
                              : copied is ReelOverlayTrack
                                  ? ReelSelectionType.overlay
                                  : copied is ReelTextLayer
                                      ? ReelSelectionType.text
                                      : copied is ReelStickerLayer
                                          ? ReelSelectionType.sticker
                                          : ReelSelectionType.shape;
                      ref.read(selectionProvider.notifier).select(pastedId, type);
                    }
                  },
                ),
              miniBtn(
                Icons.delete_outline_rounded,
                'Delete',
                tlState.selectedId == null
                    ? null
                    : () {
                        final deleted = tl.deleteSelected(tlState.selectedId!);
                        if (deleted) {
                          ref.read(selectionProvider.notifier).clear();
                        }
                      },
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        TimelineRuler(
          duration: safeDuration,
          pixelsPerSecond: pps,
          position: tlState.currentPosition,
        ),
        const SizedBox(height: 2),
        // Scrollable compact multi-lane tracks
        Expanded(
          child: SingleChildScrollView(
            child: Stack(
              children: [
                TimelineTrack(
                  clips: clips,
                  pps: pps,
                  audioClips: project?.audioTracks,
                  textLayers: project?.textLayers,
                  overlays: project?.overlayTracks,
                  stickers: project?.stickerLayers,
                  shapes: project?.shapeLayers,
                ),
                Positioned(
                  left: 48 +
                      (tlState.currentPosition.inMilliseconds / 1000 * pps),
                  top: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: Container(
                      width: 1.5,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Slim scrubber bar
        SizedBox(
          height: 22,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
            ),
            child: Slider(
              value: tlState.currentPosition.inMilliseconds.toDouble().clamp(
                    0.0,
                    safeDuration.inMilliseconds.toDouble(),
                  ),
              min: 0,
              max: safeDuration.inMilliseconds.toDouble(),
              onChanged: (v) => scrub(Duration(milliseconds: v.round())),
            ),
          ),
        ),
      ],
    );
  }
}
