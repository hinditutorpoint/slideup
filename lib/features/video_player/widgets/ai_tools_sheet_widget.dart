import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/device_capability_service.dart';
import '../../../core/utils/download_location_helper.dart';
import '../../../navigation_service.dart';
import '../../../providers/settings_provider.dart';
import '../../../screens/settings_screen.dart';
import '../../../services/saf_service.dart';
import '../../ai_models/models/ai_model_spec.dart';
import '../../ai_models/services/ai_media_service.dart';
import '../../ai_models/services/ai_model_manager.dart';
import '../../speaker_player/services/tts_service.dart';
import '../../speaker_player/tts_controller.dart';
import '../providers/video_player_provider.dart';
import '../services/streaming_caption_service.dart';

/// Compact translucent bottom sheet displaying all offline AI tools for Video Player.
Future<void> showVideoPlayerAiSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black26,
    builder: (_) => const VideoPlayerAiToolsSheet(),
  );
}

/// App-level ScaffoldMessenger above the root navigator. Safe to use after
/// the AI tools sheet has been dismissed.
ScaffoldMessengerState? _rootScaffoldMessenger() {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return null;
  return ScaffoldMessenger.maybeOf(ctx);
}

void _showAiToast(String msg, {int ms = 1800}) {
  final messenger = _rootScaffoldMessenger();
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        duration: Duration(milliseconds: ms),
      ),
    );
}

String? _aiLocalVideoPath(ProviderContainer container) {
  final p = container.read(videoPlayerProvider).currentUrl;
  if (p.isEmpty ||
      p.startsWith('http://') ||
      p.startsWith('https://') ||
      !File(p).existsSync()) {
    return null;
  }
  return p;
}

void _openAiSettings() {
  final navigator = rootNavigatorKey.currentState;
  if (navigator == null) return;
  navigator.push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
}

/// Persistent session state for Video Player AI toggles so live filters and
/// monitors keep running even after closing the bottom sheet.
class _VideoAiRuntime {
  _VideoAiRuntime._() {
    void syncAggregates() {
      final active = enhanceNotifier.value ||
          dialogueNotifier.value ||
          noiseNotifier.value ||
          silenceNotifier.value ||
          StreamingCaptionService.instance.isRunning.value ||
          busyToggles.value.isNotEmpty;
      if (anyAiActive.value != active) anyAiActive.value = active;
      final busy = busyToggles.value.isNotEmpty;
      if (anyAiBusy.value != busy) anyAiBusy.value = busy;
    }

    for (final notifier in <ValueListenable<bool>>[
      enhanceNotifier,
      dialogueNotifier,
      noiseNotifier,
      silenceNotifier,
      StreamingCaptionService.instance.isRunning,
    ]) {
      notifier.addListener(syncAggregates);
    }
    busyToggles.addListener(syncAggregates);
  }

  static final _VideoAiRuntime instance = _VideoAiRuntime._();

  /// Keys of bottom-toolbar AI toggles currently initializing/working.
  /// A set allows more than one quick toggle to show progress at once.
  final ValueNotifier<Set<String>> busyToggles =
      ValueNotifier<Set<String>>(<String>{});

  /// Aggregated state for the toolbar's "AI" pill: true if any AI toggle is
  /// ON or any quick toggle is initializing.
  final ValueNotifier<bool> anyAiActive = ValueNotifier<bool>(false);

  /// True while at least one quick AI toggle is initializing/working.
  final ValueNotifier<bool> anyAiBusy = ValueNotifier<bool>(false);

  void setToggleBusy(String key, bool busy) {
    final next = Set<String>.from(busyToggles.value);
    if (busy) {
      next.add(key);
    } else {
      next.remove(key);
    }
    if (next.length != busyToggles.value.length ||
        !next.containsAll(busyToggles.value)) {
      busyToggles.value = next;
    }
  }

  /// Label of the one long-running AI task currently running, or null.
  /// Drives the compact top-of-player spinner so work can continue after the
  /// tools sheet is dismissed.
  final ValueNotifier<String?> taskStatus = ValueNotifier<String?>(null);

  bool get isTaskRunning => taskStatus.value != null;

  /// Claims the single task slot. Returns false when another task is active.
  bool startTask(String label) {
    if (taskStatus.value != null) return false;
    taskStatus.value = label;
    return true;
  }

  void finishTask() {
    if (taskStatus.value != null) taskStatus.value = null;
  }

  bool get isScanningSilence => _activeScanSessionId != null;

  bool ttsReadout = false;
  bool dialogueBoost = false;
  bool noiseReduction = false;
  bool silenceSkip = false;
  bool skipIntro = false;
  bool enhanceQuality = false;
  String? activeUpscalerId;

  final ValueNotifier<bool> enhanceNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> dialogueNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> noiseNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> silenceNotifier = ValueNotifier<bool>(false);

  /// Shared silence detector used by both the AI sheet and the player's
  /// bottom toolbar quick toggles.
  Future<List<({Duration start, Duration end})>?> detectSilences(
    String videoPath, {
    int maxSeconds = 0,
  }) async {
    final cached = cachedSilences[videoPath];
    if (cached != null && maxSeconds == 0) return cached;

    final args = <String>[
      '-i',
      videoPath,
      if (maxSeconds > 0) ...['-t', '$maxSeconds'],
      '-vn',
      '-af',
      'silencedetect=noise=-32dB:d=1.2',
      '-f',
      'null',
      '-',
    ];
    final session = await FFmpegKit.executeWithArgumentsAsync(args);
    setActiveScanSession(session.getSessionId());
    try {
      final rc = await session.getReturnCode();
      if (ReturnCode.isCancel(rc)) return null;
      final logs = await session.getAllLogsAsString() ?? '';
      final startRe = RegExp(r'silence_start:\s*([0-9.]+)');
      final endRe = RegExp(r'silence_end:\s*([0-9.]+)');
      final starts = startRe
          .allMatches(logs)
          .map((m) => double.tryParse(m.group(1) ?? '') ?? 0)
          .toList();
      final ends = endRe
          .allMatches(logs)
          .map((m) => double.tryParse(m.group(1) ?? '') ?? 0)
          .toList();
      final gaps = <({Duration start, Duration end})>[];
      final n = starts.length < ends.length ? starts.length : ends.length;
      for (int i = 0; i < n; i++) {
        if (ends[i] > starts[i] + 1.0) {
          gaps.add((
            start: Duration(milliseconds: (starts[i] * 1000).round()),
            end: Duration(milliseconds: (ends[i] * 1000).round()),
          ));
        }
      }
      if (maxSeconds == 0) {
        cacheSilences(videoPath, gaps);
      }
      return gaps;
    } finally {
      setActiveScanSession(null);
    }
  }

  final Map<String, List<CaptionSegment>> cachedCaptions = {};
  final Map<String, List<({Duration start, Duration end})>> cachedSilences = {};

  Timer? _silenceTimer;
  Timer? _ttsTimer;
  int _lastSpokenIdx = -1;
  bool _speaking = false;
  bool _seekingSilence = false;
  AudioPlayer? _ttsPlayer;

  /// Session id of the FFmpeg silence scan currently running, if any, so the
  /// sheet can cancel it (and cancel it when the sheet closes).
  int? _activeScanSessionId;

  /// Last auto-generated subtitle file; removed when a newer one replaces it
  /// so the temp directory cannot grow without bound.
  String? lastSrtPath;

  /// Keeps derived-data caches bounded (oldest entry evicted first).
  static const int _maxCachedVideos = 6;

  static void _cachePut<K, V>(Map<K, V> cache, K key, V value) {
    cache.remove(key);
    cache[key] = value;
    while (cache.length > _maxCachedVideos) {
      cache.remove(cache.keys.first);
    }
  }

  void cacheCaptions(String videoPath, List<CaptionSegment> segments) =>
      _cachePut(cachedCaptions, videoPath, segments);

  void cacheSilences(
    String videoPath,
    List<({Duration start, Duration end})> gaps,
  ) => _cachePut(cachedSilences, videoPath, gaps);

  void setActiveScanSession(int? sessionId) => _activeScanSessionId = sessionId;

  void cancelSilenceScan() {
    final id = _activeScanSessionId;
    _activeScanSessionId = null;
    if (id != null) unawaited(FFmpegKit.cancel(id));
  }

  /// Apply Dialogue / Volume Trim safely without `lavfi`:
  /// `media_kit_libs_android_video` ships a stripped libmpv binary where
  /// FFmpeg `lavfi` audio filters (`highpass`, `equalizer`, `afftdn`) fail
  /// with "Audio filter initialized failed". Use native mpv volume gain.
  Future<void> applyAudioEnhancement(WidgetRef ref) async {
    final notifier = ref.read(videoPlayerProvider.notifier);
    // Ensure any stale `af` filter is cleared so playback never fails.
    await notifier.setAudioFilter('');
    final targetVolume = dialogueBoost
        ? (noiseReduction ? 125.0 : 140.0)
        : (noiseReduction ? 85.0 : 100.0);
    await notifier.setVolume(targetVolume);
  }

  /// [container] is the app-level ProviderContainer captured while the sheet
  /// is mounted - never the sheet's WidgetRef: the monitors intentionally keep
  /// running after the bottom sheet closes, so they must not touch a disposed
  /// widget element.
  void startSilenceMonitor(ProviderContainer container, String videoPath) {
    _silenceTimer?.cancel();
    _seekingSilence = false;
    if (!silenceSkip) return;
    _silenceTimer = Timer.periodic(const Duration(milliseconds: 350), (
      _,
    ) async {
      if (!silenceSkip) {
        _silenceTimer?.cancel();
        _silenceTimer = null;
        return;
      }
      final state = container.read(videoPlayerProvider);
      // Media changed or player released: stop watching this video.
      if (state.currentUrl != videoPath) {
        _silenceTimer?.cancel();
        _silenceTimer = null;
        silenceSkip = false;
        silenceNotifier.value = false;
        return;
      }
      if (!state.isPlaying || _seekingSilence) return;
      final gaps = cachedSilences[videoPath];
      if (gaps == null || gaps.isEmpty) return;
      final pos = state.position;
      for (final g in gaps) {
        if (pos >= g.start && pos < g.end - const Duration(milliseconds: 250)) {
          _seekingSilence = true;
          try {
            await container.read(videoPlayerProvider.notifier).seek(g.end);
          } catch (_) {
            // Player may be tearing down; the timer self-cancels next tick.
          } finally {
            _seekingSilence = false;
          }
          break;
        }
      }
    });
  }

  void stopSilenceMonitor() {
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _seekingSilence = false;
  }

  /// See [startSilenceMonitor] for why this takes a [ProviderContainer].
  void startTtsMonitor(ProviderContainer container, String videoPath) {
    _ttsTimer?.cancel();
    _lastSpokenIdx = -1;
    if (!ttsReadout) return;
    _ttsTimer = Timer.periodic(const Duration(milliseconds: 450), (_) async {
      if (!ttsReadout) {
        _ttsTimer?.cancel();
        _ttsTimer = null;
        return;
      }
      if (_speaking) return;
      final state = container.read(videoPlayerProvider);
      // Media changed or player released: stop reading and reset the toggle.
      if (state.currentUrl != videoPath) {
        _ttsTimer?.cancel();
        _ttsTimer = null;
        ttsReadout = false;
        _disposeTtsPlayer();
        return;
      }
      if (!state.isPlaying) return;
      final segs = cachedCaptions[videoPath];
      if (segs == null || segs.isEmpty) return;
      final modelPath = TtsController.instance.currentModelPath;
      if (modelPath == null || modelPath.isEmpty) return;

      final pos = state.position;
      final idx = segs.indexWhere((s) => pos >= s.start && pos < s.end);
      if (idx < 0 || idx == _lastSpokenIdx) return;

      _lastSpokenIdx = idx;
      _speaking = true;
      try {
        final gen = await TtsService.instance.generateAudio(
          text: segs[idx].text,
          modelPath: modelPath,
          speed: 1.05,
        );
        final path = gen?.filePath;
        if (!ttsReadout || path == null || !File(path).existsSync()) return;
        final player = _ttsPlayer ??= AudioPlayer(
          handleInterruptions: false,
          androidApplyAudioAttributes: false,
        );
        await player.setFilePath(path);
        if (!ttsReadout) return;
        await player.play();
      } catch (e) {
        debugPrint('AI TTS readout error: $e');
      } finally {
        _speaking = false;
      }
    });
  }

  void stopTtsMonitor() {
    _ttsTimer?.cancel();
    _ttsTimer = null;
    _lastSpokenIdx = -1;
    _disposeTtsPlayer();
  }

  void _disposeTtsPlayer() {
    final player = _ttsPlayer;
    _ttsPlayer = null;
    if (player == null) return;
    unawaited(() async {
      try {
        await player.stop();
      } catch (_) {}
      try {
        await player.dispose();
      } catch (_) {}
    }());
  }
}

/// Compact spinner pill shown at the top of the video player while an AI task
/// keeps running in the background after the tools sheet is dismissed.
class VideoPlayerAiTaskIndicator extends StatelessWidget {
  const VideoPlayerAiTaskIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: _VideoAiRuntime.instance.taskStatus,
      builder: (context, status, _) {
        if (status == null) return const SizedBox.shrink();
        return IgnorePointer(
          child: SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 54),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 240),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xD9101018),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0x26FFFFFF)),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x55000000),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Color(0xFF5B8CFF),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class VideoPlayerAiToolsSheet extends ConsumerStatefulWidget {
  const VideoPlayerAiToolsSheet({super.key});

  static Map<String, List<CaptionSegment>> get cachedCaptions =>
      _VideoAiRuntime.instance.cachedCaptions;

  /// Busy-state keys used by the bottom horizontal AI quick toggles.
  static const String busyKeyEnhance = 'enhance';
  static const String busyKeyDialogue = 'dialogue';
  static const String busyKeyNoise = 'noise';
  static const String busyKeySilence = 'silence';
  static const String busyKeyCaptions = 'captions';

  /// Set of busy quick-toggle keys (drives per-button progress spinners).
  static ValueListenable<Set<String>> get busyToggles =>
      _VideoAiRuntime.instance.busyToggles;

  /// True when any AI toggle is ON or initializing (drives the "AI" pill).
  static ValueListenable<bool> get anyAiActiveNotifier =>
      _VideoAiRuntime.instance.anyAiActive;

  /// True when any AI quick toggle is initializing (drives "AI" pill spinner).
  static ValueListenable<bool> get anyAiBusyNotifier =>
      _VideoAiRuntime.instance.anyAiBusy;

  static ValueNotifier<bool> get enhanceNotifier =>
      _VideoAiRuntime.instance.enhanceNotifier;

  static ValueNotifier<bool> get dialogueNotifier =>
      _VideoAiRuntime.instance.dialogueNotifier;

  static Future<void> toggleEnhance(WidgetRef ref) async {
    final rt = _VideoAiRuntime.instance;
    rt.setToggleBusy(busyKeyEnhance, true);
    try {
      final next = !rt.enhanceQuality;
      rt.enhanceQuality = next;
      rt.enhanceNotifier.value = next;
      final ok = await ref
          .read(videoPlayerProvider.notifier)
          .setVideoEnhance(next);
      if (!ok && next) {
        rt.enhanceQuality = false;
        rt.enhanceNotifier.value = false;
      }
    } finally {
      rt.setToggleBusy(busyKeyEnhance, false);
    }
  }

  static Future<void> toggleDialogue(WidgetRef ref) async {
    final rt = _VideoAiRuntime.instance;
    rt.setToggleBusy(busyKeyDialogue, true);
    try {
      final next = !rt.dialogueBoost;
      rt.dialogueBoost = next;
      rt.dialogueNotifier.value = next;
      await rt.applyAudioEnhancement(ref);
    } finally {
      rt.setToggleBusy(busyKeyDialogue, false);
    }
  }

  static ValueNotifier<bool> get noiseNotifier =>
      _VideoAiRuntime.instance.noiseNotifier;

  static ValueNotifier<bool> get silenceNotifier =>
      _VideoAiRuntime.instance.silenceNotifier;

  static ValueNotifier<bool> get liveCaptionsNotifier =>
      StreamingCaptionService.instance.isRunning;

  /// One-tap Soft Volume Trim toggle for the player's bottom toolbar.
  static Future<void> toggleNoiseReduction(WidgetRef ref) async {
    final rt = _VideoAiRuntime.instance;
    rt.setToggleBusy(busyKeyNoise, true);
    try {
      final next = !rt.noiseReduction;
      rt.noiseReduction = next;
      rt.noiseNotifier.value = next;
      HapticFeedback.selectionClick();
      await rt.applyAudioEnhancement(ref);
      _showAiToast(
        next
            ? 'Soft Volume Trim ON (lowers playback volume)'
            : 'Soft Volume Trim OFF',
        ms: 2400,
      );
    } finally {
      rt.setToggleBusy(busyKeyNoise, false);
    }
  }

  /// One-tap Smart Silence Skip toggle for the player's bottom toolbar.
  static Future<void> toggleSilenceSkip(ProviderContainer container) async {
    final rt = _VideoAiRuntime.instance;
    HapticFeedback.selectionClick();
    rt.setToggleBusy(busyKeySilence, true);
    try {
      if (!rt.silenceSkip) {
        if (rt.isScanningSilence) {
          rt.cancelSilenceScan();
          _showAiToast('Silence scan cancelled');
          return;
        }
        final videoPath = _aiLocalVideoPath(container);
        if (videoPath == null) {
          _showAiToast('Silence Skip works on local video files.');
          return;
        }
        if (!rt.startTask('Scanning silent pauses...')) {
          _showAiToast('Another AI task is already running.', ms: 2000);
          return;
        }
        try {
          final gaps = await rt.detectSilences(videoPath);
          if (gaps == null) return; // Cancelled.
          if (gaps.isEmpty) {
            _showAiToast('No long silent pauses found.');
            return;
          }
          rt.silenceSkip = true;
          rt.silenceNotifier.value = true;
          rt.startSilenceMonitor(container, videoPath);
          _showAiToast('Silence Skip ON (${gaps.length} pauses)');
        } catch (e) {
          _showAiToast('Silence Skip failed: $e', ms: 2400);
        } finally {
          rt.finishTask();
        }
        return;
      }
      rt.silenceSkip = false;
      rt.silenceNotifier.value = false;
      rt.stopSilenceMonitor();
      _showAiToast('Silence Skip OFF');
    } finally {
      rt.setToggleBusy(busyKeySilence, false);
    }
  }

  /// One-tap Live Captions toggle for the player's bottom toolbar.
  static Future<void> toggleLiveCaptions(ProviderContainer container) async {
    final service = StreamingCaptionService.instance;
    HapticFeedback.selectionClick();
    if (service.isRunning.value) {
      setQuickToggleBusy(busyKeyCaptions, true);
      try {
        await service.stop(flush: true);
      } finally {
        setQuickToggleBusy(busyKeyCaptions, false);
      }
      return;
    }
    final videoPath = _aiLocalVideoPath(container);
    if (videoPath == null) {
      _showAiToast('Live Captions work on local video files.');
      return;
    }
    setQuickToggleBusy(busyKeyCaptions, true);
    try {
      final started = await service.start(
        videoPath: videoPath,
        position: () => container.read(videoPlayerProvider).position,
        currentPath: () => container.read(videoPlayerProvider).currentUrl,
        isPlaying: () => container.read(videoPlayerProvider).isPlaying,
        preferMultilingual: container
            .read(settingsProvider)
            .preferMultilingualLiveCaptions,
      );
      if (!started) {
        _showAiToast(
          'Download a Live Captions model in Settings → AI Models '
          '(Instant English, or Hindi + 40 Languages), or use Auto Subtitles.',
          ms: 3000,
        );
        return;
      }
      _showAiToast('Live captions ON (offline)');
    } finally {
      setQuickToggleBusy(busyKeyCaptions, false);
    }
  }

  /// Public busy-state setter so the bottom sheet's own long-running toggles
  /// can drive the toolbar buttons' progress indicators too.
  static void setQuickToggleBusy(String key, bool busy) =>
      _VideoAiRuntime.instance.setToggleBusy(key, busy);

  @override
  ConsumerState<VideoPlayerAiToolsSheet> createState() =>
      _VideoPlayerAiToolsSheetState();
}

class _VideoPlayerAiToolsSheetState
    extends ConsumerState<VideoPlayerAiToolsSheet> {
  final _rt = _VideoAiRuntime.instance;

  /// App-level container: safe to use from monitors that outlive this sheet.
  ProviderContainer get _container =>
      ProviderScope.containerOf(context, listen: false);

  void _toast(String msg, {SnackBarAction? action, int ms = 1800}) {
    final messenger =
        _rootScaffoldMessenger() ??
        (mounted ? ScaffoldMessenger.maybeOf(context) : null);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: Duration(milliseconds: ms),
          action: action,
        ),
      );
  }

  /// Claims the single background task slot and dismisses the sheet so the
  /// player's compact top spinner shows progress while the user keeps
  /// watching. Returns false (with a toast) when another task is running.
  bool _beginBackgroundTask(String label) {
    if (!_rt.startTask(label)) {
      _toast('Another AI task is already running.', ms: 2000);
      return false;
    }
    HapticFeedback.selectionClick();
    if (mounted) {
      final route = ModalRoute.of(context);
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
      }
    }
    return true;
  }

  String? _localVideoPath() {
    if (!mounted) return null;
    final p = ref.read(videoPlayerProvider).currentUrl;
    if (p.isEmpty ||
        p.startsWith('http://') ||
        p.startsWith('https://') ||
        !File(p).existsSync()) {
      return null;
    }
    return p;
  }

  String _fmtTime(Duration d) {
    final total = d.inSeconds.clamp(0, 86400);
    final h = total ~/ 3600;
    final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  String _formatSrtTime(Duration d) {
    final totalMs = d.inMilliseconds.clamp(0, 86400000);
    final h = (totalMs ~/ 3600000).toString().padLeft(2, '0');
    final m = ((totalMs % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
    final ms = (totalMs % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }

  String _segmentsToSrt(List<CaptionSegment> segments) {
    final buf = StringBuffer();
    for (int i = 0; i < segments.length; i++) {
      final seg = segments[i];
      buf.writeln('${i + 1}');
      buf.writeln(
        '${_formatSrtTime(seg.start)} --> ${_formatSrtTime(seg.end)}',
      );
      buf.writeln(seg.text.trim());
      buf.writeln();
    }
    return buf.toString();
  }

  // ── Tool 1: Auto Subtitles ────────────────────────────────────────────────
  Future<void> _generateAutoSubtitles() async {
    if (!mounted) return;
    if (_rt.isTaskRunning) {
      _toast('Another AI task is already running.', ms: 2000);
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Auto Subtitles works on local video files.');
      return;
    }
    final container = _container;
    if (!_beginBackgroundTask('Preparing subtitles...')) return;
    try {
      final res = await AiMediaService.instance.generateCaptions(
        videoPath: videoPath,
        onProgress: (_, label) {
          // Show live stage/progress in the player pill while the task keeps
          // running after the tools sheet is dismissed.
          if (_rt.isTaskRunning) _rt.taskStatus.value = label;
        },
      );
      if (!res.success || res.data == null || res.data!.isEmpty) {
        final msg = res.error ?? 'No speech detected in this video.';
        final needsModel = msg.toLowerCase().contains('not downloaded');
        _toast(
          msg,
          action: needsModel
              ? SnackBarAction(label: 'Open', onPressed: _openAiSettings)
              : null,
          ms: 2800,
        );
        return;
      }

      final segments = res.data!;
      _rt.cacheCaptions(videoPath, segments);

      final baseDir =
          await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final subDir = Directory('${baseDir.path}/SlideUp_Captions');
      if (!await subDir.exists()) await subDir.create(recursive: true);
      final srtPath =
          '${subDir.path}/auto_sub_${DateTime.now().microsecondsSinceEpoch}.srt';
      await File(srtPath).writeAsString(_segmentsToSrt(segments), flush: true);

      // Drop the previous generated file: it is replaced by the new one.
      final previousSrt = _rt.lastSrtPath;
      _rt.lastSrtPath = srtPath;
      if (previousSrt != null && previousSrt != srtPath) {
        try {
          final old = File(previousSrt);
          if (await old.exists()) await old.delete();
        } catch (_) {
          // Best-effort cleanup only.
        }
      }

      // Only attach the subtitle if the user is still watching this video.
      final stillOnSameVideo =
          container.read(videoPlayerProvider).currentUrl == videoPath;
      if (stillOnSameVideo) {
        await container
            .read(videoPlayerProvider.notifier)
            .loadExternalSubtitle(srtPath);
        HapticFeedback.mediumImpact();
        _toast('Subtitles loaded (${segments.length} lines)', ms: 2200);
      } else {
        _toast('Subtitles ready (${segments.length} lines)', ms: 2200);
      }
    } catch (e) {
      _toast('Subtitle generation failed: $e', ms: 2600);
    } finally {
      _rt.finishTask();
    }
  }

  // ── Tool 1b: Live Captions (streaming) ────────────────────────────────────
  Future<void> _toggleLiveCaptions(bool value) async {
    final service = StreamingCaptionService.instance;
    HapticFeedback.selectionClick();
    if (!value) {
      await service.stop(flush: true);
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Live Captions work on local video files.');
      return;
    }
    final container = _container;
    _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyCaptions, true);
    try {
      final started = await service.start(
        videoPath: videoPath,
        position: () => container.read(videoPlayerProvider).position,
        currentPath: () => container.read(videoPlayerProvider).currentUrl,
        isPlaying: () => container.read(videoPlayerProvider).isPlaying,
        preferMultilingual: container
            .read(settingsProvider)
            .preferMultilingualLiveCaptions,
      );
      // Model preparation can take a while; the sheet may have been dismissed.
      if (!mounted) return;
      if (!started) {
        _toast(
          'Download a Live Captions model in Settings → AI Models '
          '(Instant English, or Hindi + 40 Languages). Generating subtitles…',
          ms: 3000,
        );
        await _generateAutoSubtitles();
        return;
      }
      _toast('Live captions ON (offline)', ms: 1800);
    } finally {
      _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyCaptions, false);
    }
  }

  // ── Tool 2: Transcript Search ─────────────────────────────────────────────
  Future<void> _openTranscriptSearch() async {
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Transcript Search works on local video files.');
      return;
    }
    final segs = _rt.cachedCaptions[videoPath];
    if (segs == null || segs.isEmpty) {
      _toast('Generate Auto Subtitles first to search transcript.', ms: 2400);
      return;
    }
    HapticFeedback.selectionClick();
    final picked = await showModalBottomSheet<Duration>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black26,
      builder: (_) => _TranscriptSearchSheet(segments: segs, fmtTime: _fmtTime),
    );
    if (picked != null && mounted) {
      await ref.read(videoPlayerProvider.notifier).seek(picked);
      if (mounted) Navigator.pop(context);
    }
  }

  // ── Tool 3: Voice Readout (TTS) ───────────────────────────────────────────
  Future<void> _toggleTtsReadout(bool value) async {
    final videoPath = _localVideoPath();
    if (value && videoPath == null) {
      _toast('Voice Readout works on local video files.');
      return;
    }
    if (value && (_rt.cachedCaptions[videoPath]?.isEmpty ?? true)) {
      _toast('Generate Auto Subtitles first for Voice Readout.', ms: 2400);
      return;
    }
    if (value && (TtsController.instance.currentModelPath?.isEmpty ?? true)) {
      _toast('Select/download a TTS voice model in Settings first.', ms: 2500);
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _rt.ttsReadout = value);
    if (value && videoPath != null) {
      _rt.startTtsMonitor(_container, videoPath);
      _toast('Voice Readout ON');
    } else {
      _rt.stopTtsMonitor();
      _toast('Voice Readout OFF');
    }
  }

  // ── Tools 4 & 5: Dialogue Boost & Noise Reduction (Safe native volume) ───
  Future<void> _applyLiveAudioFilters() async {
    await _rt.applyAudioEnhancement(ref);
  }

  Future<void> _toggleDialogueBoost(bool value) async {
    HapticFeedback.selectionClick();
    _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyDialogue, true);
    try {
      setState(() => _rt.dialogueBoost = value);
      _rt.dialogueNotifier.value = value;
      await _applyLiveAudioFilters();
      _toast('Dialogue Gain ${value ? 'ON (volume up)' : 'OFF'}');
    } finally {
      _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyDialogue, false);
    }
  }

  Future<void> _toggleNoiseReduction(bool value) async {
    HapticFeedback.selectionClick();
    _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyNoise, true);
    try {
      setState(() => _rt.noiseReduction = value);
      _rt.noiseNotifier.value = value;
      await _applyLiveAudioFilters();
      _toast(
        value
            ? 'Soft Volume Trim ON (lowers playback volume)'
            : 'Soft Volume Trim OFF',
        ms: 2400,
      );
    } finally {
      _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyNoise, false);
    }
  }

  Future<void> _openUpscalerPicker() async {
    HapticFeedback.selectionClick();
    await DeviceCapabilityService.instance.ensureDetected(
      enabled: ref.read(settingsProvider).autoLowEndMode,
    );
    if (DeviceCapabilityService.instance.isLowEnd) {
      _toast(
        'AI Upscaler is disabled on this device (Low-End Mode).',
        ms: 2600,
      );
      return;
    }
    final specs = AiModelSpec.catalog
        .where((m) => m.category == AiModelCategory.upscaling)
        .toList();
    final statuses = <String, String?>{};
    for (final s in specs) {
      statuses[s.id] = await AiModelManager.instance.getLocalPathIfDownloaded(
        s.id,
      );
    }
    if (!mounted) return;

    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black26,
      builder: (sheetCtx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetCtx).size.height * 0.60,
            ),
            decoration: const BoxDecoration(
              color: Color(0x88101018),
              borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              border: Border(top: BorderSide(color: Color(0x2EFFFFFF))),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.hd_rounded,
                          color: Color(0xFF06B6D4),
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        const Expanded(
                          child: Text(
                            'AI Upscaler Models',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white70,
                            size: 18,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.pop(sheetCtx),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Color(0x18FFFFFF)),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      children: [
                        ListTile(
                          dense: true,
                          leading: const Icon(
                            Icons.block_rounded,
                            color: Colors.white54,
                            size: 18,
                          ),
                          title: const Text(
                            'Off (Original)',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                            ),
                          ),
                          trailing: _rt.activeUpscalerId == null
                              ? const Icon(
                                  Icons.check_circle,
                                  color: Color(0xFF06B6D4),
                                  size: 18,
                                )
                              : null,
                          onTap: () => Navigator.pop(sheetCtx, '__off__'),
                        ),
                        for (final spec in specs)
                          () {
                            final isShader = spec.fileName.endsWith('.glsl');
                            final localPath = statuses[spec.id];
                            final downloaded = localPath != null;
                            final selected = _rt.activeUpscalerId == spec.id;
                            return ListTile(
                              dense: true,
                              leading: Icon(
                                spec.icon,
                                color: downloaded
                                    ? spec.accent
                                    : Colors.white38,
                                size: 18,
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      spec.title,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          (isShader
                                                  ? const Color(0xFF06B6D4)
                                                  : Colors.orange)
                                              .withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      isShader ? 'LIVE GPU' : 'OFFLINE',
                                      style: TextStyle(
                                        fontSize: 8.5,
                                        fontWeight: FontWeight.w700,
                                        color: isShader
                                            ? const Color(0xFF06B6D4)
                                            : Colors.orange,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                downloaded
                                    ? (isShader
                                          ? 'Ready for live mpv playback'
                                          : 'Downloaded (for offline/snapshot use)')
                                    : '${spec.estimatedSizeLabel} · Download in Settings',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10.5,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: selected
                                  ? const Icon(
                                      Icons.check_circle,
                                      color: Color(0xFF06B6D4),
                                      size: 18,
                                    )
                                  : Icon(
                                      downloaded
                                          ? Icons.chevron_right_rounded
                                          : Icons.download_rounded,
                                      color: Colors.white38,
                                      size: 18,
                                    ),
                              onTap: () => Navigator.pop(sheetCtx, spec.id),
                            );
                          }(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (chosen == null || !mounted) return;
    if (chosen == '__off__') {
      setState(() => _rt.activeUpscalerId = null);
      await ref.read(videoPlayerProvider.notifier).setGlslShader('');
      _toast('AI Upscaler OFF');
      return;
    }

    final spec = AiModelSpec.byId(chosen);
    if (spec == null) return;
    final localPath = statuses[chosen];
    if (localPath == null) {
      _toast(
        'Download ${spec.title} in Settings → AI Models.',
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
        ),
        ms: 2800,
      );
      return;
    }

    if (spec.fileName.endsWith('.glsl')) {
      final ok = await ref
          .read(videoPlayerProvider.notifier)
          .setGlslShader(localPath);
      if (!ok) {
        setState(() => _rt.activeUpscalerId = null);
        _toast(
          'Live GPU shader is not supported by this device\'s video output.',
          ms: 2800,
        );
        return;
      }
      setState(() => _rt.activeUpscalerId = spec.id);
      _toast('Live GPU Upscaler ON: ${spec.title}');
    } else {
      _toast(
        '${spec.title} is downloaded for offline/snapshot use. Use FSRCNNX x2 (LIVE GPU) for real-time playback.',
        ms: 3200,
      );
    }
  }

  Future<void> _toggleEnhanceQuality(bool value) async {
    HapticFeedback.selectionClick();
    _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyEnhance, true);
    try {
      setState(() => _rt.enhanceQuality = value);
      _rt.enhanceNotifier.value = value;
      final ok = await ref
          .read(videoPlayerProvider.notifier)
          .setVideoEnhance(value);
      if (!ok && value) {
        setState(() => _rt.enhanceQuality = false);
        _rt.enhanceNotifier.value = false;
        await ref.read(videoPlayerProvider.notifier).setVideoEnhance(false);
        _toast('Enhance Quality is not supported by this video output.');
        return;
      }
      _toast('Enhance Quality ${value ? 'ON' : 'OFF'}');
    } finally {
      _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeyEnhance, false);
    }
  }

  // ── Helper: Detect silent gaps via FFmpeg silencedetect ──────────────────
  /// Returns the detected silent gaps, or `null` when the scan was cancelled.
  Future<List<({Duration start, Duration end})>?> _detectSilences(
    String videoPath, {
    int maxSeconds = 0,
  }) =>
      _rt.detectSilences(videoPath, maxSeconds: maxSeconds);

  // ── Tool 6: Smart Silence Skip ────────────────────────────────────────────
  Future<void> _toggleSilenceSkip(bool value) async {
    if (!value) {
      HapticFeedback.selectionClick();
      setState(() => _rt.silenceSkip = false);
      _rt.silenceNotifier.value = false;
      _rt.stopSilenceMonitor();
      _toast('Silence Skip OFF');
      return;
    }
    if (_rt.isScanningSilence) {
      // A scan is already running: tapping the tile again cancels it.
      _rt.cancelSilenceScan();
      _toast('Silence scan cancelled');
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Silence Skip works on local video files.');
      return;
    }
    final container = _container;
    if (!_beginBackgroundTask('Scanning silent pauses...')) return;
    _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeySilence, true);
    try {
      final gaps = await _detectSilences(videoPath);
      if (gaps == null) return; // Cancelled.
      if (gaps.isEmpty) {
        _toast('No long silent pauses found.');
        return;
      }
      _rt.silenceSkip = true;
      _rt.silenceNotifier.value = true;
      _rt.startSilenceMonitor(container, videoPath);
      _toast('Silence Skip ON (${gaps.length} pauses)');
    } catch (e) {
      _toast('Silence scan failed: $e');
    } finally {
      _rt.setToggleBusy(VideoPlayerAiToolsSheet.busyKeySilence, false);
      _rt.finishTask();
    }
  }

  // ── Tool 7: Auto Chapters ─────────────────────────────────────────────────
  /// Shows the chapter picker on the root overlay. The AI tools sheet is
  /// already dismissed while chapters are detected, so this must not depend
  /// on the sheet's own [BuildContext].
  Future<Duration?> _showChaptersPicker(
    List<({Duration start, String title})> chapters,
  ) {
    final hostContext = rootNavigatorKey.currentState?.overlay?.context;
    if (hostContext == null) return Future.value(null);
    return showModalBottomSheet<Duration>(
      context: hostContext,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black26,
      builder: (_) => _ChaptersSheet(chapters: chapters, fmtTime: _fmtTime),
    );
  }

  Future<void> _openAutoChapters() async {
    if (_rt.isTaskRunning) {
      _toast('Another AI task is already running.', ms: 2000);
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Auto Chapters works on local video files.');
      return;
    }
    final container = _container;
    if (!_beginBackgroundTask('Detecting chapters...')) return;
    try {
      final total = container.read(videoPlayerProvider).duration;
      final chapters = <({Duration start, String title})>[
        (start: Duration.zero, title: 'Start'),
      ];
      final segs = _rt.cachedCaptions[videoPath];
      if (segs != null && segs.length >= 2) {
        Duration last = Duration.zero;
        for (final s in segs) {
          if (s.start - last >= const Duration(seconds: 25)) {
            final clean = s.text.trim();
            final title = clean.length > 36
                ? '${clean.substring(0, 36)}…'
                : clean;
            chapters.add((
              start: s.start,
              title: title.isEmpty ? 'Section' : title,
            ));
            last = s.start;
          }
        }
      } else {
        final gaps = await _detectSilences(videoPath);
        if (gaps == null) return; // Cancelled.
        Duration last = Duration.zero;
        int n = 2;
        for (final g in gaps) {
          if (g.end - last >= const Duration(seconds: 20)) {
            chapters.add((start: g.end, title: 'Chapter $n'));
            last = g.end;
            n++;
          }
        }
      }
      if (chapters.length == 1 && total > const Duration(seconds: 60)) {
        final step = Duration(seconds: (total.inSeconds ~/ 4).clamp(15, 600));
        for (int i = 1; i <= 3; i++) {
          chapters.add((start: step * i, title: 'Part ${i + 1}'));
        }
      }
      // The AI tools sheet auto-dismisses for background tasks; present the
      // chapter picker over the root navigator instead of a disposed context.
      final picked = await _showChaptersPicker(chapters);
      if (picked != null) {
        await container.read(videoPlayerProvider.notifier).seek(picked);
      }
    } catch (e) {
      _toast('Chapter detection failed: $e');
    } finally {
      _rt.finishTask();
    }
  }

  // ── Tool 8: Highlight Snapshot ────────────────────────────────────────────
  Future<void> _captureHighlightSnapshot() async {
    if (_rt.isTaskRunning) {
      _toast('Another AI task is already running.', ms: 2000);
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Snapshot works on local video files.');
      return;
    }
    final container = _container;
    final pos = container.read(videoPlayerProvider).position;
    if (!_beginBackgroundTask('Saving high-quality snapshot...')) return;
    try {
      final sec = (pos.inMilliseconds / 1000.0).toStringAsFixed(3);
      final base =
          await DownloadLocationHelper.configuredDirectory() ??
          await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final dir = Directory('${base.path}/SlideUp_Snapshots');
      if (!await dir.exists()) await dir.create(recursive: true);
      final outPath =
          '${dir.path}/snapshot_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-ss',
        sec,
        '-i',
        videoPath,
        '-frames:v',
        '1',
        '-q:v',
        '2',
        outPath,
      ]);
      final rc = await session.getReturnCode();
      final ok = ReturnCode.isSuccess(rc) && await File(outPath).exists();
      if (ok) {
        // Make the saved file visible to the gallery / MediaStore.
        await SafService.instance.scanFile(outPath);
      }
      if (ok) {
        HapticFeedback.mediumImpact();
        _toast('Snapshot saved (${_fmtTime(pos)})', ms: 2200);
      } else {
        _toast('Failed to capture snapshot.');
      }
    } catch (e) {
      _toast('Snapshot error: $e');
    } finally {
      _rt.finishTask();
    }
  }

  // ── Tool 9: Skip Intro Detector ───────────────────────────────────────────
  Future<void> _toggleSkipIntro(bool value) async {
    if (!value) {
      HapticFeedback.selectionClick();
      setState(() => _rt.skipIntro = false);
      _toast('Skip Intro Detector OFF');
      return;
    }
    if (_rt.isTaskRunning) {
      _toast('Another AI task is already running.', ms: 2000);
      return;
    }
    final videoPath = _localVideoPath();
    if (videoPath == null) {
      _toast('Skip Intro works on local video files.');
      return;
    }
    final container = _container;
    _rt.skipIntro = true;
    if (!_beginBackgroundTask('Checking opening intro...')) {
      _rt.skipIntro = false;
      return;
    }
    try {
      final gaps = await _detectSilences(videoPath, maxSeconds: 120);
      if (gaps == null) return; // Cancelled.
      final introEnd = gaps
          .where((g) => g.end >= const Duration(seconds: 8))
          .firstOrNull
          ?.end;
      if (introEnd != null) {
        _toast(
          'Intro detected until ${_fmtTime(introEnd)}',
          action: SnackBarAction(
            label: 'Skip',
            onPressed: () {
              container.read(videoPlayerProvider.notifier).seek(introEnd);
            },
          ),
          ms: 3500,
        );
      } else {
        await container
            .read(videoPlayerProvider.notifier)
            .skipIntroFromPrompt();
        _toast('Skip Intro active');
      }
    } catch (_) {
      _toast('Skip Intro active');
    } finally {
      // One-shot detector: don't leave the switch stuck ON.
      _rt.skipIntro = false;
      _rt.finishTask();
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.62;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          constraints: BoxConstraints(maxHeight: maxH),
          decoration: const BoxDecoration(
            color: Color(0x7A101018),
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
            border: Border(top: BorderSide(color: Color(0x2EFFFFFF))),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 8, bottom: 4),
                    width: 34,
                    height: 3.5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 6, 6),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: const Color(
                            0xFF5B8CFF,
                          ).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.auto_awesome_rounded,
                          color: Color(0xFF5B8CFF),
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'AI Tools',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'On-device · Offline',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Color(0x18FFFFFF)),
                ValueListenableBuilder<String?>(
                  valueListenable: _rt.taskStatus,
                  builder: (context, status, _) {
                    if (status == null) return const SizedBox.shrink();
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const LinearProgressIndicator(minHeight: 2.5),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              status,
                              style: const TextStyle(
                                color: Color(0xFF5B8CFF),
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                Flexible(
                  child: ValueListenableBuilder<String?>(
                    valueListenable: _rt.taskStatus,
                    builder: (context, _, _) => ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      children: [
                        _sectionLabel('SUBTITLES & SPEECH'),
                        _actionTile(
                          icon: Icons.subtitles_outlined,
                          accent: const Color(0xFF5B8CFF),
                          title: 'Auto Subtitles',
                          subtitle: 'Offline .srt captions, 99 languages',
                          onTap: _generateAutoSubtitles,
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable:
                              StreamingCaptionService.instance.isRunning,
                          builder: (context, running, _) => _toggleTile(
                            icon: Icons.mic_rounded,
                            accent: const Color(0xFFF59E0B),
                            title: 'Live Captions',
                            subtitle: ref
                                    .watch(settingsProvider)
                                    .preferMultilingualLiveCaptions
                                ? 'Multi-language (Hindi + 40) low-CPU live captions'
                                : 'Instant real-time English captions',
                            value: running,
                            onChanged: _toggleLiveCaptions,
                          ),
                        ),
                        _actionTile(
                          icon: Icons.manage_search_rounded,
                          accent: const Color(0xFF38BDF8),
                          title: 'Transcript Search',
                          subtitle: 'Jump straight to any spoken word',
                          onTap: _openTranscriptSearch,
                        ),
                        _toggleTile(
                          icon: Icons.record_voice_over_outlined,
                          accent: const Color(0xFF818CF8),
                          title: 'Voice Readout (TTS)',
                          subtitle: 'Read subtitles aloud offline',
                          value: _rt.ttsReadout,
                          onChanged: _toggleTtsReadout,
                        ),
                        const SizedBox(height: 8),
                        _sectionLabel('SMART AUDIO'),
                        _toggleTile(
                          icon: Icons.graphic_eq_rounded,
                          accent: const Color(0xFF10B981),
                          title: 'Dialogue Gain',
                          subtitle: 'Boost playback volume for quiet dialogue',
                          value: _rt.dialogueBoost,
                          onChanged: _toggleDialogueBoost,
                        ),
                        _toggleTile(
                          icon: Icons.noise_aware_rounded,
                          accent: const Color(0xFF34D399),
                          title: 'Soft Volume Trim',
                          subtitle: 'Lower playback volume to reduce loudness',
                          value: _rt.noiseReduction,
                          onChanged: _toggleNoiseReduction,
                        ),
                        _toggleTile(
                          icon: Icons.fast_forward_rounded,
                          accent: const Color(0xFFF59E0B),
                          title: 'Smart Silence Skip',
                          subtitle: 'Auto-skip quiet pauses',
                          value: _rt.silenceSkip,
                          onChanged: _toggleSilenceSkip,
                        ),
                        const SizedBox(height: 8),
                        _sectionLabel('SMART VIEWING'),
                        _toggleTile(
                          icon: Icons.hd_outlined,
                          accent: const Color(0xFF06B6D4),
                          title: 'Enhance Quality',
                          subtitle: 'Live sharpness & color pop (real-time)',
                          value: _rt.enhanceQuality,
                          onChanged: _toggleEnhanceQuality,
                        ),
                        _actionTile(
                          icon: Icons.auto_awesome_motion_rounded,
                          accent: const Color(0xFF38BDF8),
                          title: 'AI Upscaler Model',
                          subtitle: _rt.activeUpscalerId == null
                              ? 'FSRCNNX live shader & ONNX models'
                              : (AiModelSpec.byId(
                                      _rt.activeUpscalerId!,
                                    )?.title ??
                                    'Active'),
                          onTap: _openUpscalerPicker,
                        ),
                        _actionTile(
                          icon: Icons.view_timeline_outlined,
                          accent: const Color(0xFFE040FB),
                          title: 'Auto Chapters',
                          subtitle: 'Detect topic timestamps automatically',
                          onTap: _openAutoChapters,
                        ),
                        _actionTile(
                          icon: Icons.camera_enhance_outlined,
                          accent: const Color(0xFFFB7185),
                          title: 'Highlight Snapshot',
                          subtitle: 'Save best sharp frame from scene',
                          onTap: _captureHighlightSnapshot,
                        ),
                        _toggleTile(
                          icon: Icons.skip_next_rounded,
                          accent: const Color(0xFFA78BFA),
                          title: 'Skip Intro Detector',
                          subtitle: 'Auto-detect intro segment',
                          value: _rt.skipIntro,
                          onChanged: _toggleSkipIntro,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white38,
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.8,
      ),
    ),
  );

  Widget _actionTile({
    required IconData icon,
    required Color accent,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0x14FFFFFF)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              _iconBadge(icon, accent),
              const SizedBox(width: 10),
              Expanded(child: _titleBlock(title, subtitle)),
              const Icon(
                Icons.chevron_right_rounded,
                color: Colors.white38,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toggleTile({
    required IconData icon,
    required Color accent,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: value
            ? accent.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: value
              ? accent.withValues(alpha: 0.45)
              : const Color(0x14FFFFFF),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          child: Row(
            children: [
              _iconBadge(icon, accent),
              const SizedBox(width: 10),
              Expanded(child: _titleBlock(title, subtitle)),
              Transform.scale(
                scale: 0.8,
                child: Switch(
                  value: value,
                  onChanged: onChanged,
                  activeColor: accent,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconBadge(IconData icon, Color accent) => Container(
    width: 32,
    height: 32,
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(icon, color: accent, size: 17),
  );

  Widget _titleBlock(String title, String subtitle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      Text(
        subtitle,
        style: const TextStyle(color: Colors.white54, fontSize: 10.5),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ],
  );
}

class _TranscriptSearchSheet extends StatefulWidget {
  final List<CaptionSegment> segments;
  final String Function(Duration) fmtTime;
  const _TranscriptSearchSheet({required this.segments, required this.fmtTime});

  @override
  State<_TranscriptSearchSheet> createState() => _TranscriptSearchSheetState();
}

class _TranscriptSearchSheetState extends State<_TranscriptSearchSheet> {
  final _ctrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.segments
        : widget.segments
              .where((s) => s.text.toLowerCase().contains(q))
              .toList();
    final h = MediaQuery.of(context).size.height * 0.56;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          height: h,
          decoration: const BoxDecoration(
            color: Color(0x88101018),
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
            border: Border(top: BorderSide(color: Color(0x2EFFFFFF))),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.manage_search_rounded,
                        color: Color(0xFF38BDF8),
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'Transcript Search',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white70,
                          size: 18,
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: TextField(
                    controller: _ctrl,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    decoration: const InputDecoration(
                      hintText: 'Search spoken words...',
                      hintStyle: TextStyle(color: Colors.white38),
                      prefixIcon: Icon(Icons.search, size: 18),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'No matching lines',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final seg = filtered[i];
                            return ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 0,
                              ),
                              leading: Text(
                                widget.fmtTime(seg.start),
                                style: const TextStyle(
                                  color: Color(0xFF38BDF8),
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              title: Text(
                                seg.text,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () => Navigator.pop(context, seg.start),
                            );
                          },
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

class _ChaptersSheet extends StatelessWidget {
  final List<({Duration start, String title})> chapters;
  final String Function(Duration) fmtTime;
  const _ChaptersSheet({required this.chapters, required this.fmtTime});

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height * 0.48;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          height: h,
          decoration: const BoxDecoration(
            color: Color(0x88101018),
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
            border: Border(top: BorderSide(color: Color(0x2EFFFFFF))),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.view_timeline_outlined,
                        color: Color(0xFFE040FB),
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'Auto Chapters',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white70,
                          size: 18,
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Color(0x18FFFFFF)),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    itemCount: chapters.length,
                    itemBuilder: (_, i) {
                      final ch = chapters[i];
                      return ListTile(
                        dense: true,
                        leading: Text(
                          fmtTime(ch.start),
                          style: const TextStyle(
                            color: Color(0xFFE040FB),
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                        title: Text(
                          ch.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                          ),
                        ),
                        onTap: () => Navigator.pop(context, ch.start),
                      );
                    },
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
