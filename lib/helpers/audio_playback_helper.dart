import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'dart:io';
import '../core/utils/app_messenger.dart';
import '../models/media_file.dart';
import '../providers/audio_handler_provider.dart';
import '../providers/download_providers.dart';
import '../providers/mini_player_provider.dart';
import '../providers/media_provider.dart';
import '../services/database_service.dart';
import '../features/documents/models/download_task.dart';

class AudioPlaybackHelper {
  /// Play audio with mini player
  static Future<void> playAudio(
    WidgetRef ref,
    MediaFile mediaFile,
    List<MediaFile> playlist, {
    int? startIndex,
  }) async {
    try {
      final stopwatch = Stopwatch()..start();
      // Add to recent
      await ref.read(mediaProvider.notifier).addToRecent(mediaFile);
      debugPrint('⏱️ [playAudio] addToRecent ${stopwatch.elapsedMilliseconds}ms');
      stopwatch.reset();

      // Get audio handler
      final audioHandler = ref.read(audioHandlerProvider);

      // Filter only audio files
      final audioFiles = playlist
          .where((file) => file.type == MediaType.audio)
          .toList();

      if (audioFiles.isEmpty) {
        ref.read(miniPlayerProvider.notifier).hide();
        return;
      }

      // Replace URL sources with their completed local downloads so the
      // player streams from disk instead of the network.
      final resolved = <MediaFile>[];
      for (final file in audioFiles) {
        resolved.add(await _resolveDownloadedSource(ref, file));
      }
      debugPrint(
        '⏱️ [playAudio] resolveDownloadedSource ${stopwatch.elapsedMilliseconds}ms',
      );
      stopwatch.reset();

      // Find the tapped file's index in the FILTERED list (the caller's
      // index refers to the original, mixed playlist).
      final filteredIndex = audioFiles.indexWhere(
        (file) => file.id == mediaFile.id,
      );
      final index = filteredIndex >= 0
          ? filteredIndex
          : (startIndex ?? 0).clamp(0, audioFiles.length - 1);

      // Show mini player only once we know there is something to play.
      ref.read(miniPlayerProvider.notifier).show(mediaFile, playlist);

      // Load and play
      await audioHandler.loadPlaylist(resolved, initialIndex: index);
      debugPrint(
        '⏱️ [playAudio] loadPlaylist ${stopwatch.elapsedMilliseconds}ms',
      );
      stopwatch.reset();

      // "Ask to Resume Last Position" also applies to audio.
      final resumeMs = await _resumePositionMs(mediaFile);
      if (resumeMs != null && resumeMs > 0) {
        await audioHandler.seek(Duration(milliseconds: resumeMs));
      }

      await audioHandler.play();
      debugPrint('⏱️ [playAudio] play ${stopwatch.elapsedMilliseconds}ms');
    } catch (e) {
      debugPrint('Error playing audio: $e');
      showAppSnackBar('Unable to play "${mediaFile.name}"');
      ref.read(miniPlayerProvider.notifier).hide();
    }
  }

  /// Saved playback position for [file] when the user enabled
  /// "Ask to Resume Last Position", else null.
  static Future<int?> _resumePositionMs(MediaFile file) async {
    try {
      final box = Hive.box('settings');
      final enabled =
          box.get('askResumeLastPosition', defaultValue: false) as bool;
      if (!enabled) return null;
      final record = await DatabaseService.instance.getPlaybackRecordByPath(
        file.path,
      );
      return record?.lastPosition;
    } catch (_) {
      return null;
    }
  }

  /// If [file] points at a URL that already has a completed download, return
  /// a copy pointing at the local file; otherwise return the file unchanged.
  static Future<MediaFile> _resolveDownloadedSource(
    WidgetRef ref,
    MediaFile file,
  ) async {
    if (!file.path.startsWith('http')) return file;
    try {
      final task = await ref
          .read(downloadServiceProvider)
          .getDownloadByIdentifier(file.path);
      if (task != null &&
          task.status == DownloadStatus.completed &&
          task.filePath != null &&
          File(task.filePath!).existsSync()) {
        return file.copyWith(
          path: task.filePath,
          mimeType: _mimeForPath(task.filePath!),
        );
      }
    } catch (e) {
      debugPrint('Error resolving downloaded source: $e');
    }
    return file;
  }

  static String? _mimeForPath(String path) {
    final ext = path.split('.').last.toLowerCase();
    switch (ext) {
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
        return 'audio/mp4';
      case 'flac':
        return 'audio/flac';
      case 'wav':
        return 'audio/wav';
      case 'ogg':
        return 'audio/ogg';
      case 'aac':
        return 'audio/aac';
      default:
        return 'audio/mpeg';
    }
  }

  /// Stop audio and hide mini player
  static Future<void> stopAudio(WidgetRef ref) async {
    try {
      final audioHandler = ref.read(audioHandlerProvider);
      await audioHandler.stop();
      ref.read(miniPlayerProvider.notifier).hide();
    } catch (e) {
      debugPrint('Error stopping audio: $e');
    }
  }

  /// Toggle play/pause
  static Future<void> togglePlayPause(WidgetRef ref) async {
    try {
      final audioHandler = ref.read(audioHandlerProvider);
      final playbackState = audioHandler.playbackState.value;

      if (playbackState.playing) {
        await audioHandler.pause();
      } else {
        await audioHandler.play();
      }
    } catch (e) {
      debugPrint('Error toggling playback: $e');
    }
  }
}
