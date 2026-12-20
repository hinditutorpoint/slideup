import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../models/canvas_preset.dart';
import '../../models/reel_project.dart';
import '../../providers/autosave_provider.dart';
import '../../providers/canvas_provider.dart';
import '../../providers/timeline_provider.dart';

const _kSurfaceElevated = Color(0xFF1A1A22);
const _kBorder = Color(0x18FFFFFF);
const _kAccent = Color(0xFF5B8CFF);
const _kDanger = Color(0xFFEF4444);

Future<void> showReelProjectsSheet(
  BuildContext context,
  WidgetRef ref, {
  required Future<void> Function(ReelProject project) onOpenProject,
  required Future<void> Function() onClearWorkspace,
}) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: _kSurfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => _ReelProjectsSheet(
      onOpenProject: onOpenProject,
      onClearWorkspace: onClearWorkspace,
    ),
  );
}

enum _ProjTab { saved, recent, exported }

class _ReelProjectsSheet extends ConsumerStatefulWidget {
  final Future<void> Function(ReelProject project) onOpenProject;
  final Future<void> Function() onClearWorkspace;
  const _ReelProjectsSheet({
    required this.onOpenProject,
    required this.onClearWorkspace,
  });

  @override
  ConsumerState<_ReelProjectsSheet> createState() => _ReelProjectsSheetState();
}

class _ReelProjectsSheetState extends ConsumerState<_ReelProjectsSheet> {
  _ProjTab _tab = _ProjTab.saved;
  List<ReelProject> _saved = const [];
  List<ReelProject> _recent = const [];
  List<File> _exported = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final repo = ref.read(reelProjectRepositoryProvider);
      final all = repo.loadAll();
      final recentIds = repo.recentIds();
      final byId = {for (final p in all) p.id: p};
      final recent = [
        for (final id in recentIds)
          if (byId.containsKey(id)) byId[id]!,
      ];

      final files = <File>[];
      try {
        final dir = await getExternalStorageDirectory() ??
            await getApplicationDocumentsDirectory();
        final exportsDir = Directory('${dir.path}/exports');
        if (await exportsDir.exists()) {
          for (final e in exportsDir.listSync()) {
            if (e is File && e.path.toLowerCase().endsWith('.mp4')) {
              files.add(e);
            }
          }
          files.sort((a, b) =>
              b.statSync().modified.compareTo(a.statSync().modified));
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _saved = all;
        _recent = recent;
        _exported = files;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  ReelProject? _currentWithCanvas() {
    final p = ref.read(reelTimelineProvider.notifier).project;
    if (p == null) return null;
    final CanvasConfig canvas = ref.read(canvasProvider).config;
    return p.copyWith(canvas: canvas, modifiedAt: DateTime.now());
  }

  Future<void> _save() async {
    final p = _currentWithCanvas();
    if (p == null) {
      _toast('Nothing to save yet.');
      return;
    }
    try {
      final repo = ref.read(reelProjectRepositoryProvider);
      await repo.save(p);
      ref.read(reelTimelineProvider.notifier).updateProject(p);
      // The project is now safely on disk: drop the crash-recovery snapshot
      // (and the debounce that would rewrite it 800 ms later).
      ref.read(autosaveProvider).cancelPending();
      await repo.clearAutosave(p.id);
      _toast('Saved "${p.name}"');
      await _refresh();
    } catch (e) {
      _toast('Save failed: $e');
    }
  }

  Future<void> _saveAs() async {
    final p = _currentWithCanvas();
    if (p == null) {
      _toast('Nothing to save yet.');
      return;
    }
    final ctrl = TextEditingController(text: '${p.name} Copy');
    String? name;
    try {
      name = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _kSurfaceElevated,
          title: const Text('Save Project As',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          content: TextField(
            controller: ctrl,
            style: const TextStyle(color: Colors.white, fontSize: 13),
            decoration: const InputDecoration(
              labelText: 'Project Name',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final v = ctrl.text.trim();
                if (v.isEmpty) return;
                Navigator.pop(ctx, v);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }
    if (name == null || !mounted) return;
    try {
      final copy = p.copyWith(
        id: 'proj_${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        createdAt: DateTime.now(),
        modifiedAt: DateTime.now(),
      );
      await ref.read(reelProjectRepositoryProvider).save(copy);
      ref.read(reelTimelineProvider.notifier).updateProject(copy);
      _toast('Saved as "$name"');
      await _refresh();
    } catch (e) {
      _toast('Save As failed: $e');
    }
  }

  Future<void> _deleteProject(ReelProject p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kSurfaceElevated,
        title: const Text('Delete Project?',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          'Delete "${p.name}" from saved projects?',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _kDanger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(reelProjectRepositoryProvider).delete(p.id);
    await _refresh();
  }

  Future<void> _clearWorkspace() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kSurfaceElevated,
        title: const Text('Clear Workspace?',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: const Text(
          'This clears all clips and layers from the current editor session.',
          style: TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _kDanger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.onClearWorkspace();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _deleteExported(File f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kSurfaceElevated,
        title: const Text('Delete Exported Video?',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          f.path.split(RegExp(r'[/\\]')).last,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _kDanger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
    await _refresh();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  String _fmtDate(DateTime d) =>
      '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      expand: false,
      builder: (ctx, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
            child: Row(
              children: [
                const Icon(Icons.folder_outlined, color: _kAccent, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Projects',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white70),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          // Quick actions: Save / Save As / Clear
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _save,
                    icon: const Icon(Icons.save_rounded, size: 15),
                    label: const Text('Save', style: TextStyle(fontSize: 12)),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _saveAs,
                    icon: const Icon(Icons.save_as_rounded, size: 15),
                    label:
                        const Text('Save As', style: TextStyle(fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  onPressed: _clearWorkspace,
                  icon: const Icon(Icons.clear_all_rounded,
                      size: 15, color: _kDanger),
                  label: const Text('Clear',
                      style: TextStyle(fontSize: 12, color: _kDanger)),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: _kDanger),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Tabs: Saved / Recent / Exported
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                _tabChip(_ProjTab.saved, 'Saved (${_saved.length})'),
                const SizedBox(width: 6),
                _tabChip(_ProjTab.recent, 'Recent (${_recent.length})'),
                const SizedBox(width: 6),
                _tabChip(_ProjTab.exported, 'Exported (${_exported.length})'),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1, color: _kBorder),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : switch (_tab) {
                    _ProjTab.saved => _projectList(_saved, scrollCtrl,
                        'No saved projects yet.'),
                    _ProjTab.recent => _projectList(_recent, scrollCtrl,
                        'No recent projects yet.'),
                    _ProjTab.exported => _exportedList(scrollCtrl),
                  },
          ),
        ],
      ),
    );
  }

  Widget _tabChip(_ProjTab t, String label) {
    final sel = _tab == t;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 10.5)),
      selected: sel,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _tab = t),
    );
  }

  Widget _projectList(
    List<ReelProject> list,
    ScrollController scrollCtrl,
    String emptyMsg,
  ) {
    if (list.isEmpty) {
      return Center(
        child: Text(emptyMsg, style: const TextStyle(color: Colors.white38)),
      );
    }
    return ListView.separated(
      controller: scrollCtrl,
      padding: const EdgeInsets.all(12),
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final p = list[i];
        return ListTile(
          dense: true,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: const BorderSide(color: _kBorder),
          ),
          tileColor: Colors.black26,
          leading: const Icon(Icons.movie_edit, color: _kAccent, size: 22),
          title: Text(
            p.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
          subtitle: Text(
            '${p.videoTracks.length} clips · ${_fmtDate(p.modifiedAt)}',
            style: const TextStyle(color: Colors.white38, fontSize: 10.5),
          ),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline, color: _kDanger, size: 18),
            onPressed: () => _deleteProject(p),
          ),
          onTap: () async {
            Navigator.pop(context);
            await widget.onOpenProject(p);
          },
        );
      },
    );
  }

  Widget _exportedList(ScrollController scrollCtrl) {
    if (_exported.isEmpty) {
      return const Center(
        child: Text('No exported videos yet.',
            style: TextStyle(color: Colors.white38)),
      );
    }
    return ListView.separated(
      controller: scrollCtrl,
      padding: const EdgeInsets.all(12),
      itemCount: _exported.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final f = _exported[i];
        final stat = f.statSync();
        final mb = (stat.size / (1024 * 1024)).toStringAsFixed(1);
        final name = f.path.split(RegExp(r'[/\\]')).last;
        return ListTile(
          dense: true,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: const BorderSide(color: _kBorder),
          ),
          tileColor: Colors.black26,
          leading: const Icon(Icons.video_file_outlined,
              color: Colors.greenAccent, size: 22),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 12.5),
          ),
          subtitle: Text(
            '$mb MB · ${_fmtDate(stat.modified)}',
            style: const TextStyle(color: Colors.white38, fontSize: 10.5),
          ),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline, color: _kDanger, size: 18),
            onPressed: () => _deleteExported(f),
          ),
          onTap: () => OpenFilex.open(f.path),
        );
      },
    );
  }
}
