import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/reel_project.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/selection_provider.dart';
import '../../providers/timeline_provider.dart';

const _kSurfaceElevated = Color(0xFF1A1A22);
const _kBorder = Color(0x18FFFFFF);
const _kAccent = Color(0xFF5B8CFF);
const _kDanger = Color(0xFFEF4444);

class _LayerEntry {
  final String id;
  final ReelSelectionType type;
  final String label;
  final Duration startTime;
  final Duration endTime;
  final int zIndex;
  final String? stickerAsset;
  final String? imagePath;

  const _LayerEntry({
    required this.id,
    required this.type,
    required this.label,
    required this.startTime,
    required this.endTime,
    required this.zIndex,
    this.stickerAsset,
    this.imagePath,
  });
}

/// Objects / Layers panel — lists every text, sticker, and image overlay on
/// the canvas, lets the user tap to select, move layers up/down (z-order),
/// or delete them.
class LayersPanel extends ConsumerWidget {
  final VoidCallback? onClose;
  const LayersPanel({super.key, this.onClose});

  List<_LayerEntry> _collect(ReelProject project) {
    final entries = <_LayerEntry>[
      for (final o in project.overlayTracks)
        _LayerEntry(
          id: o.id,
          type: ReelSelectionType.overlay,
          label: o.imagePath.isEmpty
              ? 'Image'
              : o.imagePath.split(RegExp(r'[/\\]')).last,
          startTime: o.startTime,
          endTime: o.endTime,
          zIndex: o.zIndex,
          imagePath: o.imagePath,
        ),
      for (final s in project.stickerLayers)
        _LayerEntry(
          id: s.id,
          type: ReelSelectionType.sticker,
          label: s.asset.split('/').last.replaceAll('.png', '').replaceAll('_', ' '),
          startTime: s.startTime,
          endTime: s.endTime,
          zIndex: s.zIndex,
          stickerAsset: s.asset,
        ),
      for (final t in project.textLayers)
        _LayerEntry(
          id: t.id,
          type: ReelSelectionType.text,
          label: t.text.trim().isEmpty ? 'Text' : t.text.trim(),
          startTime: t.startTime,
          endTime: t.endTime,
          zIndex: t.zIndex,
        ),
    ];
    // Ascending = bottom-to-top render order.
    entries.sort((a, b) => a.zIndex.compareTo(b.zIndex));
    return entries;
  }

  /// Apply normalized z-indices (0..n-1) back into [project] after swapping
  /// the target entry by [delta] (+1 = up/front, -1 = down/back).
  void _moveLayer(WidgetRef ref, ReelProject project, String id, int delta) {
    final ordered = _collect(project);
    final idx = ordered.indexWhere((e) => e.id == id);
    if (idx == -1) return;
    final target = idx + delta;
    if (target < 0 || target >= ordered.length) return;

    final moved = ordered.removeAt(idx);
    ordered.insert(target, moved);

    final zMap = <String, int>{
      for (int i = 0; i < ordered.length; i++) ordered[i].id: i,
    };

    final updated = project.copyWith(
      overlayTracks: [
        for (final o in project.overlayTracks)
          zMap.containsKey(o.id) ? o.copyWith(zIndex: zMap[o.id]!) : o,
      ],
      stickerLayers: [
        for (final s in project.stickerLayers)
          zMap.containsKey(s.id) ? s.copyWith(zIndex: zMap[s.id]!) : s,
      ],
      textLayers: [
        for (final t in project.textLayers)
          zMap.containsKey(t.id) ? t.copyWith(zIndex: zMap[t.id]!) : t,
      ],
    );

    HapticFeedback.selectionClick();
    ref.read(reelTimelineProvider.notifier).updateProject(updated);
  }

  void _select(WidgetRef ref, _LayerEntry entry) {
    HapticFeedback.selectionClick();
    ref.read(selectionProvider.notifier).select(entry.id, entry.type);
    ref.read(reelTimelineProvider.notifier).select(entry.id);
    // Jump playhead inside the layer's visible range if currently outside.
    final pos = ref.read(reelTimelineProvider).currentPosition;
    if (pos < entry.startTime || pos > entry.endTime) {
      ref.read(reelTimelineProvider.notifier).setPosition(entry.startTime);
    }
  }

  void _delete(WidgetRef ref, ReelProject project, _LayerEntry entry) {
    HapticFeedback.mediumImpact();
    final updated = switch (entry.type) {
      ReelSelectionType.overlay => project.copyWith(
          overlayTracks:
              project.overlayTracks.where((e) => e.id != entry.id).toList(),
        ),
      ReelSelectionType.sticker => project.copyWith(
          stickerLayers:
              project.stickerLayers.where((e) => e.id != entry.id).toList(),
        ),
      ReelSelectionType.text => project.copyWith(
          textLayers:
              project.textLayers.where((e) => e.id != entry.id).toList(),
        ),
      _ => project,
    };
    final sel = ref.read(selectionProvider);
    if (sel.id == entry.id) {
      ref.read(selectionProvider.notifier).clear();
      ref.read(reelTimelineProvider.notifier).select(null);
    }
    ref.read(reelTimelineProvider.notifier).updateProject(updated);
  }

  void _duplicate(WidgetRef ref, ReelProject project, _LayerEntry entry) {
    HapticFeedback.selectionClick();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final updated = switch (entry.type) {
      ReelSelectionType.overlay => () {
          final src = project.overlayTracks.firstWhere((e) => e.id == entry.id);
          return project.copyWith(
            overlayTracks: [
              ...project.overlayTracks,
              src.copyWith(id: 'ovl_$stamp', zIndex: src.zIndex + 1),
            ],
          );
        }(),
      ReelSelectionType.sticker => () {
          final src = project.stickerLayers.firstWhere((e) => e.id == entry.id);
          return project.copyWith(
            stickerLayers: [
              ...project.stickerLayers,
              src.copyWith(id: 'stk_$stamp', zIndex: src.zIndex + 1),
            ],
          );
        }(),
      ReelSelectionType.text => () {
          final src = project.textLayers.firstWhere((e) => e.id == entry.id);
          return project.copyWith(
            textLayers: [
              ...project.textLayers,
              src.copyWith(id: 'txt_$stamp', zIndex: src.zIndex + 1),
            ],
          );
        }(),
      _ => project,
    };
    ref.read(reelTimelineProvider.notifier).updateProject(updated);
  }

  String _fmtSec(Duration d) => '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project =
        ref.watch(overlayProvider) ?? ref.read(reelTimelineProvider.notifier).project;
    final sel = ref.watch(selectionProvider);

    final bottomToTop = project != null ? _collect(project) : const <_LayerEntry>[];
    // Show top-most layer first in the UI list.
    final topToBottom = bottomToTop.reversed.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
                'Objects & Layers (${topToBottom.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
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
        if (project == null || topToBottom.isEmpty)
          const Expanded(
            child: Center(
              child: Text(
                'No objects yet. Add text, stickers, or images.',
                style: TextStyle(color: Colors.white38, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          Expanded(
            child: ListView.separated(
              itemCount: topToBottom.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (context, i) {
                final entry = topToBottom[i];
                final isSelected =
                    sel.id == entry.id && sel.type == entry.type;
                final isTop = i == 0;
                final isBottom = i == topToBottom.length - 1;
                final layerNumber = topToBottom.length - i;

                return Material(
                  color: isSelected
                      ? _kAccent.withValues(alpha: 0.16)
                      : _kSurfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _select(ref, entry),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isSelected ? _kAccent : _kBorder,
                          width: isSelected ? 1.4 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          _LayerThumb(entry: entry),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  entry.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isSelected
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.88),
                                    fontSize: 12,
                                    fontWeight: isSelected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'L$layerNumber · ${_typeLabel(entry.type)} · ${_fmtSec(entry.startTime)}–${_fmtSec(entry.endTime)}',
                                  style: const TextStyle(
                                    color: Colors.white38,
                                    fontSize: 10,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _LayerActionBtn(
                            icon: Icons.arrow_upward_rounded,
                            tooltip: 'Move up',
                            enabled: !isTop,
                            onTap: () =>
                                _moveLayer(ref, project, entry.id, 1),
                          ),
                          _LayerActionBtn(
                            icon: Icons.arrow_downward_rounded,
                            tooltip: 'Move down',
                            enabled: !isBottom,
                            onTap: () =>
                                _moveLayer(ref, project, entry.id, -1),
                          ),
                          _LayerActionBtn(
                            icon: Icons.copy_rounded,
                            tooltip: 'Duplicate',
                            enabled: true,
                            onTap: () => _duplicate(ref, project, entry),
                          ),
                          _LayerActionBtn(
                            icon: Icons.delete_outline_rounded,
                            tooltip: 'Delete',
                            color: _kDanger,
                            enabled: true,
                            onTap: () => _delete(ref, project, entry),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  String _typeLabel(ReelSelectionType t) => switch (t) {
        ReelSelectionType.text => 'Text',
        ReelSelectionType.sticker => 'Sticker',
        ReelSelectionType.overlay => 'Image',
        _ => 'Object',
      };
}

class _LayerThumb extends StatelessWidget {
  final _LayerEntry entry;
  const _LayerThumb({required this.entry});

  @override
  Widget build(BuildContext context) {
    Widget inner;
    switch (entry.type) {
      case ReelSelectionType.sticker:
        inner = entry.stickerAsset != null
            ? Image.asset(
                entry.stickerAsset!,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.sticky_note_2_outlined,
                  size: 16,
                  color: Colors.white54,
                ),
              )
            : const Icon(Icons.sticky_note_2_outlined,
                size: 16, color: Colors.white54);
      case ReelSelectionType.overlay:
        inner = entry.imagePath != null && entry.imagePath!.isNotEmpty
            ? Image.file(
                File(entry.imagePath!),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.image_outlined,
                  size: 16,
                  color: Colors.white54,
                ),
              )
            : const Icon(Icons.image_outlined, size: 16, color: Colors.white54);
      case ReelSelectionType.text:
      default:
        inner = const Icon(Icons.title_rounded, size: 16, color: _kAccent);
    }

    return Container(
      width: 32,
      height: 32,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black26,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: _kBorder),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: inner,
      ),
    );
  }
}

class _LayerActionBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool enabled;
  final Color? color;
  final VoidCallback onTap;
  const _LayerActionBtn({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 16,
            color: enabled ? (color ?? Colors.white70) : Colors.white12,
          ),
        ),
      ),
    );
  }
}
