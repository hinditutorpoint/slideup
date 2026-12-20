import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/reel_project.dart';
import '../../models/text_preset.dart';
import '../../providers/overlay_provider.dart';
import '../../providers/timeline_provider.dart';

Future<void> showTextSheet(
  BuildContext context,
  WidgetRef ref, {
  ReelTextLayer? existing,
}) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: const Color(0xFF1A1A22),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => TextSheet(existing: existing),
  );
}

class TextSheet extends ConsumerStatefulWidget {
  final ReelTextLayer? existing;
  const TextSheet({super.key, this.existing});

  @override
  ConsumerState<TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends ConsumerState<TextSheet> {
  late TextEditingController ctrl;
  double fontSize = 26;
  int color = 0xFFFFFFFF;
  int bgColor = 0x00000000;
  String fontFamily = 'Roboto';
  bool bold = true;
  bool italic = false;
  double letterSpacing = 0;
  String? selectedPresetId;

  static const _textColors = <int>[
    0xFFFFFFFF,
    0xFF111111,
    0xFFFFEB3B,
    0xFFFF4081,
    0xFF00E5FF,
    0xFFFF9100,
    0xFF5B8CFF,
    0xFF10B981,
  ];

  static const _bgColors = <int>[
    0x00000000, // none
    0xCC000000,
    0xFFFFFFFF,
    0xFFFFEB3B,
    0xFF5B8CFF,
    0xCC6D1B1B,
    0xCC065F46,
    0x991A0010,
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    ctrl = TextEditingController(text: e?.text ?? 'Hello Reel');
    fontSize = e?.fontSize ?? 26;
    color = e?.color ?? 0xFFFFFFFF;
    bgColor = e?.bgColor ?? 0x00000000;
    fontFamily = e?.fontFamily ?? 'Roboto';
    bold = e?.bold ?? true;
    italic = e?.italic ?? false;
    letterSpacing = e?.letterSpacing ?? 0;
  }

  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  void _applyPreset(ReelTextPreset p) {
    HapticFeedback.selectionClick();
    setState(() {
      selectedPresetId = p.id;
      fontSize = p.fontSize;
      fontFamily = p.fontFamily;
      color = p.color;
      bgColor = p.bgColor;
      bold = p.bold;
      italic = p.italic;
      letterSpacing = p.letterSpacing;
    });
  }

  void _save() {
    final txt = ctrl.text.trim();
    if (txt.isEmpty) return;
    final ov = ref.read(overlayProvider.notifier);

    if (widget.existing == null) {
      final proj = ref.read(reelTimelineProvider.notifier).project;
      final pos = ref.read(reelTimelineProvider).currentPosition;
      final total = proj?.computedDuration ?? const Duration(seconds: 10);
      final candidateEnd = pos + const Duration(seconds: 5);
      final end = candidateEnd <= total ? candidateEnd : total;
      final maxZ = proj == null
          ? 0
          : [
              0,
              for (final o in proj.overlayTracks) o.zIndex,
              for (final s in proj.stickerLayers) s.zIndex,
              for (final t in proj.textLayers) t.zIndex,
            ].reduce(math.max);

      ov.addText(
        ReelTextLayer(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          text: txt,
          startTime: pos,
          endTime: end > pos ? end : pos + const Duration(seconds: 3),
          fontSize: fontSize,
          fontFamily: fontFamily,
          color: color,
          bgColor: bgColor,
          bold: bold,
          italic: italic,
          letterSpacing: letterSpacing,
          zIndex: maxZ + 1,
        ),
      );
    } else {
      ov.updateText(
        widget.existing!.id,
        text: txt,
        fontSize: fontSize,
        color: color,
        bgColor: bgColor,
        fontFamily: fontFamily,
        bold: bold,
        italic: italic,
        letterSpacing: letterSpacing,
      );
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final previewText = ctrl.text.trim().isEmpty ? 'Preview' : ctrl.text.trim();

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      expand: false,
      builder: (ctx, scrollCtrl) {
        return SingleChildScrollView(
          controller: scrollCtrl,
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.existing == null ? 'Add Text' : 'Edit Text',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70),
                      onPressed: () => Navigator.pop(ctx),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                // Live styled preview
                Container(
                  height: 76,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D0D12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: bgColor != 0
                        ? BoxDecoration(
                            color: Color(bgColor),
                            borderRadius: BorderRadius.circular(6),
                          )
                        : null,
                    child: Text(
                      previewText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Color(color),
                        fontSize: fontSize.clamp(14.0, 30.0),
                        fontFamily: fontFamily,
                        fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                        fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                        letterSpacing: letterSpacing,
                        shadows: const [
                          Shadow(
                            color: Colors.black54,
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // Design Presets strip
                const Text(
                  'Design Presets',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 52,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: ReelTextPreset.all.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final p = ReelTextPreset.all[i];
                      final isSel = selectedPresetId == p.id;
                      return GestureDetector(
                        onTap: () => _applyPreset(p),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF101018),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isSel
                                  ? const Color(0xFF5B8CFF)
                                  : Colors.white12,
                              width: isSel ? 1.8 : 1,
                            ),
                          ),
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: p.bgColor != 0
                                  ? BoxDecoration(
                                      color: Color(p.bgColor),
                                      borderRadius: BorderRadius.circular(4),
                                    )
                                  : null,
                              child: Text(
                                p.name,
                                style: TextStyle(
                                  color: Color(p.color),
                                  fontSize: 12,
                                  fontFamily: p.fontFamily,
                                  fontWeight:
                                      p.bold ? FontWeight.bold : FontWeight.w500,
                                  fontStyle: p.italic
                                      ? FontStyle.italic
                                      : FontStyle.normal,
                                  letterSpacing: p.letterSpacing * 0.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: const InputDecoration(
                    labelText: 'Text',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 2,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text(
                      'Size ${fontSize.round()}',
                      style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                    ),
                    Expanded(
                      child: Slider(
                        value: fontSize.clamp(10, 64),
                        min: 10,
                        max: 64,
                        divisions: 27,
                        onChanged: (v) => setState(() {
                          fontSize = v;
                          selectedPresetId = null;
                        }),
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final f in const ['Roboto', 'Poppins', 'Montserrat'])
                      ChoiceChip(
                        label: Text(f, style: const TextStyle(fontSize: 11)),
                        selected: fontFamily == f,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() {
                          fontFamily = f;
                          selectedPresetId = null;
                        }),
                      ),
                    FilterChip(
                      label: const Text('B',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      selected: bold,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() {
                        bold = v;
                        selectedPresetId = null;
                      }),
                    ),
                    FilterChip(
                      label: const Text('I',
                          style: TextStyle(fontStyle: FontStyle.italic)),
                      selected: italic,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() {
                        italic = v;
                        selectedPresetId = null;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Text Color',
                  style: TextStyle(color: Colors.white70, fontSize: 11.5),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final c in _textColors)
                      GestureDetector(
                        onTap: () => setState(() {
                          color = c;
                          selectedPresetId = null;
                        }),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: color == c
                                  ? const Color(0xFF5B8CFF)
                                  : Colors.white24,
                              width: color == c ? 2.2 : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Background Box',
                  style: TextStyle(color: Colors.white70, fontSize: 11.5),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final c in _bgColors)
                      GestureDetector(
                        onTap: () => setState(() {
                          bgColor = c;
                          selectedPresetId = null;
                        }),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: c == 0 ? Colors.transparent : Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: bgColor == c
                                  ? const Color(0xFF5B8CFF)
                                  : Colors.white30,
                              width: bgColor == c ? 2.2 : 1,
                            ),
                          ),
                          child: c == 0
                              ? const Icon(Icons.block,
                                  size: 14, color: Colors.white54)
                              : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: _save,
                        child: Text(widget.existing == null ? 'Add' : 'Save'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
