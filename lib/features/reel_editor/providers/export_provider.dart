import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/reel_editor_state.dart';
import '../models/canvas_preset.dart';
import '../models/reel_project.dart';
import '../engine/export/ffmpeg_engine.dart';
import '../core/errors/reel_exceptions.dart';
import '../core/logging/reel_logger.dart';
import 'autosave_provider.dart';
import '../services/export_notification_service.dart';

/// Reel export controller — real FFmpegKit execution with statistics-driven
/// progress, stage labels, cancellation and return-code verification.
///
/// The command is produced by [FfmpegEngine.buildCommand] (a single source of
/// truth) and executed via `FFmpegKit.executeWithArgumentsAsync`. Arguments are
/// passed as a list (not a shell string), so paths containing spaces are safe.
/// Progress comes from the real per-session StatisticsCallback time divided by
/// the project duration — the UI reflects actual encoding progress, not a
/// simulated timer.
class ReelExportNotifier extends StateNotifier<ExportState> {
  ReelExportNotifier(this._ref) : super(const ExportState());

  final Ref _ref;

  int? _sessionId;
  bool _cancelled = false;
  bool _disposed = false;
  bool _busy = false;
  String? _activeOutput;
  // ffprobe is comparatively slow; a clip can be probed several times in one
  // export (normalize + single-pass fallback). Cache per source path.
  final Map<String, bool> _audioStreamCache = {};

  bool get isBusy => _busy;

  @override
  void dispose() {
    _disposed = true;
    _cancelled = true;
    // Do not leave an encode writing to disk after the provider is gone.
    final id = _sessionId;
    if (id != null) {
      try {
        FFmpegKit.cancel(id);
      } catch (_) {}
    }
    super.dispose();
  }

  /// Callbacks are invoked on plugin threads. They must never throw into the
  /// root zone and must never write state once this notifier is disposed.
  void _setState(ExportState next) {
    if (!_disposed) state = next;
  }

  Future<Map<String, String>> _extractStickers(ReelProject project) async {
    final map = <String, String>{};
    if (project.stickerLayers.isEmpty) return map;
    final tmpDir = Directory('${Directory.systemTemp.path}/reel_stickers');
    if (!await tmpDir.exists()) {
      await tmpDir.create(recursive: true);
    }
    for (final s in project.stickerLayers) {
      if (s.asset.isEmpty) continue;
      try {
        final safeName = s.asset.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
        final outFile = File('${tmpDir.path}/$safeName');
        if (!await outFile.exists()) {
          final data = await rootBundle.load(s.asset);
          await outFile.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
        }
        map[s.id] = outFile.path;
      } catch (e) {
        debugPrint('sticker extract failed (${s.asset}): $e');
      }
    }
    return map;
  }

  /// Non-blocking async ffprobe check so the UI isolate never stalls on slow
  /// storage. Returns true only when [path] genuinely has an audio stream.
  Future<bool> _hasAudioStream(String path) async {
    final cached = _audioStreamCache[path];
    if (cached != null) return cached;
    final completer = Completer<bool>();
    try {
      await FFprobeKit.getMediaInformationAsync(
        path,
        (session) {
          if (completer.isCompleted) return;
          try {
            final info = session.getMediaInformation();
            if (info == null) {
              completer.complete(false);
              return;
            }
            final hasAudio =
                info.getStreams().any((s) => s.getType() == 'audio');
            completer.complete(hasAudio);
          } catch (_) {
            completer.complete(false);
          }
        },
      );
      final result = await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => false,
      );
      // Only cache a real ffprobe answer, never a timeout fallback.
      if (completer.isCompleted) _audioStreamCache[path] = result;
      return result;
    } catch (e) {
      debugPrint('ffprobe audio check failed: $e');
      return false;
    }
  }

  /// Downscale large image inputs before FFmpeg sees them. FFmpeg decodes the
  /// full source image before `scale` runs, so a 4000x3000 JPEG can allocate
  /// ~48 MB natively per layer. Flutter's codec supports decode-time
  /// downsampling, which keeps this bounded. Images already within [maxSize]
  /// are passed through unchanged. [tag] keeps overlay and sticker temp files
  /// from colliding.
  Future<Map<String, String>> _downscaleInputImages(
    Map<String, String> sources, {
    required int maxSize,
    required String tag,
  }) async {
    final map = <String, String>{};
    if (sources.isEmpty) return map;
    final bound = maxSize.clamp(720, 1920);
    final dir = Directory('${Directory.systemTemp.path}/reel_input_scaled');
    if (!await dir.exists()) await dir.create(recursive: true);

    for (final entry in sources.entries) {
      final id = entry.key;
      final sourcePath = entry.value;
      if (sourcePath.isEmpty) continue;
      final src = File(sourcePath);
      if (!src.existsSync()) continue;
      try {
        final bytes = await src.readAsBytes();
        // Codec-level downsampling keeps native memory bounded; FFmpeg would
        // otherwise decode the full-size source before applying `scale`.
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: bound);
        ui.Image? image;
        try {
          final frame = await codec.getNextFrame();
          image = frame.image;
          // If the width was not reduced, the source was already small.
          if (image.width < bound) {
            map[id] = sourcePath;
            continue;
          }
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) {
            map[id] = sourcePath;
            continue;
          }
          final safeId = id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
          final out = File(
            '${dir.path}/${tag}_${safeId}_${DateTime.now().microsecondsSinceEpoch}.png',
          );
          await out.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
          map[id] = out.path;
        } finally {
          image?.dispose();
          codec.dispose();
        }
      } catch (e) {
        debugPrint('$tag downscale failed ($id): $e');
        map[id] = sourcePath;
      }
    }
    return map;
  }

  /// Render each text layer to a memory-bounded transparent PNG matching
  /// [PreviewCanvas]. Always disposes [TextPainter], [ui.Picture] & [ui.Image].
  Future<Map<String, String>> _renderTextLayers(
    ReelProject project, {
    required double previewWidth,
    required int outW,
    required int outH,
  }) async {
    final map = <String, String>{};
    if (project.textLayers.isEmpty) return map;
    final tmpDir = Directory('${Directory.systemTemp.path}/reel_texts');
    if (!await tmpDir.exists()) {
      await tmpDir.create(recursive: true);
    }
    final safePreviewW =
        (previewWidth.isFinite && previewWidth > 40) ? previewWidth : 340.0;
    final uiScale = outW / safePreviewW;
    final maxW = outW.clamp(64, 1920);
    final maxH = outH.clamp(64, 1920);

    for (final t in project.textLayers) {
      if (t.text.isEmpty) continue;
      TextPainter? tp;
      ui.Picture? picture;
      ui.Image? image;
      try {
        // Bound scale to avoid massive RGBA allocations on low-RAM devices.
        final totalScale = (uiScale * t.scale.clamp(0.2, 5.0)).clamp(0.5, 6.0);
        tp = TextPainter(
          text: TextSpan(
            text: t.text,
            style: TextStyle(
              color: Color(t.color),
              fontSize: t.fontSize.clamp(10.0, 64.0),
              fontFamily: t.fontFamily,
              fontWeight: t.bold ? FontWeight.bold : FontWeight.w700,
              fontStyle: t.italic ? FontStyle.italic : FontStyle.normal,
              letterSpacing: t.letterSpacing,
              shadows: const [
                Shadow(
                  color: Colors.black54,
                  blurRadius: 4,
                  offset: Offset(0, 1),
                ),
              ],
            ),
          ),
          textDirection: TextDirection.ltr,
          textAlign: switch (t.align) {
            0 => TextAlign.left,
            2 => TextAlign.right,
            _ => TextAlign.center,
          },
        )..layout(maxWidth: safePreviewW * 0.85);

        const padX = 8.0;
        const padY = 4.0;
        const shadowPad = 6.0;
        final boxW = tp.width + padX * 2;
        final boxH = tp.height + padY * 2;
        final imgW = ((boxW + shadowPad * 2) * totalScale).ceil().clamp(2, maxW);
        final imgH = ((boxH + shadowPad * 2) * totalScale).ceil().clamp(2, maxH);

        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.scale(totalScale, totalScale);

        if (t.bgColor != 0) {
          final rrect = RRect.fromRectAndRadius(
            Rect.fromLTWH(shadowPad, shadowPad, boxW, boxH),
            const Radius.circular(6),
          );
          canvas.drawRRect(rrect, Paint()..color = Color(t.bgColor));
        }

        tp.paint(canvas, const Offset(shadowPad + padX, shadowPad + padY));

        picture = recorder.endRecording();
        image = await picture.toImage(imgW, imgH);
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) continue;

        final safeId = t.id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
        final outFile = File(
          '${tmpDir.path}/txt_${safeId}_${DateTime.now().microsecondsSinceEpoch}.png',
        );
        await outFile.writeAsBytes(
          byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          ),
          flush: true,
        );
        map[t.id] = outFile.path;
      } catch (e) {
        debugPrint('text render failed (${t.id}): $e');
      } finally {
        image?.dispose();
        picture?.dispose();
        tp?.dispose();
      }
    }
    return map;
  }

  /// Run one FFmpeg command sequentially and wait for its completion.
  Future<({bool ok, String? error})> _runSequentialStep(
    List<String> args,
  ) async {
    if (_cancelled || _disposed) return (ok: false, error: 'Cancelled');
    final completer = Completer<({bool ok, String? error})>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (finished) async {
        _sessionId = null;
        if (completer.isCompleted) return;
        try {
          if (_cancelled) {
            completer.complete((ok: false, error: 'Cancelled'));
            return;
          }
          final rc = await finished.getReturnCode();
          if (ReturnCode.isSuccess(rc)) {
            completer.complete((ok: true, error: null));
          } else {
            final logs = await finished.getAllLogsAsString();
            final err = logs?.trim().isNotEmpty == true
                ? logs!.trim()
                : 'FFmpeg failed (code ${rc?.getValue()})';
            completer.complete((ok: false, error: err));
          }
        } catch (e) {
          if (!completer.isCompleted) {
            completer.complete((ok: false, error: e.toString()));
          }
        }
      },
      (log) {
        try {
          if (log.getLevel() <= 16) {
            debugPrint('reel ffmpeg step: ${log.getMessage()}');
          }
        } catch (_) {}
      },
      null,
    );
    _sessionId = session.getSessionId();
    return completer.future.timeout(
      const Duration(minutes: 30),
      onTimeout: () {
        FFmpegKit.cancel(session.getSessionId());
        return (ok: false, error: 'Export step timed out');
      },
    );
  }

  /// Two-pass low-memory export pipeline used when `videoTracks.length > 2`
  /// or `totalLayers > 2`:
  /// - Pass 1: Normalize each clip ONE AT A TIME (only 1 decoder alive), then
  ///   join with xfade transitions or a concat demuxer (`-c copy`).
  /// - Pass 2: Apply global filter, shapes, audio & image layers in one
  ///   filter graph whenever the bounded image inputs fit the memory budget.
  /// When no transition is usable, all clips are joined in a single
  /// `-c copy` concat pass, and a project with no visual work is copied
  /// straight to the output — both avoid unnecessary full re-encodes.
  Future<String?> _runTwoPassExport({
    required ReelProject project,
    required String outputPath,
    required CanvasConfig? canvasConfig,
    required double previewWidth,
    required Map<String, String> stickerFiles,
    required Map<String, String> textFiles,
    required Map<String, String> overlayFiles,
  }) async {
    final engine = FfmpegEngine();
    final dims = FfmpegEngine.resolveOutputSize(project, canvasConfig);
    final outW = dims.width;
    final outH = dims.height;
    final fps = project.exportPreset.fps.clamp(15, 60);
    final safePreviewW =
        (previewWidth.isFinite && previewWidth > 40) ? previewWidth : 340.0;
    final uiScale = outW / safePreviewW;
    final bgRgb = ((canvasConfig?.backgroundColor ?? 0xFF000000) & 0xFFFFFF)
        .toRadixString(16)
        .padLeft(6, '0');
    final bgHex = '0x$bgRgb';

    final tempFiles = <String>[];
    // One work dir per export: a cancelled export's cleanup must never delete
    // the intermediate files of an export started right after it.
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final workDir = Directory('${Directory.systemTemp.path}/reel_twopass_$stamp');
    if (!await workDir.exists()) await workDir.create(recursive: true);

    try {
      // Collect visual layers in exact zIndex order.
      final allLayers = <({int z, String kind, Object data})>[
        for (final o in project.overlayTracks)
          if (o.imagePath.isNotEmpty && File(o.imagePath).existsSync())
            (z: o.zIndex, kind: 'overlay', data: o),
        for (final s in project.stickerLayers)
          if (stickerFiles.containsKey(s.id) &&
              File(stickerFiles[s.id]!).existsSync())
            (z: s.zIndex, kind: 'sticker', data: s),
        for (final t in project.textLayers)
          if (t.text.isNotEmpty) (z: t.zIndex, kind: 'text', data: t),
      ]..sort((a, b) => a.z.compareTo(b.z));

      final batches = <List<({String kind, Object data})>>[];
      // Every image input is decode-time downscaled, so several can share one
      // filter graph. Cap by native RGBA frame budget instead of a fixed input
      // count: at 1080p all layers are composited in a single full-video
      // encode, while 4K projects stay bounded to a few inputs per pass.
      final frameBytes = outW * outH * 4;
      final maxInputsPerBatch =
          (240 * 1024 * 1024 / (frameBytes * 2)).floor().clamp(2, 12);
      final batchSize = allLayers.length <= maxInputsPerBatch
          ? math.max(1, allLayers.length)
          : maxInputsPerBatch;
      for (int i = 0; i < allLayers.length; i += batchSize) {
        final end = (i + batchSize).clamp(0, allLayers.length);
        batches.add([
          for (int j = i; j < end; j++)
            (kind: allLayers[j].kind, data: allLayers[j].data),
        ]);
      }

      final activeAudioTracks = project.audioTracks
          .where((a) => !a.mute && a.sourcePath.isNotEmpty)
          .toList();

      // Intermediate files are decoded again in later steps, so half bitrate
      // is plenty and halves the bytes written/read for every pass.
      final intermediateBitrate =
          math.max(1500, project.exportPreset.vBitrate ~/ 2);

      // If no adjacent pair can actually use xfade, all segments can be joined
      // in ONE concat-demuxer step instead of N-1 full-file copy steps.
      final clipMs = project.videoTracks
          .map((c) => c.trimmedDuration.inMilliseconds)
          .toList();
      int transitionMsAt(int i) => project.transitions.isEmpty
          ? 0
          : project.transitions[(i - 1) % project.transitions.length]
              .duration.inMilliseconds
              .clamp(100, 2000)
              .toInt();
      var simulatedMs = clipMs.isEmpty ? 0 : clipMs.first;
      var anyXfade = false;
      for (int i = 1; i < clipMs.length; i++) {
        final tMs = transitionMsAt(i);
        final can = tMs > 0 && simulatedMs > tMs && clipMs[i] > tMs;
        if (can) {
          simulatedMs = simulatedMs + clipMs[i] - tMs;
          anyXfade = true;
        } else {
          simulatedMs += clipMs[i];
        }
      }
      final joinSteps = clipMs.length > 1 ? (anyXfade ? clipMs.length - 1 : 1) : 0;
      final totalSteps = project.videoTracks.length +
          joinSteps +
          (batches.isEmpty ? 1 : batches.length);
      int completedSteps = 0;

      void reportStep(String label) {
        final p = (completedSteps / totalSteps).clamp(0.0, 0.99);
        _setState(ExportState(
          status: ExportStatus.exporting,
          progress: p,
          message: '$label ${(p * 100).round()}%',
          outputPath: outputPath,
        ));
      }

      // Pass 1: Normalize each clip sequentially (1 decoder alive at a time).
      final segPaths = <String>[];
      for (int i = 0; i < project.videoTracks.length; i++) {
        if (_cancelled) return null;
        final clip = project.videoTracks[i];
        reportStep('Normalizing clip ${i + 1}/${project.videoTracks.length}');
        final hasAudio = await _hasAudioStream(clip.sourcePath);
        final segPath = '${workDir.path}/seg_${stamp}_$i.mp4';
        tempFiles.add(segPath);
        final args = engine.buildNormalizeClipCommand(
          clip: clip,
          outputPath: segPath,
          outW: outW,
          outH: outH,
          fps: fps,
          clipHasAudio: hasAudio,
          bgHex: bgHex,
          vCodec: project.exportPreset.vCodec,
          vBitrate: project.exportPreset.vBitrate,
          aCodec: project.exportPreset.aCodec,
          aBitrate: project.exportPreset.aBitrate,
          intermediateBitrate: intermediateBitrate,
        );
        final res = await _runSequentialStep(args);
        if (!res.ok) {
          throw ExportException('normalize_failed', res.error ?? 'Clip failed');
        }
        segPaths.add(segPath);
        completedSteps++;
      }

      // Join segments. With no usable transition, ONE concat-demuxer pass
      // copies all segments (zero re-encode) instead of N-1 full-file copies.
      String currentVideo = segPaths.first;
      int runningMs = clipMs.isEmpty ? 0 : clipMs.first;
      if (segPaths.length > 1 && !anyXfade) {
        reportStep('Joining clips');
        final outPath = '${workDir.path}/join_${stamp}_all.mp4';
        final listPath = '${workDir.path}/list_${stamp}_all.txt';
        tempFiles
          ..add(outPath)
          ..add(listPath);
        await File(listPath).writeAsString(
          segPaths.map((p) => "file '${p.replaceAll("'", "'\\''")}'\n").join(),
          flush: true,
        );
        final res = await _runSequentialStep([
          '-f', 'concat',
          '-safe', '0',
          '-i', listPath,
          '-c', 'copy',
          '-y', outPath,
        ]);
        if (!res.ok) {
          throw ExportException('concat_failed', res.error ?? 'Concat failed');
        }
        currentVideo = outPath;
        runningMs = simulatedMs;
        completedSteps++;
      } else {
        // xfade requires a real encode; keep only 2 decoders alive per step
        // and skip faststart on intermediates (they are re-encoded again).
        for (int i = 1; i < segPaths.length; i++) {
          if (_cancelled) return null;
          final rightMs = clipMs[i];
          final outPath = '${workDir.path}/join_${stamp}_$i.mp4';
          tempFiles.add(outPath);
          final transitionMs = transitionMsAt(i);
          final canXfade = transitionMs > 0 &&
              runningMs > transitionMs &&
              rightMs > transitionMs;

          if (canXfade) {
            reportStep('Transition $i/${segPaths.length - 1}');
            final tr =
                project.transitions[(i - 1) % project.transitions.length];
            final res = await _runSequentialStep(
              engine.buildTransitionJoinCommand(
                leftPath: currentVideo,
                rightPath: segPaths[i],
                outputPath: outPath,
                leftDurationMs: runningMs,
                transitionType: tr.type,
                transitionSec: transitionMs / 1000.0,
                fps: fps,
                vCodec: project.exportPreset.vCodec,
                vBitrate: project.exportPreset.vBitrate,
                aCodec: project.exportPreset.aCodec,
                aBitrate: project.exportPreset.aBitrate,
                intermediateBitrate: intermediateBitrate,
              ),
            );
            if (!res.ok) {
              throw ExportException(
                  'transition_failed', res.error ?? 'Transition failed');
            }
            runningMs = runningMs + rightMs - transitionMs;
          } else {
            reportStep('Joining clips $i/${segPaths.length - 1}');
            final listPath = '${workDir.path}/list_${stamp}_$i.txt';
            tempFiles.add(listPath);
            await File(listPath).writeAsString(
              "file '${currentVideo.replaceAll("'", "'\\''")}'\n"
              "file '${segPaths[i].replaceAll("'", "'\\''")}'\n",
              flush: true,
            );
            final res = await _runSequentialStep([
              '-f', 'concat',
              '-safe', '0',
              '-i', listPath,
              '-c', 'copy',
              '-y', outPath,
            ]);
            if (!res.ok) {
              throw ExportException(
                  'concat_failed', res.error ?? 'Concat failed');
            }
            runningMs += rightMs;
          }
          currentVideo = outPath;
          completedSteps++;
        }
      }

      // Pass 2: Apply global filter, extra audio & overlays (one batch when
      // the memory budget allows, otherwise memory-bounded batches).
      final filterId = project.filterSettings.filterId;
      final hasGlobalFilter =
          filterId != null && filterId.isNotEmpty && filterId != 'none';
      final canStreamCopy = batches.isEmpty &&
          project.shapeLayers.isEmpty &&
          !hasGlobalFilter &&
          activeAudioTracks.isEmpty;
      if (canStreamCopy) {
        // Nothing to composite: copy the joined video straight to the output.
        // This avoids a complete 1080x1920 re-encode for plain clip edits.
        reportStep('Finalizing');
        final res = await _runSequentialStep([
          '-i', currentVideo,
          '-c', 'copy',
          '-movflags', '+faststart',
          '-y', outputPath,
        ]);
        if (!res.ok) {
          throw ExportException(
              'finalize_failed', res.error ?? 'Export failed');
        }
        completedSteps++;
      } else if (batches.isEmpty) {
        reportStep('Finalizing');
        final args = engine.buildOverlayBatchCommand(
          inputVideoPath: currentVideo,
          outputPath: outputPath,
          batch: const [],
          outW: outW,
          outH: outH,
          fps: fps,
          uiScale: uiScale,
          stickerFiles: stickerFiles,
          textFiles: textFiles,
          overlayFiles: overlayFiles,
          project: project,
          applyGlobalFilter: true,
          mixAudioTracks: activeAudioTracks,
          baseHasAudio: true,
        );
        final res = await _runSequentialStep(args);
        if (!res.ok) {
          throw ExportException('finalize_failed', res.error ?? 'Export failed');
        }
      } else {
        for (int b = 0; b < batches.length; b++) {
          if (_cancelled) return null;
          final isLast = b == batches.length - 1;
          final isFirst = b == 0;
          final outBatch = isLast
              ? outputPath
              : '${workDir.path}/batch_${stamp}_$b.mp4';
          if (!isLast) tempFiles.add(outBatch);

          reportStep('Applying layers ${b + 1}/${batches.length}');
          final args = engine.buildOverlayBatchCommand(
            inputVideoPath: currentVideo,
            outputPath: outBatch,
            batch: batches[b],
            outW: outW,
            outH: outH,
            fps: fps,
            uiScale: uiScale,
            stickerFiles: stickerFiles,
            textFiles: textFiles,
            overlayFiles: overlayFiles,
            project: project,
            applyGlobalFilter: isFirst,
            mixAudioTracks: isLast ? activeAudioTracks : const [],
            baseHasAudio: true,
            encodeBitrate: isLast ? null : intermediateBitrate,
            faststart: isLast,
          );
          final res = await _runSequentialStep(args);
          if (!res.ok) {
            throw ExportException(
              'overlay_batch_failed',
              res.error ?? 'Overlay batch failed',
            );
          }
          currentVideo = outBatch;
          completedSteps++;
        }
      }

      if (_cancelled) {
        await _cleanupOutput(outputPath);
        _setState(const ExportState(
          status: ExportStatus.cancelled,
          error: 'Cancelled',
        ));
        return null;
      }

      _setState(ExportState(
        status: ExportStatus.completed,
        progress: 1,
        message: 'Completed',
        outputPath: outputPath,
      ));
      return outputPath;
    } finally {
      for (final f in tempFiles) {
        await _cleanupOutput(f);
      }
      // Remove segments/batches left behind by an earlier killed export too.
      try {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  /// Start a real export of [project] to [outputPath].
  /// Uses the low-memory two-pass pipeline automatically when there are > 2
  /// video clips or > 2 visual layers (including shape layers).
  /// Returns the output path on success, or null on failure/cancellation.
  Future<String?> startExport(
    ReelProject project,
    String outputPath, {
    CanvasConfig? canvasConfig,
    double previewWidth = 340.0,
  }) async {
    if (outputPath.isEmpty) {
      _setState(const ExportState(
        status: ExportStatus.failed,
        error: 'Output path empty',
      ));
      return null;
    }

    // Never let two exports share the notifier: the previous session may still
    // be writing its output or cleaning up its intermediates.
    if (_busy) return null;
    _busy = true;

    _cancelled = false;
    _activeOutput = outputPath;
    _audioStreamCache.clear();
    // Remember the export across process death: FFmpeg cannot resume, but the
    // editor can tell the user the last export was interrupted.
    try {
      await _ref.read(reelProjectRepositoryProvider).saveExportMarker({
        'projectId': project.id,
        'output': outputPath,
        'startedAt': DateTime.now().toIso8601String(),
        'clips': project.videoTracks.length,
      });
    } catch (_) {}
    final totalMs = project.computedDuration.inMilliseconds.clamp(1, 86400000);
    ReelLogger.log(project.id, 'exportStart', {
      'output': outputPath,
      'clips': project.videoTracks.length,
      'durationMs': totalMs,
    });
    // Keep the process alive if the user leaves the app mid-export.
    await ReelExportNotificationService.instance.start();
    Map<String, String> textFiles = const {};
    Map<String, String> stickerFiles = const {};
    Map<String, String> overlayFiles = const {};

    try {
      // Remove any stale output before starting.
      try {
        final f = File(outputPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}

      _setState(ExportState(
        status: ExportStatus.preparing,
        progress: 0,
        message: 'Preparing',
        outputPath: outputPath,
      ));

      final dims = FfmpegEngine.resolveOutputSize(project, canvasConfig);
      stickerFiles = await _extractStickers(project);
      // Decode-time downsampling prevents huge source images from being
      // fully decoded natively by FFmpeg just before `scale` is applied.
      // Stickers are downscaled too: they share the same single filter graph
      // as overlays in the fast path.
      final maxSourceSize = math.max(dims.width, dims.height);
      overlayFiles = await _downscaleInputImages(
        {
          for (final o in project.overlayTracks)
            if (o.imagePath.isNotEmpty) o.id: o.imagePath,
        },
        maxSize: maxSourceSize,
        tag: 'ov',
      );
      stickerFiles = await _downscaleInputImages(
        stickerFiles,
        maxSize: maxSourceSize,
        tag: 'stk',
      );
      textFiles = await _renderTextLayers(
        project,
        previewWidth: previewWidth,
        outW: dims.width,
        outH: dims.height,
      );

      final totalLayers = project.overlayTracks.length +
          project.stickerLayers.length +
          project.textLayers.length +
          project.shapeLayers.length;
      // More than one clip always goes through the two-pass pipeline: the
      // single-pass concat is video-only, so it would drop the audio of every
      // clip after the first, and it cannot apply per-clip speed to audio.
      final useTwoPass = project.videoTracks.length > 1 || totalLayers > 2;

      if (useTwoPass) {
        final result = await _runTwoPassExport(
          project: project,
          outputPath: outputPath,
          canvasConfig: canvasConfig,
          previewWidth: previewWidth,
          stickerFiles: stickerFiles,
          textFiles: textFiles,
          overlayFiles: overlayFiles,
        );
        if (result == null && _cancelled) {
          _setState(const ExportState(
            status: ExportStatus.cancelled,
            error: 'Cancelled',
          ));
        }
        return result;
      }

      final firstClipHasAudio = project.videoTracks.isNotEmpty
          ? await _hasAudioStream(project.videoTracks.first.sourcePath)
          : false;
      final engine = FfmpegEngine();
      final cmd = engine.buildCommand(
        project,
        outputPath,
        firstClipHasAudio: firstClipHasAudio,
        canvasConfig: canvasConfig,
        previewWidth: previewWidth,
        stickerFiles: stickerFiles,
        textFiles: textFiles,
        overlayFiles: overlayFiles,
      );
      if (cmd.isEmpty) throw const ExportException('empty_cmd', 'Empty command');

      final completer = Completer<String?>();
      var lastStage = '';

      if (_cancelled) {
        _setState(const ExportState(
          status: ExportStatus.cancelled,
          error: 'Cancelled',
        ));
        return null;
      }

      final session = await FFmpegKit.executeWithArgumentsAsync(
        cmd,
        (finishedSession) async {
          _sessionId = null;
          if (completer.isCompleted) return;
          try {
            if (_cancelled) {
              await _cleanupOutput(outputPath);
              _setState(const ExportState(
                status: ExportStatus.cancelled,
                error: 'Cancelled',
              ));
              completer.complete(null);
              return;
            }

            final returnCode = await finishedSession.getReturnCode();
            if (ReturnCode.isSuccess(returnCode)) {
              _setState(ExportState(
                status: ExportStatus.completed,
                progress: 1,
                message: 'Completed',
                outputPath: outputPath,
              ));
              completer.complete(outputPath);
            } else {
              await _cleanupOutput(outputPath);
              final logs = await finishedSession.getAllLogsAsString();
              final err = logs?.trim().isNotEmpty == true
                  ? logs!.trim()
                  : 'FFmpeg failed (code ${returnCode?.getValue()})';
              _setState(ExportState(
                status: ExportStatus.failed,
                error: err,
                message: err,
                outputPath: outputPath,
              ));
              completer.complete(null);
            }
          } catch (e) {
            debugPrint('reel export callback error: $e');
            _setState(ExportState(
              status: ExportStatus.failed,
              error: e.toString(),
              message: e.toString(),
              outputPath: outputPath,
            ));
            if (!completer.isCompleted) completer.complete(null);
          }
        },
        (log) {
          try {
            if (log.getLevel() <= 16) {
              debugPrint('reel ffmpeg: ${log.getMessage()}');
            }
          } catch (_) {}
        },
        (statistics) {
          if (_cancelled) return;
          try {
            final time = statistics.getTime();
            if (!time.isFinite || time <= 0) return;
            final raw = time / totalMs;
            if (!raw.isFinite) return;
            final progress = raw.clamp(0.0, 0.99).toDouble();
            final stage = _stageFor(progress);
            if (stage != lastStage) lastStage = stage;
            unawaited(ReelExportNotificationService.instance.update(
              'Exporting reel',
              '$stage ${(progress * 100).round()}%',
            ));
            final speed = statistics.getSpeed();
            final usableSpeed = speed.isFinite && speed > 0 ? speed : 0.0;
            final processedMs = time.round().clamp(0, totalMs);
            final remainingMs = (totalMs - processedMs).clamp(0, totalMs);
            if (!completer.isCompleted) {
              _setState(ExportState(
                status: ExportStatus.exporting,
                progress: progress,
                message: '$stage ${(progress * 100).round()}%',
                outputPath: outputPath,
                processed: Duration(milliseconds: processedMs),
                total: Duration(milliseconds: totalMs),
                speed: usableSpeed,
                eta: usableSpeed > 0
                    ? Duration(
                        milliseconds: (remainingMs / usableSpeed).round())
                    : null,
              ));
            }
          } catch (e) {
            debugPrint('reel export stats error: $e');
          }
        },
      );

      if (_disposed) {
        // Provider went away while FFmpeg was starting — cancel to avoid an
        // orphaned encode writing to disk.
        FFmpegKit.cancel(session.getSessionId());
        if (!completer.isCompleted) completer.complete(null);
        return null;
      }

      _sessionId = session.getSessionId();
      _setState(ExportState(
        status: ExportStatus.exporting,
        progress: 0,
        message: 'Rendering',
        outputPath: outputPath,
      ));

      return await completer.future.timeout(
        const Duration(hours: 1),
        onTimeout: () {
          cancel();
          return null;
        },
      );
    } catch (e) {
      ReelLogger.error(project.id, 'export', e);
      await _cleanupOutput(outputPath);
      if (_cancelled) {
        _setState(const ExportState(
          status: ExportStatus.cancelled,
          error: 'Cancelled',
        ));
      } else {
        _setState(ExportState(
          status: ExportStatus.failed,
          error: e.toString(),
          message: e.toString(),
          outputPath: outputPath,
        ));
      }
      return null;
    } finally {
      _busy = false;
      try {
        await _ref.read(reelProjectRepositoryProvider).clearExportMarker();
      } catch (_) {}
      await ReelExportNotificationService.instance.stop();
      // Remove generated bitmaps and any leftovers from a previously killed
      // export. Source media is never stored in these directories.
      for (final name in const [
        'reel_texts',
        'reel_stickers',
        'reel_input_scaled',
      ]) {
        try {
          final d = Directory('${Directory.systemTemp.path}/$name');
          if (await d.exists()) await d.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  String _stageFor(double p) {
    if (p < 0.3) return 'Rendering video';
    if (p < 0.6) return 'Mixing audio';
    if (p < 0.85) return 'Encoding';
    return 'Finalizing';
  }

  Future<void> _cleanupOutput(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void cancel() {
    if (_disposed) return;
    _cancelled = true;
    final id = _sessionId;
    if (id != null) {
      // Only cancel our own session: a global cancel would also kill unrelated
      // FFmpeg work elsewhere in the app (e.g. the media converter).
      FFmpegKit.cancel(id);
    }
    // Do not delete the output here: FFmpeg may still be writing to it. The
    // session completion / startExport catch block cleans it up once stopped.
    _setState(ExportState(
      status: ExportStatus.exporting,
      progress: state.progress,
      message: 'Cancelling…',
      outputPath: _activeOutput,
    ));
  }

  void reset() {
    _cancelled = false;
    _activeOutput = null;
    _setState(const ExportState());
  }
}

final reelExportProvider =
    StateNotifierProvider<ReelExportNotifier, ExportState>(
  (ref) => ReelExportNotifier(ref),
);
