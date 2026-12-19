import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../state/reel_editor_state.dart';
import '../models/reel_project.dart';
import '../engine/export/ffmpeg_engine.dart';
import '../core/errors/reel_exceptions.dart';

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
  ReelExportNotifier() : super(const ExportState());

  int? _sessionId;
  bool _cancelled = false;
  bool _disposed = false;
  String? _activeOutput;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Callbacks are invoked on plugin threads. They must never throw into the
  /// root zone and must never write state once this notifier is disposed.
  void _setState(ExportState next) {
    if (!_disposed) state = next;
  }

  /// Start a real export of [project] to [outputPath].
  /// Returns the output path on success, or null on failure/cancellation.
  Future<String?> startExport(ReelProject project, String outputPath) async {
    if (outputPath.isEmpty) {
      _setState(const ExportState(
        status: ExportStatus.failed,
        error: 'Output path empty',
      ));
      return null;
    }

    _cancelled = false;
    _activeOutput = outputPath;
    final totalMs = project.computedDuration.inMilliseconds.clamp(1, 86400000);

    try {
      final engine = FfmpegEngine();
      final cmd = engine.buildCommand(project, outputPath);
      if (cmd.isEmpty) throw const ExportException('empty_cmd', 'Empty command');

      _setState(ExportState(
        status: ExportStatus.preparing,
        progress: 0,
        message: 'Preparing',
        outputPath: outputPath,
      ));

      // Remove any stale output so a failed run never leaves a partial file
      // that could be mistaken for a completed export.
      try {
        final f = File(outputPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}

      final completer = Completer<String?>();
      var lastStage = '';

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
            if (time <= 0) return;
            final progress = (time / totalMs).clamp(0.0, 0.99).toDouble();
            final stage = _stageFor(progress);
            if (stage != lastStage) lastStage = stage;
            if (!completer.isCompleted) {
              _setState(ExportState(
                status: ExportStatus.exporting,
                progress: progress,
                message: '$stage ${(progress * 100).round()}%',
                outputPath: outputPath,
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
      await _cleanupOutput(outputPath);
      _setState(ExportState(
        status: ExportStatus.failed,
        error: e.toString(),
        message: e.toString(),
        outputPath: outputPath,
      ));
      return null;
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
      FFmpegKit.cancel(id);
    } else {
      FFmpegKit.cancel();
    }
    if (_activeOutput != null) _cleanupOutput(_activeOutput!);
    _setState(const ExportState(
      status: ExportStatus.cancelled,
      error: 'Cancelled',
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
  (ref) => ReelExportNotifier(),
);
