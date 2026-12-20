import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/reel_project.dart';
import '../../models/transition_preset.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/selection_provider.dart';
import '../../providers/timeline_provider.dart';
import '../preview/preview_canvas.dart';

const _kSurfaceElevated = Color(0xFF1A1A22);
const _kBorder = Color(0x18FFFFFF);
const _kAccent = Color(0xFF5B8CFF);

/// Object Transition Panel — applies preset transitions (Fade, Slide, Zoom,
/// Pop, Spin) with adjustable duration to whichever object is selected.
class TransitionPanel extends ConsumerWidget {
  final VoidCallback? onClose;
  const TransitionPanel({super.key, this.onClose});

  void _applyTransition(
    WidgetRef ref,
    ReelProject project,
    String targetId,
    String presetId,
    int durationMs,
  ) {
    final others = project.transitions
        .where((tr) => tr.targetId != targetId)
        .toList();

    final updated = presetId == 'none'
        ? others
        : [
            ...others,
            ReelTransition(
              id: 'tr_$targetId',
              targetId: targetId,
              type: presetId,
              duration: Duration(milliseconds: durationMs.clamp(200, 2000)),
            ),
          ];

    HapticFeedback.selectionClick();
    ref
        .read(reelTimelineProvider.notifier)
        .updateProject(project.copyWith(transitions: updated));
    if (presetId != 'none') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        PreviewCanvas.triggerTransitionPreview(targetId);
      });
    }
  }

  String _typeLabel(ReelSelectionType t) => switch (t) {
        ReelSelectionType.text => 'Text',
        ReelSelectionType.sticker => 'Sticker',
        ReelSelectionType.overlay => 'Image',
        ReelSelectionType.clip => 'Video Clip',
        ReelSelectionType.shape => 'Shape',
        _ => 'Object',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sel = ref.watch(selectionProvider);
    final project = ref.watch(overlayProvider) ??
        ref.read(reelTimelineProvider.notifier).project;

    final targetId = sel.id;
    final canAnimate = !sel.isNone &&
        targetId != null &&
        sel.type != ReelSelectionType.audio;

    final existing = (project != null && targetId != null)
        ? project.transitions
            .where((tr) => tr.targetId == targetId)
            .firstOrNull
        : null;

    final activeType = existing?.type ?? 'none';
    final activeDurationMs = existing?.duration.inMilliseconds ?? 600;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header
        Row(
          children: [
            Container(
              width: 3,
              height: 14,
              decoration: BoxDecoration(
                color: _kAccent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                canAnimate
                    ? 'Transition · ${_typeLabel(sel.type)}'
                    : 'Object Transition',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (canAnimate && existing != null && project != null)
              TextButton(
                onPressed: () =>
                    _applyTransition(ref, project, targetId, 'none', 0),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: const Text(
                  'Clear',
                  style: TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ),
            if (onClose != null)
              GestureDetector(
                onTap: onClose,
                child: const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: Colors.white54,
                  size: 22,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (project == null || !canAnimate)
          const Expanded(
            child: Center(
              child: Text(
                'Select any Text, Sticker, Image, or Video Clip to apply a transition preset.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ),
          )
        else ...[
          // Transition Presets Grid (2 compact rows via horizontal scroll)
          Expanded(
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in ReelTransitionPreset.all)
                    _PresetCard(
                      preset: p,
                      selected: activeType == p.id,
                      onTap: () => _applyTransition(
                        ref,
                        project,
                        targetId,
                        p.id,
                        p.id == 'none'
                            ? 0
                            : (existing?.duration.inMilliseconds ??
                                p.defaultDurationMs),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // Duration slider when a transition is active
          if (activeType != 'none') ...[
            const SizedBox(height: 6),
            SizedBox(
              height: 28,
              child: Row(
                children: [
                  const Text(
                    'Duration',
                    style: TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 5.5,
                        ),
                        overlayShape:
                            const RoundSliderOverlayShape(overlayRadius: 11),
                      ),
                      child: Slider(
                        value: activeDurationMs.toDouble().clamp(200, 2000),
                        min: 200,
                        max: 2000,
                        divisions: 18,
                        onChanged: (v) => _applyTransition(
                          ref,
                          project,
                          targetId,
                          activeType,
                          v.round(),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 36,
                    child: Text(
                      '${(activeDurationMs / 1000).toStringAsFixed(1)}s',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 10.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _PresetCard extends StatelessWidget {
  final ReelTransitionPreset preset;
  final bool selected;
  final VoidCallback onTap;
  const _PresetCard({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 68,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: selected
              ? preset.accent.withValues(alpha: 0.2)
              : _kSurfaceElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? preset.accent : _kBorder,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              preset.icon,
              size: 18,
              color: selected ? preset.accent : Colors.white70,
            ),
            const SizedBox(height: 3),
            Text(
              preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : Colors.white60,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
