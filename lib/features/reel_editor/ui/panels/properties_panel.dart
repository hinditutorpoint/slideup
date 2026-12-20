import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../ai_models/services/ai_media_service.dart';
import '../../../ai_models/services/ai_model_manager.dart';
import '../../../ai_models/services/vision_onnx_service.dart';
import '../../core/validation/numeric_guard.dart';
import '../../models/reel_project.dart';
import '../../models/text_preset.dart';
import '../../providers/audio_provider.dart';
import '../../providers/filter_provider.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/selection_provider.dart';
import '../../providers/timeline_provider.dart';
import '../sheets/asset_chooser_sheet.dart';
import '../sheets/image_sheet.dart';
import '../sheets/text_sheet.dart';

const _kAccent = Color(0xFF5B8CFF);
const _kDanger = Color(0xFFEF4444);

/// Context-sensitive Properties Panel — adapts controls to the currently
/// selected object (Clip, Text, Sticker, Image Overlay, Audio, or Canvas).
class PropertiesPanel extends ConsumerWidget {
  const PropertiesPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sel = ref.watch(selectionProvider);
    if (sel.isNone) return const _CanvasProperties();

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 6),
      child: switch (sel.type) {
        ReelSelectionType.clip => _ClipProperties(id: sel.id!),
        ReelSelectionType.text => _TextProperties(id: sel.id!),
        ReelSelectionType.sticker => _StickerProperties(id: sel.id!),
        ReelSelectionType.overlay => _OverlayProperties(id: sel.id!),
        ReelSelectionType.audio => _AudioProperties(id: sel.id!),
        _ => const _CanvasProperties(),
      },
    );
  }
}

// ── Shared Compact UI Helpers ──────────────────────────────────────────────

Widget _propHeader({
  required IconData icon,
  required String title,
  String? subtitle,
  VoidCallback? onMoveUp,
  VoidCallback? onMoveDown,
  VoidCallback? onDelete,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      children: [
        Icon(icon, size: 14, color: _kAccent),
        const SizedBox(width: 6),
        Expanded(
          child: Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null && subtitle.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white38,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (onMoveUp != null)
          _miniIcon(Icons.arrow_upward_rounded, 'Bring forward', onMoveUp),
        if (onMoveDown != null)
          _miniIcon(Icons.arrow_downward_rounded, 'Send backward', onMoveDown),
        if (onDelete != null)
          _miniIcon(Icons.delete_outline_rounded, 'Delete', onDelete,
              color: _kDanger),
      ],
    ),
  );
}

Widget _miniIcon(
  IconData icon,
  String tooltip,
  VoidCallback onTap, {
  Color color = Colors.white70,
}) {
  return Tooltip(
    message: tooltip,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 26,
        height: 26,
        child: Icon(icon, size: 15, color: color),
      ),
    ),
  );
}

Widget _compactSlider(
  BuildContext context, {
  required String label,
  required double value,
  required double min,
  required double max,
  required ValueChanged<double> onChanged,
  String Function(double)? format,
}) {
  final safe = value.clamp(min, max);
  final display = format != null ? format(safe) : safe.toStringAsFixed(2);
  return SizedBox(
    height: 30,
    child: Row(
      children: [
        SizedBox(
          width: 58,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 10.5),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
            ),
            child: Slider(
              value: safe,
              min: min,
              max: max,
              onChanged: (v) =>
                  onChanged(NumericGuard.sanitizeDouble(v, min, max, safe)),
            ),
          ),
        ),
        SizedBox(
          width: 38,
          child: Text(
            display,
            textAlign: TextAlign.right,
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 10,
              fontFamily: 'monospace',
            ),
          ),
        ),
      ],
    ),
  );
}

/// Shift any visual layer (overlay/sticker/text) up (+1) or down (-1).
void _nudgeLayerZ(WidgetRef ref, String id, int delta) {
  final proj = ref.read(reelTimelineProvider.notifier).project;
  if (proj == null) return;
  final items = <({String id, int z})>[
    for (final o in proj.overlayTracks) (id: o.id, z: o.zIndex),
    for (final s in proj.stickerLayers) (id: s.id, z: s.zIndex),
    for (final t in proj.textLayers) (id: t.id, z: t.zIndex),
  ]..sort((a, b) => a.z.compareTo(b.z));

  final idx = items.indexWhere((e) => e.id == id);
  if (idx == -1) return;
  final target = idx + delta;
  if (target < 0 || target >= items.length) return;
  final moved = items.removeAt(idx);
  items.insert(target, moved);

  final zMap = <String, int>{
    for (int i = 0; i < items.length; i++) items[i].id: i,
  };
  HapticFeedback.selectionClick();
  ref.read(reelTimelineProvider.notifier).updateProject(
        proj.copyWith(
          overlayTracks: [
            for (final o in proj.overlayTracks)
              zMap.containsKey(o.id) ? o.copyWith(zIndex: zMap[o.id]!) : o,
          ],
          stickerLayers: [
            for (final s in proj.stickerLayers)
              zMap.containsKey(s.id) ? s.copyWith(zIndex: zMap[s.id]!) : s,
          ],
          textLayers: [
            for (final t in proj.textLayers)
              zMap.containsKey(t.id) ? t.copyWith(zIndex: zMap[t.id]!) : t,
          ],
        ),
      );
}

void _clearSelection(WidgetRef ref) {
  ref.read(selectionProvider.notifier).clear();
  ref.read(reelTimelineProvider.notifier).select(null);
}

// ── Canvas (no object selected) ────────────────────────────────────────────

class _CanvasProperties extends ConsumerWidget {
  const _CanvasProperties();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(filterProvider);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _propHeader(
            icon: Icons.aspect_ratio_rounded,
            title: 'Canvas',
            subtitle: 'Tap any object to edit',
          ),
          const Text(
            'Quick Filters',
            style: TextStyle(color: Colors.white54, fontSize: 10.5),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: ReelFilter.all.map((f) {
              final sel = filter.id == f.id;
              return ChoiceChip(
                label: Text(f.name, style: const TextStyle(fontSize: 10.5)),
                selected: sel,
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  ref.read(filterProvider.notifier).select(f.id);
                },
                visualDensity: VisualDensity.compact,
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

// ── Video Clip ─────────────────────────────────────────────────────────────

class _ClipProperties extends ConsumerStatefulWidget {
  final String id;
  const _ClipProperties({required this.id});

  @override
  ConsumerState<_ClipProperties> createState() => _ClipPropertiesState();
}

class _ClipPropertiesState extends ConsumerState<_ClipProperties> {
  bool _unlinking = false;

  String get id => widget.id;

  String? _buildAtempoFilter(double speed) {
    if ((speed - 1.0).abs() < 0.01) return null;
    var remaining = speed.clamp(0.25, 4.0);
    final parts = <String>[];
    while (remaining > 2.0) {
      parts.add('atempo=2.0');
      remaining /= 2.0;
    }
    while (remaining < 0.5) {
      parts.add('atempo=0.5');
      remaining /= 0.5;
    }
    parts.add('atempo=${remaining.toStringAsFixed(3)}');
    return parts.join(',');
  }

  Future<void> _unlinkAudio(ReelVideoTrack clip) async {
    if (_unlinking) return;
    if (clip.sourcePath.isEmpty || !File(clip.sourcePath).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Video file not found.')),
      );
      return;
    }
    final rawDurMs = (clip.trimEnd - clip.trimStart).inMilliseconds;
    if (rawDurMs <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Clip duration is invalid.')),
      );
      return;
    }

    setState(() => _unlinking = true);
    try {
      final dir = await getTemporaryDirectory();
      final outDir = Directory('${dir.path}/reel_audio_unlink');
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outPath =
          '${outDir.path}/unlink_${DateTime.now().microsecondsSinceEpoch}.m4a';

      final startSec = (clip.trimStart.inMilliseconds / 1000.0).toStringAsFixed(3);
      final durSec = (rawDurMs / 1000.0).toStringAsFixed(3);
      final args = <String>[
        '-y',
        '-ss', startSec,
        '-t', durSec,
        '-i', clip.sourcePath,
        '-vn',
      ];
      final atempo = _buildAtempoFilter(clip.speed);
      if (atempo != null) {
        args.addAll(['-af', atempo]);
      }
      args.addAll(['-c:a', 'aac', '-b:a', '192k', outPath]);

      final session = await FFmpegKit.executeWithArguments(args);
      final rc = await session.getReturnCode();
      final outFile = File(outPath);
      final ok = ReturnCode.isSuccess(rc) &&
          await outFile.exists() &&
          await outFile.length() > 0;

      if (!mounted) return;
      if (!ok) {
        if (await outFile.exists()) {
          try {
            await outFile.delete();
          } catch (_) {}
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No audio track found in this video.'),
          ),
        );
        return;
      }

      final tl = ref.read(reelTimelineProvider.notifier);
      final latestProj = tl.project;
      if (latestProj == null) return;
      final updatedVideos = latestProj.videoTracks
          .map((v) => v.id == clip.id ? v.copyWith(mute: true) : v)
          .toList();
      final newTrack = ReelAudioTrack(
        id: 'unlink_${DateTime.now().microsecondsSinceEpoch}',
        sourcePath: outPath,
        startTime: clip.startTime,
        trimStart: Duration.zero,
        trimEnd: clip.trimmedDuration,
        volume: clip.volume,
      );
      tl.updateProject(
        latestProj.copyWith(
          videoTracks: updatedVideos,
          audioTracks: [...latestProj.audioTracks, newTrack],
        ),
      );
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Audio unlinked to timeline!'),
          duration: Duration(milliseconds: 1600),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unlink failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _unlinking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final proj = ref.watch(overlayProvider) ??
        ref.read(reelTimelineProvider.notifier).project;
    final clip = proj?.videoTracks.where((e) => e.id == id).firstOrNull;
    if (clip == null) {
      return const Text(
        'Clip not found',
        style: TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final tl = ref.read(reelTimelineProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _propHeader(
          icon: Icons.movie_rounded,
          title: 'Video Clip',
          subtitle:
              '${(clip.trimmedDuration.inMilliseconds / 1000).toStringAsFixed(1)}s',
          onDelete: () {
            tl.deleteClip(id);
            _clearSelection(ref);
          },
        ),
        _compactSlider(
          context,
          label: 'Speed',
          value: clip.speed,
          min: 0.25,
          max: 4.0,
          format: (v) => '${v.toStringAsFixed(2)}×',
          onChanged: (v) => tl.updateSpeed(id, v),
        ),
        _compactSlider(
          context,
          label: 'Volume',
          value: clip.volume,
          min: 0,
          max: 2.0,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => tl.updateVolume(id, v),
        ),
        const SizedBox(height: 6),
        if (_unlinking)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: LinearProgressIndicator(minHeight: 2.5),
          ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            _chip('Flip H', clip.flipH, () => tl.updateFlip(id, flipH: !clip.flipH)),
            _chip('Flip V', clip.flipV, () => tl.updateFlip(id, flipV: !clip.flipV)),
            _chip('Mute', clip.mute, () => tl.updateMute(id, !clip.mute)),
            ActionChip(
              avatar: const Icon(Icons.link_off_rounded, size: 14),
              label: Text(
                _unlinking ? 'Unlinking...' : 'Unlink Audio',
                style: const TextStyle(fontSize: 10),
              ),
              onPressed: _unlinking ? null : () => _unlinkAudio(clip),
              visualDensity: VisualDensity.compact,
            ),
            for (final d in const [0, 90, 180, 270])
              _chip(
                '$d°',
                clip.rotation % 360 == d.toDouble(),
                () => tl.updateRotation(id, d.toDouble()),
              ),
          ],
        ),
      ],
    );
  }

  Widget _chip(String label, bool sel, VoidCallback onTap) => ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 10)),
        selected: sel,
        onSelected: (_) {
          HapticFeedback.selectionClick();
          onTap();
        },
        visualDensity: VisualDensity.compact,
      );
}

// ── Text Layer ─────────────────────────────────────────────────────────────

class _TextProperties extends ConsumerWidget {
  final String id;
  const _TextProperties({required this.id});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final proj = ref.watch(overlayProvider);
    final t = proj?.textLayers.where((e) => e.id == id).firstOrNull;
    if (t == null) {
      return const Text(
        'Text not found',
        style: TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final ov = ref.read(overlayProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _propHeader(
          icon: Icons.title_rounded,
          title: 'Text',
          subtitle: t.text.trim(),
          onMoveUp: () => _nudgeLayerZ(ref, id, 1),
          onMoveDown: () => _nudgeLayerZ(ref, id, -1),
          onDelete: () {
            ov.deleteText(id);
            _clearSelection(ref);
          },
        ),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () => showTextSheet(context, ref, existing: t),
              icon: const Icon(Icons.edit_rounded, size: 13),
              label: const Text('Edit / Presets', style: TextStyle(fontSize: 10.5)),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white70,
                side: const BorderSide(color: Colors.white24),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
            ),
            const SizedBox(width: 6),
            FilterChip(
              label: const Text('B', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
              selected: t.bold,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => ov.updateText(id, bold: v),
            ),
            const SizedBox(width: 4),
            FilterChip(
              label: const Text('I', style: TextStyle(fontStyle: FontStyle.italic, fontSize: 11)),
              selected: t.italic,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => ov.updateText(id, italic: v),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 28,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: ReelTextPreset.all.length,
            separatorBuilder: (_, __) => const SizedBox(width: 5),
            itemBuilder: (_, i) {
              final p = ReelTextPreset.all[i];
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  ov.updateText(
                    id,
                    fontSize: p.fontSize,
                    fontFamily: p.fontFamily,
                    color: p.color,
                    bgColor: p.bgColor,
                    bold: p.bold,
                    italic: p.italic,
                    letterSpacing: p.letterSpacing,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: p.bgColor != 0
                        ? Color(p.bgColor)
                        : const Color(0xFF1A1A22),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Text(
                    p.name,
                    style: TextStyle(
                      color: Color(p.color),
                      fontSize: 10,
                      fontWeight: p.bold ? FontWeight.bold : FontWeight.w500,
                      fontStyle: p.italic ? FontStyle.italic : FontStyle.normal,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 4),
        _compactSlider(
          context,
          label: 'Scale',
          value: t.scale,
          min: 0.2,
          max: 5.0,
          format: (v) => '${v.toStringAsFixed(1)}×',
          onChanged: (v) => ov.updateText(id, scale: v),
        ),
        _compactSlider(
          context,
          label: 'Rotate',
          value: t.rotation,
          min: -180,
          max: 180,
          format: (v) => '${v.round()}°',
          onChanged: (v) => ov.updateText(id, rotation: v),
        ),
        _compactSlider(
          context,
          label: 'Opacity',
          value: t.opacity,
          min: 0,
          max: 1,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => ov.updateText(id, opacity: v),
        ),
      ],
    );
  }
}

// ── Sticker ────────────────────────────────────────────────────────────────

class _StickerProperties extends ConsumerWidget {
  final String id;
  const _StickerProperties({required this.id});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final proj = ref.watch(overlayProvider);
    final s = proj?.stickerLayers.where((e) => e.id == id).firstOrNull;
    if (s == null) {
      return const Text(
        'Sticker not found',
        style: TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final ov = ref.read(overlayProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _propHeader(
          icon: Icons.sticky_note_2_outlined,
          title: 'Sticker',
          subtitle: s.asset.split('/').last.replaceAll('.png', ''),
          onMoveUp: () => _nudgeLayerZ(ref, id, 1),
          onMoveDown: () => _nudgeLayerZ(ref, id, -1),
          onDelete: () {
            ov.deleteSticker(id);
            _clearSelection(ref);
          },
        ),
        OutlinedButton.icon(
          onPressed: () => _replaceSticker(context, ref),
          icon: const Icon(Icons.swap_horiz_rounded, size: 13),
          label: const Text('Replace Sticker', style: TextStyle(fontSize: 10.5)),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white70,
            side: const BorderSide(color: Colors.white24),
            visualDensity: VisualDensity.compact,
          ),
        ),
        const SizedBox(height: 4),
        _compactSlider(
          context,
          label: 'Scale',
          value: s.scale,
          min: 0.2,
          max: 5.0,
          format: (v) => '${v.toStringAsFixed(1)}×',
          onChanged: (v) => ov.updateSticker(id, scale: v),
        ),
        _compactSlider(
          context,
          label: 'Rotate',
          value: s.rotation,
          min: -180,
          max: 180,
          format: (v) => '${v.round()}°',
          onChanged: (v) => ov.updateSticker(id, rotation: v),
        ),
        _compactSlider(
          context,
          label: 'Opacity',
          value: s.opacity,
          min: 0,
          max: 1,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => ov.updateSticker(id, opacity: v),
        ),
      ],
    );
  }

  Future<void> _replaceSticker(BuildContext context, WidgetRef ref) async {
    final asset = await showLocalStickersSheet(context);
    if (asset != null) {
      ref.read(overlayProvider.notifier).replaceSticker(id, asset);
    }
  }
}

// ── Image Overlay ──────────────────────────────────────────────────────────

class _OverlayProperties extends ConsumerStatefulWidget {
  final String id;
  const _OverlayProperties({required this.id});

  @override
  ConsumerState<_OverlayProperties> createState() => _OverlayPropertiesState();
}

class _OverlayPropertiesState extends ConsumerState<_OverlayProperties> {
  bool _busy = false;
  String? _status;

  Future<String> _nextImageOutput(String tag) async {
    final dir = await getTemporaryDirectory();
    final outDir = Directory('${dir.path}/reel_image_fx');
    if (!await outDir.exists()) await outDir.create(recursive: true);
    return '${outDir.path}/${tag}_${DateTime.now().microsecondsSinceEpoch}.png';
  }

  Future<void> _applyImageFx(
    String label,
    String sourcePath,
    Future<AiTaskResult<String>> Function(String outPath) task,
  ) async {
    if (_busy || sourcePath.isEmpty) return;
    setState(() {
      _busy = true;
      _status = label;
    });
    try {
      final outPath = await _nextImageOutput(label.toLowerCase().replaceAll(' ', '_'));
      final res = await task(outPath);
      if (!mounted) return;
      if (!res.success || res.data == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res.error ?? '$label failed')),
        );
        return;
      }
      ref.read(overlayProvider.notifier).replaceOverlay(widget.id, res.data!);
      HapticFeedback.selectionClick();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label applied'),
          duration: const Duration(milliseconds: 1400),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _removeBackground() async {
    if (_busy) return;
    final source = (ref.read(overlayProvider)?.overlayTracks ?? const [])
        .where((e) => e.id == widget.id)
        .firstOrNull;
    final sourcePath = source?.imagePath ?? '';
    if (sourcePath.isEmpty || !File(sourcePath).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select an image overlay first.')),
      );
      return;
    }
    final modelPath = await AiModelManager.instance
        .getLocalPathIfDownloaded('bg_removal_u2netp');
    if (!mounted) return;
    if (modelPath == null || !File(modelPath).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Download Background Removal (U²-Net Lite) in Settings → AI Models.',
          ),
        ),
      );
      return;
    }

    setState(() {
      _busy = true;
      _status = 'Removing background';
    });
    try {
      final bytes = await File(sourcePath).readAsBytes();
      final png = await VisionOnnxService.instance.removeBackground(
        bytes,
        modelPath,
      );
      if (!mounted) return;
      final outPath = await _nextImageOutput('remove_bg');
      await File(outPath).writeAsBytes(Uint8List.fromList(png), flush: true);
      if (!mounted) return;
      ref.read(overlayProvider.notifier).replaceOverlay(widget.id, outPath);
      HapticFeedback.selectionClick();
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
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _showColorBalanceDialog(String sourcePath) async {
    double r = 0, g = 0, b = 0;
    final apply = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: const Color(0xFF1A1A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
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
                  'Color Balance',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                _compactSlider(
                  ctx,
                  label: 'Red',
                  value: r,
                  min: -0.5,
                  max: 0.5,
                  onChanged: (v) => setSheet(() => r = v),
                ),
                _compactSlider(
                  ctx,
                  label: 'Green',
                  value: g,
                  min: -0.5,
                  max: 0.5,
                  onChanged: (v) => setSheet(() => g = v),
                ),
                _compactSlider(
                  ctx,
                  label: 'Blue',
                  value: b,
                  min: -0.5,
                  max: 0.5,
                  onChanged: (v) => setSheet(() => b = v),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Apply'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (apply == true && mounted) {
      await _applyImageFx(
        'Color Balance',
        sourcePath,
        (out) => AiMediaService.instance.colorBalanceImage(
          inputPath: sourcePath,
          outputPath: out,
          r: r,
          g: g,
          b: b,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final proj = ref.watch(overlayProvider);
    final o = proj?.overlayTracks.where((e) => e.id == widget.id).firstOrNull;
    if (o == null) {
      return const Text(
        'Image not found',
        style: TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final ov = ref.read(overlayProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _propHeader(
          icon: Icons.image_outlined,
          title: 'Image',
          subtitle: _busy
              ? (_status ?? 'Working...')
              : (o.imagePath.isEmpty
                  ? ''
                  : o.imagePath.split(RegExp(r'[/\\]')).last),
          onMoveUp: () => _nudgeLayerZ(ref, widget.id, 1),
          onMoveDown: () => _nudgeLayerZ(ref, widget.id, -1),
          onDelete: () {
            ov.deleteOverlay(widget.id);
            _clearSelection(ref);
          },
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: LinearProgressIndicator(minHeight: 2.5),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _fxChip(
                Icons.swap_horiz_rounded,
                'Replace',
                () => showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => ReelImageSheet(replaceId: widget.id),
                ),
              ),
              const SizedBox(width: 6),
              _fxChip(Icons.auto_fix_high_rounded, 'Remove BG', _removeBackground),
              const SizedBox(width: 6),
              _fxChip(
                Icons.auto_awesome_rounded,
                'Auto Tone',
                () => _applyImageFx(
                  'Auto Tone',
                  o.imagePath,
                  (out) => AiMediaService.instance.autoToneImage(
                    inputPath: o.imagePath,
                    outputPath: out,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _fxChip(
                Icons.blur_off_rounded,
                'Denoise',
                () => _applyImageFx(
                  'Denoise',
                  o.imagePath,
                  (out) => AiMediaService.instance.denoiseImage(
                    inputPath: o.imagePath,
                    outputPath: out,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _fxChip(
                Icons.tune_rounded,
                'Color Bal.',
                () => _showColorBalanceDialog(o.imagePath),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        _compactSlider(
          context,
          label: 'Scale',
          value: o.scale,
          min: 0.2,
          max: 5.0,
          format: (v) => '${v.toStringAsFixed(1)}×',
          onChanged: (v) => ov.updateOverlay(widget.id, scale: v),
        ),
        _compactSlider(
          context,
          label: 'Rotate',
          value: o.rotation,
          min: -180,
          max: 180,
          format: (v) => '${v.round()}°',
          onChanged: (v) => ov.updateOverlay(widget.id, rotation: v),
        ),
        _compactSlider(
          context,
          label: 'Opacity',
          value: o.opacity,
          min: 0,
          max: 1,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => ov.updateOverlay(widget.id, opacity: v),
        ),
      ],
    );
  }

  Widget _fxChip(IconData icon, String label, VoidCallback onTap) =>
      OutlinedButton.icon(
        onPressed: _busy ? null : onTap,
        icon: Icon(icon, size: 13),
        label: Text(label, style: const TextStyle(fontSize: 10)),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white70,
          side: const BorderSide(color: Colors.white24),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        ),
      );
}

// ── Audio Track ────────────────────────────────────────────────────────────

class _AudioProperties extends ConsumerStatefulWidget {
  final String id;
  const _AudioProperties({required this.id});

  @override
  ConsumerState<_AudioProperties> createState() => _AudioPropertiesState();
}

class _AudioPropertiesState extends ConsumerState<_AudioProperties> {
  bool _busy = false;
  String? _status;

  Future<void> _applyAudioFx(
    String label,
    ReelAudioTrack track,
    Future<AiTaskResult<String>> Function(String outPath) task,
  ) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = label;
    });
    try {
      final dir = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final outDir = Directory('${dir.path}/ai_audio');
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outPath =
          '${outDir.path}/fx_${DateTime.now().microsecondsSinceEpoch}.m4a';

      final res = await task(outPath);
      if (!mounted) return;
      if (!res.success || res.data == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res.error ?? '$label failed')),
        );
        return;
      }

      // Replace the track's sourcePath cleanly while keeping timing & volume.
      final tl = ref.read(reelTimelineProvider.notifier);
      final proj = tl.project;
      if (proj == null) return;
      final updatedTracks = [
        for (final a in proj.audioTracks)
          a.id == track.id
              ? ReelAudioTrack(
                  id: a.id,
                  sourcePath: res.data!,
                  startTime: a.startTime,
                  trimStart: a.trimStart,
                  trimEnd: a.trimEnd,
                  volume: a.volume,
                  mute: a.mute,
                  fadeIn: a.fadeIn,
                  fadeOut: a.fadeOut,
                )
              : a,
      ];
      tl.updateProject(proj.copyWith(audioTracks: updatedTracks));
      HapticFeedback.selectionClick();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label applied!'),
          duration: const Duration(milliseconds: 1600),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final proj = ref.watch(audioProvider);
    final a = proj?.audioTracks.where((e) => e.id == widget.id).firstOrNull;
    if (a == null) {
      return const Text(
        'Audio not found',
        style: TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final audio = ref.read(audioProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _propHeader(
          icon: Icons.music_note_rounded,
          title: 'Audio',
          subtitle: _busy
              ? (_status ?? 'Working...')
              : a.sourcePath.split(RegExp(r'[/\\]')).last,
          onDelete: () {
            audio.remove(widget.id);
            _clearSelection(ref);
          },
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: LinearProgressIndicator(minHeight: 2.5),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _applyAudioFx(
                          'Noise Removal',
                          a,
                          (out) => AiMediaService.instance.denoiseVideoAudio(
                            videoPath: a.sourcePath,
                            outputM4aPath: out,
                          ),
                        ),
                icon: const Icon(Icons.graphic_eq_rounded, size: 13),
                label: const Text('Remove Noise', style: TextStyle(fontSize: 10.5)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _applyAudioFx(
                          'Voice Enhancer',
                          a,
                          (out) => AiMediaService.instance.enhanceVoiceAudio(
                            inputPath: a.sourcePath,
                            outputM4aPath: out,
                          ),
                        ),
                icon: const Icon(Icons.spatial_audio_off_rounded, size: 13),
                label: const Text('Auto Voice Enhance',
                    style: TextStyle(fontSize: 10.5)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        _compactSlider(
          context,
          label: 'Volume',
          value: a.volume,
          min: 0,
          max: 2.0,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => audio.updateVolume(widget.id, v),
        ),
        const SizedBox(height: 2),
        Text(
          'Range: ${(a.trimStart.inMilliseconds / 1000).toStringAsFixed(1)}s – ${(a.trimEnd.inMilliseconds / 1000).toStringAsFixed(1)}s',
          style: const TextStyle(color: Colors.white38, fontSize: 10),
        ),
      ],
    );
  }
}
