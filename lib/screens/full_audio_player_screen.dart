import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:audio_service/audio_service.dart';
import 'package:equalizer_flutter/equalizer_flutter.dart';
import 'dart:async';
import 'package:share_plus/share_plus.dart';
import '../models/media_file.dart';
import '../models/playlist.dart';
import '../models/audio_data.dart';
import '../models/lyric_line.dart';
import '../providers/audio_handler_provider.dart';
import '../providers/favorites_provider.dart';
import '../providers/lyrics_provider.dart';
import '../providers/playlist_provider.dart';
import '../providers/download_providers.dart';
import '../helpers/audio_playback_helper.dart';
import '../helpers/format_helper.dart';
import '../services/audio_service.dart';
import '../services/database_service.dart';
import '../core/constants/archive_constants.dart';
import '../widgets/download_button.dart';
import '../widgets/hlv_image.dart';
import '../widgets/lyrics_view_widget.dart';

class FullAudioPlayerScreen extends ConsumerStatefulWidget {
  final MediaFile mediaFile;
  final List<MediaFile> playlist;
  final int currentIndex;

  const FullAudioPlayerScreen({
    super.key,
    required this.mediaFile,
    required this.playlist,
    required this.currentIndex,
  });

  @override
  ConsumerState<FullAudioPlayerScreen> createState() =>
      _FullAudioPlayerScreenState();
}

class _FullAudioPlayerScreenState extends ConsumerState<FullAudioPlayerScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _rotationController;
  Timer? _sleepTimer;
  bool _isFavorite = false;
  String? _currentMediaId;
  bool _showLyrics = false;
  bool _lyricsMinimized = false;
  String? _trackInfoPath;
  Future<AudioData?>? _trackInfoFuture;
  String? _savedPlaylistId;
  StreamSubscription<PlaybackState>? _playbackStateSub;
  StreamSubscription<MediaItem?>? _mediaItemSub;

  @override
  void initState() {
    super.initState();
    _currentMediaId = widget.mediaFile.id;
    _rotationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 20),
    )..repeat();

    // Listen to playback state for rotation & active media changes
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final audioHandler = ref.read(audioHandlerProvider);
      _playbackStateSub = audioHandler.playbackState.listen((state) {
        if (mounted) {
          if (state.playing) {
            _rotationController.repeat();
          } else {
            _rotationController.stop();
          }
        }
      });

      _mediaItemSub = audioHandler.mediaItem.listen((item) {
        if (mounted && item != null) {
          _loadFavoriteStatus(item.id);
        }
      });

      // Load favorite status
      _loadFavoriteStatus(widget.mediaFile.id);
    });
  }

  Future<void> _loadFavoriteStatus([String? mediaId]) async {
    final id = mediaId ?? _currentMediaId ?? widget.mediaFile.id;
    _currentMediaId = id;
    try {
      final isFav = await DatabaseService.instance.isMediaFileFavorite(id);
      if (mounted) {
        setState(() => _isFavorite = isFav);
      }
    } catch (_) {}
  }

  Future<void> _toggleFavorite() async {
    final id = _currentMediaId ?? widget.mediaFile.id;
    try {
      final newFav = await DatabaseService.instance.toggleFavoriteMediaFile(
        id,
        widget.mediaFile,
      );
      if (mounted) {
        setState(() => _isFavorite = newFav);
        ref.invalidate(allFavoritesProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              newFav ? 'Added to favorites' : 'Removed from favorites',
            ),
            duration: const Duration(seconds: 1),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to update favorite'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _playbackStateSub?.cancel();
    _mediaItemSub?.cancel();
    _sleepTimer?.cancel();
    _rotationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final audioHandler = ref.watch(audioHandlerProvider);

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
              Theme.of(context).colorScheme.surface,
              Theme.of(context).colorScheme.secondary.withValues(alpha: 0.2),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _buildAppBar(),
              Expanded(child: _buildPlayerView(audioHandler)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppBar() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down, size: 32),
            tooltip: 'Minimize',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const Spacer(),
          IconButton(
            icon: Icon(
              _showLyrics ? Icons.lyrics : Icons.lyrics_outlined,
              color: _showLyrics ? Theme.of(context).primaryColor : null,
            ),
            tooltip: _showLyrics ? 'Show Album Art' : 'Show Lyrics',
            onPressed: () {
              setState(() {
                _showLyrics = !_showLyrics;
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.playlist_play),
            onPressed: _showPlaylist,
          ),
          IconButton(
            icon: const Icon(Icons.more_vert),
            onPressed: _showMoreOptions,
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerView(AudioPlayerHandler audioHandler) {
    return StreamBuilder<MediaItem?>(
      stream: audioHandler.mediaItem,
      builder: (context, snapshot) {
        final mediaItem = snapshot.data;
        final currentTitle = mediaItem?.title ?? widget.mediaFile.name;
        final currentArtist = mediaItem?.artist ?? widget.mediaFile.artist;
        final currentDuration = mediaItem?.duration ??
            (widget.mediaFile.duration != null
                ? Duration(milliseconds: widget.mediaFile.duration!)
                : null);

        // Use LayoutBuilder so lyrics panel fits correctly on all screen sizes
        return LayoutBuilder(
          builder: (context, constraints) {
            // Lyrics panel height = screen height minus fixed controls area
            // Approximate: appbar ~72, trackInfo ~80, progress ~70,
            // controls ~90, additionalControls ~60, padding ~80
            final lyricsPanelHeight =
                (constraints.maxHeight - 454).clamp(220.0, 400.0);

            return SingleChildScrollView(
              child: Column(
                children: [
                  const SizedBox(height: 12),

                  // ── Album Art  OR  Lyrics Panel ─────────────────────────
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: child,
                    ),
                    child: _showLyrics
                        ? SizedBox(
                            key: const ValueKey('lyrics'),
                            height: lyricsPanelHeight,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 20.0),
                              child: FutureBuilder<AudioData?>(
                                future: _audioDataForPath(
                                  mediaItem?.extras?['path'] as String?,
                                ),
                                builder: (context, audioSnapshot) {
                                  return LyricsViewWidget(
                                    songTitle: currentTitle,
                                    artist: currentArtist,
                                    duration: currentDuration,
                                    audioData: audioSnapshot.data,
                                    onClose: () =>
                                        setState(() => _showLyrics = false),
                                    onMinimize: () => setState(() {
                                      _lyricsMinimized = true;
                                      _showLyrics = false;
                                    }),
                                  );
                                },
                              ),
                            ),
                          )
                        : SizedBox(
                            key: const ValueKey('albumArt'),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildAlbumArt(mediaItem),
                                const SizedBox(height: 10),
                                TextButton.icon(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    foregroundColor:
                                        Theme.of(context).primaryColor,
                                  ),
                                  onPressed: () =>
                                      setState(() => _showLyrics = true),
                                  icon: const Icon(
                                    Icons.lyrics_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('Show Lyrics'),
                                ),
                              ],
                            ),
                          ),
                  ),

                  const SizedBox(height: 16),
                  _buildLyricsMiniBar(audioHandler),
                  _buildTrackInfo(mediaItem),
                  const SizedBox(height: 24),
                  _buildProgressBar(audioHandler),
                  const SizedBox(height: 24),
                  _buildControls(audioHandler),
                  const SizedBox(height: 24),
                  _buildAdditionalControls(audioHandler),
                  const SizedBox(height: 20),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildAlbumArt(MediaItem? mediaItem) {
    return RotationTransition(
      turns: _rotationController,
      child: Hero(
        tag: 'album_art_mini',
        child: Container(
          width: 180,
          height: 180,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Theme.of(context).primaryColor.withValues(alpha: 0.4),
                blurRadius: 40,
                spreadRadius: 10,
              ),
            ],
          ),
          child: ClipOval(
            child: mediaItem?.artUri != null
                ? HlvImage(
                    filePath: mediaItem!.artUri!.path,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) =>
                        _buildDefaultArt(),
                  )
                : _buildDefaultArt(),
          ),
        ),
      ),
    );
  }

  Widget _buildDefaultArt() {
    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Icon(
        Icons.music_note,
        size: 140,
        color: Theme.of(context).primaryColor,
      ),
    );
  }

  Widget _buildLyricsMiniBar(AudioPlayerHandler audioHandler) {
    if (_showLyrics && !_lyricsMinimized) return const SizedBox.shrink();
    final lyricsState = ref.watch(lyricsProvider);
    final data = lyricsState.data;
    if (data == null || data.lines.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() {
            _lyricsMinimized = false;
            _showLyrics = true;
          }),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.15),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.lyrics_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: StreamBuilder<Duration>(
                    stream: audioHandler.positionStream,
                    builder: (context, snap) {
                      final pos = snap.data ?? Duration.zero;
                      final activeIndex = _findMiniActiveLine(
                        pos,
                        data.lines,
                        data.isSynced,
                      );
                      final line = activeIndex >= 0 &&
                              activeIndex < data.lines.length
                          ? data.lines[activeIndex].text
                          : '';
                      return AnimatedSwitcher(
                        duration: const Duration(milliseconds: 400),
                        transitionBuilder: (child, animation) =>
                            FadeTransition(opacity: animation, child: child),
                        child: Text(
                          line,
                          key: ValueKey(line),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.unfold_more,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int _findMiniActiveLine(
    Duration position,
    List<LyricLine> lines,
    bool isSynced,
  ) {
    if (lines.isEmpty) return -1;
    if (!isSynced) return lines.length - 1;
    for (int i = lines.length - 1; i >= 0; i--) {
      if (position >= lines[i].time) {
        return i;
      }
    }
    return 0;
  }

  Widget _buildTrackInfo(MediaItem? mediaItem) {
    final path = mediaItem?.extras?['path'] as String?;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32.0),
      child: FutureBuilder<AudioData?>(
        future: _audioDataForPath(path),
        builder: (context, snapshot) {
          final data = snapshot.data;
          final title = data?.title ?? mediaItem?.title ?? 'Unknown';
          final artist =
              data?.artist ?? mediaItem?.artist ?? 'Unknown Artist';
          final album = data?.album ?? mediaItem?.album;

          return Column(
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 8),
              Text(
                artist,
                style: TextStyle(fontSize: 18, color: Colors.grey[400]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (album != null) ...[
                const SizedBox(height: 8),
                Text(
                  album,
                  style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<AudioData?> _audioDataForPath(String? path) {
    if (path == null || path.isEmpty) {
      return Future<AudioData?>.value(null);
    }
    if (_trackInfoPath != path || _trackInfoFuture == null) {
      _trackInfoPath = path;
      _trackInfoFuture = AudioData.load(path);
    }
    return _trackInfoFuture!;
  }

  double? _dragPosition;

  Widget _buildProgressBar(AudioPlayerHandler audioHandler) {
    return StreamBuilder<Duration>(
      stream: audioHandler.positionStream,
      builder: (context, positionSnapshot) {
        return StreamBuilder<Duration?>(
          stream: audioHandler.durationStream,
          builder: (context, durationSnapshot) {
            final position = positionSnapshot.data ?? Duration.zero;
            final duration = durationSnapshot.data ?? Duration.zero;

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32.0),
              child: Column(
                children: [
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 8,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 18,
                      ),
                    ),
                    child: Slider(
                      value: (_dragPosition ??
                              position.inMilliseconds
                                  .clamp(0, duration.inMilliseconds))
                          .toDouble(),
                      min: 0,
                      max: duration.inMilliseconds > 0
                          ? duration.inMilliseconds.toDouble()
                          : 1,
                      onChanged: (value) {
                        // Only update the thumb while dragging; seeking on
                        // every tick floods the player.
                        setState(() => _dragPosition = value);
                      },
                      onChangeEnd: (value) {
                        audioHandler.seek(
                          Duration(milliseconds: value.toInt()),
                        );
                        setState(() => _dragPosition = null);
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          FormatHelper.formatDuration(position),
                          style: TextStyle(color: Colors.grey[400]),
                        ),
                        Text(
                          FormatHelper.formatDuration(duration),
                          style: TextStyle(color: Colors.grey[400]),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildControls(AudioPlayerHandler audioHandler) {
    return StreamBuilder<PlaybackState>(
      stream: audioHandler.playbackState,
      builder: (context, snapshot) {
        final playbackState = snapshot.data;
        final playing = playbackState?.playing ?? false;
        final processingState =
            playbackState?.processingState ?? AudioProcessingState.idle;
        final buffering =
            processingState == AudioProcessingState.loading ||
            processingState == AudioProcessingState.buffering;

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.skip_previous),
              iconSize: 48,
              onPressed: audioHandler.skipToPrevious,
            ),
            const SizedBox(width: 20),
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [
                    Theme.of(context).primaryColor,
                    Theme.of(context).colorScheme.secondary,
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(
                      context,
                    ).primaryColor.withValues(alpha: 0.5),
                    blurRadius: 20,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: buffering
                    ? const Padding(
                        padding: EdgeInsets.all(20),
                        child: SizedBox(
                          width: 40,
                          height: 40,
                          child: CircularProgressIndicator(
                            key: ValueKey('buffering'),
                            strokeWidth: 3,
                            color: Colors.white,
                            backgroundColor: Colors.white24,
                          ),
                        ),
                      )
                    : IconButton(
                        key: const ValueKey('playpause'),
                        icon: Icon(
                          playing ? Icons.pause : Icons.play_arrow,
                          size: 40,
                        ),
                        color: Colors.white,
                        onPressed: () {
                          if (playing) {
                            audioHandler.pause();
                          } else {
                            audioHandler.play();
                          }
                        },
                      ),
              ),
            ),
            const SizedBox(width: 20),
            IconButton(
              icon: const Icon(Icons.skip_next),
              iconSize: 48,
              onPressed: audioHandler.skipToNext,
            ),
          ],
        );
      },
    );
  }

  Widget _buildAdditionalControls(AudioPlayerHandler audioHandler) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          StreamBuilder<PlaybackState>(
            stream: audioHandler.playbackState,
            builder: (context, snapshot) {
              final repeatMode =
                  snapshot.data?.repeatMode ?? AudioServiceRepeatMode.none;

              IconData icon;
              Color? color;

              switch (repeatMode) {
                case AudioServiceRepeatMode.one:
                  icon = Icons.repeat_one;
                  color = Theme.of(context).primaryColor;
                  break;
                case AudioServiceRepeatMode.all:
                  icon = Icons.repeat;
                  color = Theme.of(context).primaryColor;
                  break;
                default:
                  icon = Icons.repeat;
                  color = Colors.grey;
              }

              return IconButton(
                icon: Icon(icon, color: color),
                tooltip: switch (repeatMode) {
                  AudioServiceRepeatMode.none => 'Repeat: Off',
                  AudioServiceRepeatMode.all => 'Repeat: All',
                  AudioServiceRepeatMode.one => 'Repeat: One',
                  _ => 'Repeat: Off',
                },
                onPressed: () {
                  AudioServiceRepeatMode nextMode;
                  String msg;
                  switch (repeatMode) {
                    case AudioServiceRepeatMode.none:
                      nextMode = AudioServiceRepeatMode.all;
                      msg = 'Repeat: All';
                      break;
                    case AudioServiceRepeatMode.all:
                      nextMode = AudioServiceRepeatMode.one;
                      msg = 'Repeat: One';
                      break;
                    default:
                      nextMode = AudioServiceRepeatMode.none;
                      msg = 'Repeat: Off';
                  }
                  audioHandler.setRepeatMode(nextMode);
                  ScaffoldMessenger.of(context).hideCurrentSnackBar();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(msg),
                      duration: const Duration(milliseconds: 900),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              );
            },
          ),
          IconButton(
            icon: Icon(
              _isFavorite ? Icons.favorite : Icons.favorite_border,
              color: _isFavorite ? Colors.red : null,
            ),
            onPressed: _toggleFavorite,
          ),
          StreamBuilder<PlaybackState>(
            stream: audioHandler.playbackState,
            builder: (context, snapshot) {
              final shuffleMode =
                  snapshot.data?.shuffleMode ?? AudioServiceShuffleMode.none;

              final isShuffling = shuffleMode == AudioServiceShuffleMode.all;

              return IconButton(
                icon: Icon(
                  Icons.shuffle,
                  color: isShuffling
                      ? Theme.of(context).primaryColor
                      : Colors.grey,
                ),
                tooltip: isShuffling ? 'Shuffle: On' : 'Shuffle: Off',
                onPressed: () {
                  final nextMode = isShuffling
                      ? AudioServiceShuffleMode.none
                      : AudioServiceShuffleMode.all;
                  audioHandler.setShuffleMode(nextMode);
                  ScaffoldMessenger.of(context).hideCurrentSnackBar();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        nextMode == AudioServiceShuffleMode.all
                            ? 'Shuffle: On'
                            : 'Shuffle: Off',
                      ),
                      duration: const Duration(milliseconds: 900),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.speed),
            onPressed: _showSpeedDialog,
          ),
        ],
      ),
    );
  }

  void _showSpeedDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Playback Speed'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSpeedOption(0.5),
            _buildSpeedOption(0.75),
            _buildSpeedOption(1.0),
            _buildSpeedOption(1.25),
            _buildSpeedOption(1.5),
            _buildSpeedOption(2.0),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedOption(double speed) {
    final audioHandler = ref.read(audioHandlerProvider);
    return ListTile(
      title: Text('${speed}x'),
      onTap: () {
        audioHandler.setSpeed(speed);
        Navigator.pop(context);
      },
    );
  }

  void _showPlaylist() {
    final audioHandler = ref.read(audioHandlerProvider);

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        builder: (context, scrollController) {
          return Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
            ),
            child: Column(
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[600],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 20),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20.0),
                  child: Text(
                    'Now Playing',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _saveQueueAsPlaylist(asNew: false);
                      },
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('Save'),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _saveQueueAsPlaylist(asNew: true);
                      },
                      icon: const Icon(Icons.save_as, size: 18),
                      label: const Text('Save As'),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _openPlaylist();
                      },
                      icon: const Icon(Icons.folder_open_outlined, size: 18),
                      label: const Text('Open'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: StreamBuilder<List<MediaItem>>(
                    stream: audioHandler.queue,
                    builder: (context, snapshot) {
                      final queue = snapshot.data ?? [];

                      if (queue.isEmpty) {
                        return const Center(child: Text('No songs in queue'));
                      }

                      return StreamBuilder<PlaybackState>(
                        stream: audioHandler.playbackState,
                        builder: (context, playbackSnapshot) {
                          final currentIndex =
                              playbackSnapshot.data?.queueIndex ?? 0;

                          return ListView.builder(
                            controller: scrollController,
                            itemCount: queue.length,
                            itemBuilder: (context, index) {
                              final item = queue[index];
                              final isPlaying = index == currentIndex;
                              final itemUrl = _itemUrl(item);

                              return ListTile(
                                leading: Container(
                                  width: 50,
                                  height: 50,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(8),
                                    color: isPlaying
                                        ? Theme.of(
                                            context,
                                          ).primaryColor.withValues(alpha: 0.2)
                                        : Colors.grey.withValues(alpha: 0.1),
                                  ),
                                  child: item.artUri != null
                                      ? ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          child: HlvImage(
                                            filePath: item.artUri!.path,
                                            fit: BoxFit.cover,
                                            errorBuilder:
                                                (context, error, stackTrace) =>
                                                    Icon(
                                                      Icons.music_note,
                                                      color: isPlaying
                                                          ? Theme.of(
                                                              context,
                                                            ).primaryColor
                                                          : Colors.grey,
                                                    ),
                                          ),
                                        )
                                      : Icon(
                                          Icons.music_note,
                                          color: isPlaying
                                              ? Theme.of(context).primaryColor
                                              : Colors.grey,
                                        ),
                                ),
                                title: Text(
                                  item.title,
                                  style: TextStyle(
                                    overflow: TextOverflow.ellipsis,
                                    fontWeight: isPlaying
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: isPlaying
                                        ? Theme.of(context).primaryColor
                                        : null,
                                  ),
                                ),
                                subtitle: Text(item.artist ?? 'Unknown Artist'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (itemUrl != null)
                                      DownloadButton(
                                        identifier: itemUrl,
                                        title: item.title,
                                        downloadUrl: itemUrl,
                                        mediaType:
                                            ArchiveConstants.mediaTypeAudio,
                                        thumbnailUrl: item.artUri?.toString(),
                                        size: 30,
                                      ),
                                    PopupMenuButton<_QueueAction>(
                                      onSelected: (action) =>
                                          _onQueueItemAction(
                                            context,
                                            action,
                                            item,
                                            index,
                                          ),
                                      itemBuilder: (context) => [
                                        PopupMenuItem(
                                          value: _QueueAction.play,
                                          child: const Text('Play'),
                                        ),
                                        if (itemUrl != null)
                                          PopupMenuItem(
                                            value: _QueueAction.download,
                                            child: const Text('Download'),
                                          ),
                                        PopupMenuItem(
                                          value: _QueueAction.details,
                                          child: const Text('Details'),
                                        ),
                                        PopupMenuItem(
                                          value: _QueueAction.share,
                                          child: const Text('Share'),
                                        ),
                                        PopupMenuItem(
                                          value: _QueueAction.remove,
                                          child: const Text('Remove from List'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                onTap: () {
                                  audioHandler.skipToQueueItem(index);
                                  Navigator.pop(context);
                                },
                              );
                            },
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  String? _itemUrl(MediaItem item) {
    final path = item.extras?['path'] as String? ?? '';
    return path.startsWith('http') ? path : null;
  }

  MediaFile _mediaItemToMediaFile(MediaItem item) {
    return MediaFile(
      id: item.id,
      name: item.title,
      path: item.extras?['path'] ?? '',
      displayPath: item.extras?['displayPath'],
      type: MediaType.audio,
      documentType: null,
      size: item.extras?['size'] ?? 0,
      dateModified: DateTime.fromMillisecondsSinceEpoch(
        item.extras?['dateModified'] ?? DateTime.now().millisecondsSinceEpoch,
      ),
      dateAdded: item.extras?['dateAdded'] != null
          ? DateTime.fromMillisecondsSinceEpoch(item.extras!['dateAdded'])
          : null,
      mimeType: item.extras?['mimeType'],
      thumbnailPath: item.artUri?.path,
      duration: item.duration?.inMilliseconds,
      isLocked: item.extras?['isLocked'] ?? false,
      parentFolder: item.extras?['parentFolder'],
      artist: item.artist,
      album: item.album,
    );
  }

  void _onQueueItemAction(
    BuildContext sheetContext,
    _QueueAction action,
    MediaItem item,
    int index,
  ) {
    final audioHandler = ref.read(audioHandlerProvider);
    final url = _itemUrl(item);
    switch (action) {
      case _QueueAction.play:
        Navigator.pop(sheetContext);
        audioHandler.skipToQueueItem(index);
        audioHandler.play();
      case _QueueAction.download:
        if (url != null) {
          Navigator.pop(sheetContext);
          _startItemDownload(item, url);
        }
      case _QueueAction.details:
        Navigator.pop(sheetContext);
        _showSongDetails(item);
      case _QueueAction.share:
        Navigator.pop(sheetContext);
        _shareQueueItem(item);
      case _QueueAction.remove:
        audioHandler.removeFromQueue(index);
    }
  }

  Future<void> _startItemDownload(MediaItem item, String url) async {
    final result = await ref
        .read(downloadsProvider.notifier)
        .startDownload(
          identifier: url,
          title: item.title,
          url: url,
          mediaType: ArchiveConstants.mediaTypeAudio,
          thumbnailUrl: item.artUri?.toString(),
        );
    ref.invalidate(isDownloadedProvider(url));
    if (result == null && context.mounted) {
      _showSnack('Failed to start download');
    }
  }

  void _shareQueueItem(MediaItem item) {
    final path = item.extras?['path'] as String?;
    final text = 'Check out this song: ${item.title}';
    if (_itemUrl(item) != null) {
      SharePlus.instance.share(
        ShareParams(text: path == null ? text : '$text\n$path'),
      );
    } else if (path != null) {
      SharePlus.instance.share(
        ShareParams(text: text, files: [XFile(path)]),
      );
    }
  }

  Future<void> _saveQueueAsPlaylist({required bool asNew}) async {
    final audioHandler = ref.read(audioHandlerProvider);
    final queue = audioHandler.queue.value;

    if (queue.isEmpty) {
      _showSnack('Queue is empty');
      return;
    }

    final name = await _promptPlaylistName();
    if (name == null || name.trim().isEmpty) return;

    final mediaIds = queue
        .map((item) => encodePlaylistMediaId(_mediaItemToMediaFile(item)))
        .toList();

    final savedId = await ref
        .read(playlistsProvider.notifier)
        .savePlaylistWithMedia(
          name: name.trim(),
          playlistId: asNew ? null : _savedPlaylistId,
          mediaIds: mediaIds,
        );

    if (context.mounted) {
      setState(() => _savedPlaylistId = savedId);
      _showSnack(asNew ? 'Saved as new playlist' : 'Playlist saved');
    }
  }

  Future<void> _openPlaylist() async {
    final playlists = ref.read(playlistsProvider);
    if (playlists.value == null || playlists.value!.isEmpty) {
      _showSnack('No playlists found');
      return;
    }

    final selected = await showModalBottomSheet<Playlist>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[600],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20.0),
              child: Text(
                'Open Playlist',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: playlists.value!.length,
                itemBuilder: (context, index) {
                  final playlist = playlists.value![index];
                  return ListTile(
                    leading: const Icon(Icons.queue_music),
                    title: Text(playlist.name),
                    subtitle: Text('${playlist.mediaIds.length} items'),
                    onTap: () => Navigator.pop(context, playlist),
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );

    if (selected == null || !context.mounted) return;

    final files =
        await ref.read(playlistMediaFilesProvider(selected.id).future);
    final audioFiles = files
        .where((file) => file.type == MediaType.audio)
        .toList();
    if (audioFiles.isEmpty) {
      _showSnack('Playlist has no audio');
      return;
    }

    await AudioPlaybackHelper.playAudio(ref, audioFiles.first, audioFiles);
    if (context.mounted) {
      setState(() => _savedPlaylistId = selected.id);
      _showSnack('Playing ${selected.name}');
    }
  }

  Future<String?> _promptPlaylistName() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Playlist Name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Enter playlist name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    return name;
  }

  void _showSnack(String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _showMoreOptions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[600],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            ListTile(
              leading: const Icon(Icons.share),
              title: const Text('Share'),
              onTap: () async {
                Navigator.pop(context);
                final audioHandler = ref.read(audioHandlerProvider);
                final mediaItem = audioHandler.mediaItem.value;
                if (mediaItem != null) {
                  final path = mediaItem.extras?['path'] as String?;
                  if (path != null) {
                    try {
                      await SharePlus.instance.share(
                        ShareParams(
                          files: [XFile(path)],
                          text: 'Check out this song: ${mediaItem.title}',
                        ),
                      );
                    } catch (e) {
                      debugPrint('Error sharing file: $e');
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Failed to share file: $e')),
                        );
                      }
                    }
                  } else {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('File path not found for sharing'),
                        ),
                      );
                    }
                  }
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.lyrics),
              title: const Text('Lyrics'),
              onTap: () {
                Navigator.pop(context);
                setState(() => _showLyrics = true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Song Details'),
              onTap: () {
                Navigator.pop(context);
                _showSongDetails();
              },
            ),
            ListTile(
              leading: const Icon(Icons.timer),
              title: const Text('Sleep Timer'),
              onTap: () {
                Navigator.pop(context);
                _showSleepTimerDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.equalizer),
              title: const Text('Equalizer'),
              onTap: () async {
                Navigator.pop(context);
                try {
                  final audioHandler = ref.read(audioHandlerProvider);
                  final sessionId = audioHandler.player.androidAudioSessionId;
                  if (sessionId != null) {
                    EqualizerFlutter.setAudioSessionId(sessionId);
                  }
                  EqualizerFlutter.open(sessionId ?? 0);
                } catch (e) {
                  debugPrint('Error opening equalizer: $e');
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Equalizer not supported on this device'),
                      ),
                    );
                  }
                }
              },
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  void _showSongDetails([MediaItem? item]) {
    final audioHandler = ref.read(audioHandlerProvider);
    final mediaItem = item ?? audioHandler.mediaItem.value;

    if (mediaItem == null) return;

    final path = mediaItem.extras?['path'] as String?;
    final future = path == null || path.isEmpty
        ? Future<AudioData?>.value(null)
        : AudioData.load(path);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.75,
        ),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[600],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20.0),
              child: Text(
                'Song Details',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            Expanded(
              child: FutureBuilder<AudioData?>(
                future: future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    children: _buildAudioDetailRows(
                      snapshot.data,
                      mediaItem,
                      path,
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

  List<Widget> _buildAudioDetailRows(
    AudioData? data,
    MediaItem item,
    String? path,
  ) {
    final rows = <Widget>[];

    void add(String label, String? value) {
      if (value != null && value.isNotEmpty) {
        rows.add(_buildDetailRow(label, value));
      }
    }

    add('Title', data?.title ?? item.title);
    add('Album', data?.album ?? item.album);
    add('Artist', data?.artist ?? item.artist);
    add('Album Artist', data?.albumArtist);
    add('Author', data?.author);
    add('Writer', data?.writer);
    add('Composer', data?.composer);
    add('Genre', data?.genre ?? item.genre);
    final extrasYear = item.extras?['year'];
    final yearValue = data?.year?.toString() ??
        (extrasYear is num ? extrasYear.toString() : null);
    add('Year', yearValue);
    add('Date', data?.date);
    add('Track Number', data?.trackNumber?.toString());
    add('Disc Number', data?.discNumber?.toString());
    if (data?.compilation == true) {
      add('Compilation', 'Yes');
    }
    add('Duration', data?.durationFormatted);
    add('Bitrate', data?.bitrateKbps);
    add('Quality', data?.quality);
    add('MIME Type', data?.mimeType);
    final rawSize = item.extras?['size'];
    add(
      'Size',
      data?.fileSizeMB ??
          (rawSize is num ? FormatHelper.formatBytes(rawSize.toInt()) : null),
    );
    add('Bytes', data?.fileSizeBytes?.toString());
    if (data?.hasArtwork == true) {
      add('Artwork', 'Embedded');
    }
    add('Path', path);

    return rows;
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.grey,
            ),
          ),
          const SizedBox(height: 2),
          Text(value),
        ],
      ),
    );
  }

  void _showSleepTimerDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sleep Timer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildTimerOption('5 Minutes', const Duration(minutes: 5)),
            _buildTimerOption('15 Minutes', const Duration(minutes: 15)),
            _buildTimerOption('30 Minutes', const Duration(minutes: 30)),
            _buildTimerOption('1 Hour', const Duration(hours: 1)),
            if (_sleepTimer != null && _sleepTimer!.isActive) ...[
              const Divider(),
              ListTile(
                leading: const Icon(Icons.timer_off, color: Colors.red),
                title: const Text(
                  'Cancel Timer',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () {
                  _sleepTimer?.cancel();
                  _sleepTimer = null;
                  Navigator.pop(context);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Sleep timer cancelled')),
                    );
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTimerOption(String label, Duration duration) {
    return ListTile(
      leading: const Icon(Icons.timer),
      title: Text(label),
      onTap: () {
        _startSleepTimer(duration);
        Navigator.pop(context);
      },
    );
  }

  void _startSleepTimer(Duration duration) {
    _sleepTimer?.cancel();
    _sleepTimer = Timer(duration, () {
      if (mounted) {
        final audioHandler = ref.read(audioHandlerProvider);
        audioHandler.stop();
      }
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Sleep timer set for ${duration.inMinutes} minutes'),
        ),
      );
    }
  }
}

enum _QueueAction { play, download, details, share, remove }
