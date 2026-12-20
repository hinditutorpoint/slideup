import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../video_editor/models/video_edit_settings.dart';
import '../../../video_editor/services/pixabay_api_service.dart';
import '../../../video_editor/tabs/music_tab.dart';

const _kSurfaceElevated = Color(0xFF1A1A22);
const _kBorder = Color(0x18FFFFFF);
const _kAccent = Color(0xFF5B8CFF);

enum AssetKind { video, image, audio, sticker }

@immutable
class PickedAsset {
  final AssetKind kind;
  final List<String> paths; // file paths or sticker asset paths
  final List<Duration>? durations;
  const PickedAsset({
    required this.kind,
    required this.paths,
    this.durations,
  });
}

/// Opens the Pixabay Stock Music browser bottom sheet and returns the
/// selected downloaded [MusicTrack] (or null if cancelled).
Future<MusicTrack?> showPixabayMusicSheet(BuildContext context) {
  return showModalBottomSheet<MusicTrack>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => Container(
      height: MediaQuery.of(sheetCtx).size.height * 0.60,
      decoration: const BoxDecoration(
        color: Color(0xFF161622),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: Column(
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 6, bottom: 2),
              width: 32,
              height: 3.5,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  const Icon(
                    Icons.library_music_rounded,
                    color: Color(0xFFE040FB),
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Stock Music',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white70,
                      size: 18,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: () => Navigator.pop(sheetCtx),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: MusicTab(
              selectedMusicPath: null,
              onMusicChanged: (_) {},
              onMusicSelected: (t) {
                final localPath = t.localPath;
                if (localPath == null || localPath.isEmpty) {
                  ScaffoldMessenger.of(sheetCtx).showSnackBar(
                    const SnackBar(
                      content: Text('Download the track first'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                  return;
                }
                Navigator.pop(sheetCtx, t);
              },
            ),
          ),
        ],
      ),
    ),
  );
}

/// Unified Asset Chooser bottom sheet for the Reel Editor — lets the user
/// pick Videos, Images, Audio, or bundled Stickers from a single place.
Future<PickedAsset?> showAssetChooserSheet(BuildContext context) {
  return showModalBottomSheet<PickedAsset>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: _kSurfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => const _AssetChooserSheet(),
  );
}

class _AssetChooserSheet extends StatefulWidget {
  const _AssetChooserSheet();

  @override
  State<_AssetChooserSheet> createState() => _AssetChooserSheetState();
}

class _AssetChooserSheetState extends State<_AssetChooserSheet> {
  static const List<String> _stickers = [
    'assets/stickers/fire.png',
    'assets/stickers/sparkles.png',
    'assets/stickers/star.png',
    'assets/stickers/lightning.png',
    'assets/stickers/hundred.png',
    'assets/stickers/check.png',
    'assets/stickers/party.png',
    'assets/stickers/confetti.png',
    'assets/stickers/rocket.png',
    'assets/stickers/crown.png',
    'assets/stickers/trophy.png',
    'assets/stickers/gem.png',
    'assets/stickers/gift.png',
    'assets/stickers/smile.png',
    'assets/stickers/laugh.png',
    'assets/stickers/love_eyes.png',
    'assets/stickers/star_struck.png',
    'assets/stickers/cool.png',
    'assets/stickers/wink.png',
    'assets/stickers/kiss.png',
    'assets/stickers/halo.png',
    'assets/stickers/mind_blown.png',
    'assets/stickers/thinking.png',
    'assets/stickers/shush.png',
    'assets/stickers/shocked.png',
    'assets/stickers/cry.png',
    'assets/stickers/heart.png',
    'assets/stickers/sparkling_heart.png',
    'assets/stickers/two_hearts.png',
    'assets/stickers/broken_heart.png',
    'assets/stickers/clap.png',
    'assets/stickers/thumbs_up.png',
    'assets/stickers/folded_hands.png',
    'assets/stickers/flex.png',
    'assets/stickers/wave.png',
    'assets/stickers/eyes.png',
    'assets/stickers/music.png',
    'assets/stickers/headphones.png',
    'assets/stickers/camera.png',
    'assets/stickers/rainbow.png',
    'assets/stickers/coffee.png',
  ];

  bool _picking = false;

  Future<void> _pickFiles(AssetKind kind, FileType fileType) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: fileType,
        allowMultiple: true,
      );
      if (!mounted) return;
      if (result == null || result.files.isEmpty) {
        setState(() => _picking = false);
        return;
      }
      final paths = result.files
          .map((f) => f.path)
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList();
      if (paths.isEmpty) {
        setState(() => _picking = false);
        return;
      }
      HapticFeedback.selectionClick();
      Navigator.pop(context, PickedAsset(kind: kind, paths: paths));
    } catch (_) {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _pickPixabayMusic() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final track = await showPixabayMusicSheet(context);
      if (!mounted) return;
      if (track == null ||
          track.localPath == null ||
          track.localPath!.isEmpty) {
        setState(() => _picking = false);
        return;
      }
      HapticFeedback.selectionClick();
      Navigator.pop(
        context,
        PickedAsset(
          kind: AssetKind.audio,
          paths: [track.localPath!],
          durations: [track.duration],
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.88,
      expand: false,
      builder: (ctx, scrollCtrl) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
            child: Row(
              children: [
                const Icon(Icons.perm_media_outlined, color: _kAccent, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Asset Chooser',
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
          // Quick media pickers
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                _pickerCard(
                  icon: Icons.videocam_rounded,
                  label: 'Video',
                  color: const Color(0xFF5B8CFF),
                  onTap: () => _pickFiles(AssetKind.video, FileType.video),
                ),
                const SizedBox(width: 8),
                _pickerCard(
                  icon: Icons.image_rounded,
                  label: 'Image',
                  color: const Color(0xFF06B6D4),
                  onTap: () => _pickFiles(AssetKind.image, FileType.image),
                ),
                const SizedBox(width: 8),
                _pickerCard(
                  icon: Icons.music_note_rounded,
                  label: 'Audio',
                  color: const Color(0xFF10B981),
                  onTap: () => _pickFiles(AssetKind.audio, FileType.audio),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Stock Music (Pixabay)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Material(
              color: const Color(0xFFE040FB).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _picking ? null : _pickPixabayMusic,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFFE040FB).withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.library_music_rounded,
                        color: Color(0xFFE040FB),
                        size: 20,
                      ),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Stock Music',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.white60,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Stickers',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: GridView.builder(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 5,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemCount: _stickers.length,
              itemBuilder: (_, i) {
                final asset = _stickers[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(
                      context,
                      PickedAsset(kind: AssetKind.sticker, paths: [asset]),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _kBorder),
                    ),
                    child: Image.asset(
                      asset,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Icon(
                        Icons.broken_image_outlined,
                        size: 18,
                        color: Colors.white24,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _pickerCard({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _picking ? null : onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color.withValues(alpha: 0.35)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color, size: 22),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact local stickers picker sheet reusing the bundled sticker pack.
Future<String?> showLocalStickersSheet(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: _kSurfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (sheetCtx) => DraggableScrollableSheet(
      initialChildSize: 0.48,
      minChildSize: 0.32,
      maxChildSize: 0.78,
      expand: false,
      builder: (_, scrollCtrl) => Column(
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 6, bottom: 2),
              width: 32,
              height: 3.5,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  const Icon(
                    Icons.sticky_note_2_outlined,
                    color: _kAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Local Stickers',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white70,
                      size: 18,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: () => Navigator.pop(sheetCtx),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: GridView.builder(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 6,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemCount: _AssetChooserSheetState._stickers.length,
              itemBuilder: (_, i) {
                final asset = _AssetChooserSheetState._stickers[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(sheetCtx, asset);
                  },
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _kBorder),
                    ),
                    child: Image.asset(
                      asset,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Icon(
                        Icons.broken_image_outlined,
                        size: 16,
                        color: Colors.white24,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

/// Compact Pixabay Stock Video picker sheet returning a downloaded [StockVideo].
Future<StockVideo?> showPixabayVideoSheet(BuildContext context) {
  return showModalBottomSheet<StockVideo>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _CompactPixabayVideoSheet(),
  );
}

class _CompactPixabayVideoSheet extends StatefulWidget {
  const _CompactPixabayVideoSheet();

  @override
  State<_CompactPixabayVideoSheet> createState() =>
      _CompactPixabayVideoSheetState();
}

class _CompactPixabayVideoSheetState extends State<_CompactPixabayVideoSheet> {
  final _api = PixabayApiService();
  final _searchCtrl = TextEditingController();
  List<StockVideo> _videos = [];
  bool _loading = true;
  String? _downloadingId;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load([String query = '']) async {
    setState(() => _loading = true);
    try {
      final list = await _api.fetchVideos(query: query.trim());
      if (mounted) {
        setState(() {
          _videos = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _select(StockVideo v) async {
    if (_downloadingId != null) return;
    if (v.localPath != null &&
        v.localPath!.isNotEmpty &&
        File(v.localPath!).existsSync()) {
      Navigator.pop(context, v);
      return;
    }
    setState(() {
      _downloadingId = v.id;
      _progress = 0;
    });
    try {
      final dl = await _api.downloadVideoAsset(
        v,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      if (dl != null &&
          dl.localPath != null &&
          File(dl.localPath!).existsSync()) {
        Navigator.pop(context, dl);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Video download failed')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.58,
      decoration: const BoxDecoration(
        color: Color(0xFF161622),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: Column(
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 6, bottom: 2),
              width: 32,
              height: 3.5,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  const Icon(
                    Icons.videocam_rounded,
                    color: _kAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Stock Videos',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white70,
                      size: 18,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    decoration: const InputDecoration(
                      hintText: 'Search Pixabay videos...',
                      hintStyle: TextStyle(color: Colors.white38),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: _load,
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  onPressed: () => _load(_searchCtrl.text),
                  icon: const Icon(Icons.search, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _videos.isEmpty && !_loading
                ? const Center(
                    child: Text(
                      'No videos found',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      childAspectRatio: 1.2,
                    ),
                    itemCount: _videos.length,
                    itemBuilder: (_, i) {
                      final v = _videos[i];
                      final dl = _downloadingId == v.id;
                      final done = v.isDownloaded ||
                          (v.localPath != null &&
                              File(v.localPath!).existsSync());
                      return GestureDetector(
                        onTap: () => _select(v),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Image.network(
                                v.thumbnailUrl,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    Container(color: Colors.white10),
                              ),
                              if (dl)
                                Container(
                                  color: Colors.black54,
                                  alignment: Alignment.center,
                                  child: CircularProgressIndicator(
                                    value: _progress > 0 ? _progress : null,
                                    strokeWidth: 2,
                                  ),
                                ),
                              Positioned(
                                right: 4,
                                bottom: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: done
                                        ? Colors.green.withValues(alpha: 0.85)
                                        : Colors.black54,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    done ? Icons.check : Icons.download,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 4,
                                bottom: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black54,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '${v.duration.inSeconds}s',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Compact Pixabay Sticker / Illustration picker sheet returning a local path.
Future<String?> showPixabayStickerSheet(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _CompactPixabayStickerSheet(),
  );
}

class _CompactPixabayStickerSheet extends StatefulWidget {
  const _CompactPixabayStickerSheet();

  @override
  State<_CompactPixabayStickerSheet> createState() =>
      _CompactPixabayStickerSheetState();
}

class _CompactPixabayStickerSheetState
    extends State<_CompactPixabayStickerSheet> {
  final _api = PixabayApiService();
  final _searchCtrl = TextEditingController(text: 'sticker');
  List<StockImage> _items = [];
  bool _loading = true;
  String? _downloadingId;

  @override
  void initState() {
    super.initState();
    _load('sticker');
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load(String query) async {
    setState(() => _loading = true);
    try {
      final list = await _api.fetchImages(
        query: query.trim().isEmpty ? 'sticker' : query.trim(),
      );
      if (mounted) {
        setState(() {
          _items = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _select(StockImage img) async {
    if (_downloadingId != null) return;
    if (img.localPath != null &&
        img.localPath!.isNotEmpty &&
        File(img.localPath!).existsSync()) {
      Navigator.pop(context, img.localPath!);
      return;
    }
    setState(() => _downloadingId = img.id);
    try {
      final dl = await _api.downloadImage(img);
      if (!mounted) return;
      if (dl != null &&
          dl.localPath != null &&
          File(dl.localPath!).existsSync()) {
        Navigator.pop(context, dl.localPath!);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sticker download failed')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.56,
      decoration: const BoxDecoration(
        color: Color(0xFF161622),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: Column(
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 6, bottom: 2),
              width: 32,
              height: 3.5,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  const Icon(
                    Icons.auto_awesome_outlined,
                    color: Color(0xFF06B6D4),
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Stock Stickers',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white70,
                      size: 18,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    decoration: const InputDecoration(
                      hintText: 'Search Pixabay stickers...',
                      hintStyle: TextStyle(color: Colors.white38),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: _load,
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  onPressed: () => _load(_searchCtrl.text),
                  icon: const Icon(Icons.search, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _items.isEmpty && !_loading
                ? const Center(
                    child: Text(
                      'No stickers found',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                    ),
                    itemCount: _items.length,
                    itemBuilder: (_, i) {
                      final img = _items[i];
                      final dl = _downloadingId == img.id;
                      final local = img.localPath;
                      final done = img.isDownloaded ||
                          (local != null && File(local).existsSync());
                      return GestureDetector(
                        onTap: () => _select(img),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              (local != null && File(local).existsSync())
                                  ? Image.file(
                                      File(local),
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) =>
                                          Container(color: Colors.white10),
                                    )
                                  : Image.network(
                                      img.thumbnailUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) =>
                                          Container(color: Colors.white10),
                                    ),
                              if (dl)
                                Container(
                                  color: Colors.black54,
                                  alignment: Alignment.center,
                                  child: const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                ),
                              Positioned(
                                right: 4,
                                bottom: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: done
                                        ? Colors.green.withValues(alpha: 0.85)
                                        : Colors.black54,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    done ? Icons.check : Icons.download,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
