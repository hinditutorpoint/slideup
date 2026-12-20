import 'dart:io';
import 'dart:math' as math;

import '../../core/validation/numeric_guard.dart';
import '../../core/errors/reel_exceptions.dart';
import '../../models/canvas_preset.dart';
import '../../models/reel_project.dart';

class _ExportLayer {
  final int zIndex;
  final String kind; // 'overlay' | 'sticker' | 'text'
  final Object data;
  const _ExportLayer(this.zIndex, this.kind, this.data);
}

/// Centralized FFmpeg engine — single source, matches PreviewCanvas output.
class FfmpegEngine {
  static String _escPath(String p) => p;
  static String _escText(String t) => t
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(":", r'\:')
      .replaceAll("%", r'\%')
      .replaceAll('\n', ' ');

  static String? _resolveFontFile() {
    if (!Platform.isAndroid) return null;
    const candidates = [
      '/system/fonts/Roboto-Regular.ttf',
      '/system/fonts/DroidSans.ttf',
      '/system/fonts/NotoSans-Regular.ttf',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  static String _hexColor(int argb, {double extraAlpha = 1.0}) {
    final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    final a = (((argb >> 24) & 0xFF) / 255.0 * extraAlpha).clamp(0.0, 1.0);
    return '0x$rgb@${a.toStringAsFixed(2)}';
  }

  static String _opaqueHex(int argb) {
    final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '0x$rgb';
  }

  /// Compute even output dimensions matching [canvasConfig]'s aspect ratio.
  static ({int width, int height}) resolveOutputSize(
    ReelProject project,
    CanvasConfig? canvasConfig,
  ) {
    final ratio = canvasConfig?.effectiveRatio;
    int rawW = project.exportPreset.width;
    int rawH = project.exportPreset.height;

    if (ratio != null && ratio.isFinite && ratio > 0) {
      const longSide = 1920.0;
      const shortSide = 1080.0;
      if (ratio >= 1.0) {
        // Landscape / square (e.g. 16:9 -> 1920x1080, 1:1 -> 1080x1080)
        final h = shortSide;
        final w = h * ratio;
        if (w > longSide) {
          rawW = longSide.round();
          rawH = (longSide / ratio).round();
        } else {
          rawW = w.round();
          rawH = h.round();
        }
      } else {
        // Portrait (e.g. 9:16 -> 1080x1920, 4:5 -> 1080x1350)
        final w = shortSide;
        final h = w / ratio;
        if (h > longSide) {
          rawH = longSide.round();
          rawW = (longSide * ratio).round();
        } else {
          rawW = w.round();
          rawH = h.round();
        }
      }
    }

    final clampedW = rawW.clamp(144, 3840);
    final clampedH = rawH.clamp(144, 3840);
    // libx264 + yuv420p require even width and height.
    return (
      width: clampedW.isEven ? clampedW : clampedW - 1,
      height: clampedH.isEven ? clampedH : clampedH - 1,
    );
  }

  /// Build a single-clip normalization command for two-pass export.
  /// Always outputs identical resolution, fps, pixel format, and stereo 48kHz
  /// AAC audio (using `anullsrc` when [clipHasAudio] is false or muted), so
  /// clips can be joined instantaneously with `-f concat -c copy` while
  /// keeping only ONE decoder alive at a time.
  List<String> buildNormalizeClipCommand({
    required ReelVideoTrack clip,
    required String outputPath,
    required int outW,
    required int outH,
    required int fps,
    required bool clipHasAudio,
    required String bgHex,
    required String vCodec,
    required int vBitrate,
    required String aCodec,
    required int aBitrate,
    // Intermediate segments are re-encoded later, so a lower bitrate and no
    // faststart pass save both CPU time and disk I/O.
    int? intermediateBitrate,
    bool faststart = false,
  }) {
    final ss = NumericGuard.sanitizeDouble(
        clip.trimStart.inMilliseconds / 1000, 0, 86400, 0);
    final to = NumericGuard.sanitizeDouble(
        clip.trimEnd.inMilliseconds / 1000, ss, 86400, ss + 1);
    final speed = NumericGuard.sanitizeSpeed(clip.speed);
    final keepAudio = clipHasAudio && !clip.mute;
    final durSec = NumericGuard.sanitizeDouble(
        clip.trimmedDuration.inMilliseconds / 1000, 0.05, 86400, 1);

    final vFilters = <String>[];
    if (clip.hasCrop) {
      final cw =
          NumericGuard.sanitizeDouble(clip.cropRight - clip.cropLeft, 0.1, 1, 1);
      final ch =
          NumericGuard.sanitizeDouble(clip.cropBottom - clip.cropTop, 0.1, 1, 1);
      final cx = NumericGuard.sanitizeDouble(clip.cropLeft, 0, 1, 0);
      final cy = NumericGuard.sanitizeDouble(clip.cropTop, 0, 1, 0);
      vFilters.add('crop=iw*$cw:ih*$ch:iw*$cx:ih*$cy');
    }
    if (speed != 1.0) vFilters.add('setpts=PTS/$speed');
    if (clip.rotation != 0) {
      final r = clip.rotation % 360;
      if (r == 90) {
        vFilters.add('transpose=1');
      } else if (r == 180) {
        vFilters.add('transpose=1,transpose=1');
      } else if (r == 270) {
        vFilters.add('transpose=2');
      }
    }
    if (clip.flipH) vFilters.add('hflip');
    if (clip.flipV) vFilters.add('vflip');
    vFilters.add(
      'scale=$outW:$outH:force_original_aspect_ratio=decrease,'
      'pad=$outW:$outH:(ow-iw)/2:(oh-ih)/2:color=$bgHex,'
      'setsar=1',
    );

    final filterParts = <String>['[0:v]${vFilters.join(",")}[vout]'];
    if (keepAudio) {
      final aFilters = <String>[
        'aresample=48000',
        'aformat=sample_fmts=fltp:channel_layouts=stereo',
        if (clip.volume != 1.0)
          'volume=${NumericGuard.sanitizeVolume(clip.volume).toStringAsFixed(2)}',
        if (speed != 1.0) atempoChain(speed),
      ];
      filterParts.add('[0:a]${aFilters.join(",")}[aout]');
    }

    return <String>[
      '-ss', '$ss',
      '-to', '$to',
      '-i', _escPath(clip.sourcePath),
      if (!keepAudio) ...[
        '-f', 'lavfi',
        '-t', durSec.toStringAsFixed(3),
        '-i', 'anullsrc=channel_layout=stereo:sample_rate=48000',
      ],
      '-filter_complex', filterParts.join(';'),
      '-map', '[vout]',
      '-map', keepAudio ? '[aout]' : '1:a',
      '-threads', '4',
      '-r', '$fps',
      '-c:v', vCodec,
      '-pix_fmt', 'yuv420p',
      '-b:v', '${intermediateBitrate ?? vBitrate}k',
      '-preset', 'ultrafast',
      '-x264-params', 'threads=4:rc-lookahead=0',
      '-c:a', aCodec,
      '-ar', '48000',
      '-ac', '2',
      '-b:a', '${aBitrate}k',
      '-shortest',
      '-max_muxing_queue_size', '1024',
      if (faststart) ...['-movflags', '+faststart'],
      '-y', _escPath(outputPath),
    ];
  }

  /// Build a bounded overlay-batch command (1 video input + a memory-bounded
  /// number of layers) for Pass 2 of the low-memory export pipeline.
  List<String> buildOverlayBatchCommand({
    required String inputVideoPath,
    required String outputPath,
    required List<({String kind, Object data})> batch,
    required int outW,
    required int outH,
    required int fps,
    required double uiScale,
    required Map<String, String> stickerFiles,
    required Map<String, String> textFiles,
    required ReelProject project,
    Map<String, String> overlayFiles = const {},
    bool applyGlobalFilter = false,
    List<ReelAudioTrack> mixAudioTracks = const [],
    bool baseHasAudio = true,
    // Non-final batches are re-encoded again, so use a smaller bitrate.
    int? encodeBitrate,
    bool faststart = true,
  }) {
    final preset = project.exportPreset;
    final inputs = <String>['-i', _escPath(inputVideoPath)];
    final filterParts = <String>[];
    String videoOut = '[0:v]';

    if (applyGlobalFilter) {
      final filterId = project.filterSettings.filterId;
      if (filterId != null && filterId.isNotEmpty && filterId != 'none') {
        final intensity =
            NumericGuard.sanitizeOpacity(project.filterSettings.intensity);
        final eq =
            'eq=saturation=${(1 + (intensity - 0.5) * 0.5).clamp(0.5, 1.5)}';
        filterParts.add('$videoOut$eq[vfx]');
        videoOut = '[vfx]';
      }
    }

    // Shape layers use drawbox (no extra input/decoder) and are applied once,
    // before all image layers — same order as the single-pass exporter.
    if (applyGlobalFilter) {
      int shapeIdx = 0;
      for (final sh in project.shapeLayers) {
        shapeIdx++;
        final cx = (sh.x * outW).round().clamp(0, outW);
        final cy = (sh.y * outH).round().clamp(0, outH);
        final sz = (sh.scale * 80 * uiScale).round().clamp(10, outW);
        final col = _hexColor(sh.fillColor, extraAlpha: sh.opacity);
        final start = NumericGuard.sanitizeDouble(
            sh.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            sh.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final out = '[vsh$shapeIdx]';
        filterParts.add(
          "${videoOut}drawbox=x=$cx-${sz ~/ 2}:y=$cy-${sz ~/ 2}:w=$sz:h=$sz:color=$col:t=fill:enable='between(t,$start,$end)'$out",
        );
        videoOut = out;
      }
    }

    final fontFile = _resolveFontFile();
    int nextInputIndex = 1;
    int idx = 0;

    for (final layer in batch) {
      idx++;
      if (layer.kind == 'overlay') {
        final o = layer.data as ReelOverlayTrack;
        final imgIdx = nextInputIndex++;
        final imgPath = overlayFiles[o.id] ?? o.imagePath;
        inputs.addAll(['-i', _escPath(imgPath)]);
        final baseSize = math.min(outW, outH) * 0.5;
        final scaledSize =
            (baseSize * o.scale.clamp(0.2, 5.0)).round().clamp(16, outW);
        final alpha = o.opacity.clamp(0.0, 1.0);
        final start = NumericGuard.sanitizeDouble(
            o.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            o.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final cx = (o.x * outW).round();
        final cy = (o.y * outH).round();

        final imgLabel = '[img$idx]';
        final prepFilters = <String>[
          'scale=$scaledSize:$scaledSize:force_original_aspect_ratio=decrease',
          if (alpha < 0.99)
            'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
          if (o.rotation.abs() > 0.1) ...[
            if (alpha >= 0.99) 'format=rgba',
            _rotateFilter(o.rotation),
          ],
        ];
        filterParts.add('[$imgIdx:v]${prepFilters.join(",")}$imgLabel');
        final out = '[vo$idx]';
        final ov = _overlayFilter(
          project: project,
          targetId: o.id,
          cx: cx,
          cy: cy,
          outW: outW,
          outH: outH,
          start: start,
          end: end,
        );
        filterParts.add('$videoOut$imgLabel$ov$out');
        videoOut = out;
      } else if (layer.kind == 'sticker') {
        final s = layer.data as ReelStickerLayer;
        final stkPath = stickerFiles[s.id];
        if (stkPath == null) continue;
        final stkIdx = nextInputIndex++;
        inputs.addAll(['-i', _escPath(stkPath)]);
        final scaledSize = (76.0 * s.scale.clamp(0.2, 5.0) * uiScale)
            .round()
            .clamp(16, outW);
        final alpha = s.opacity.clamp(0.0, 1.0);
        final start = NumericGuard.sanitizeDouble(
            s.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            s.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final cx = (s.x * outW).round();
        final cy = (s.y * outH).round();

        final stkLabel = '[stk$idx]';
        final prepFilters = <String>[
          'scale=$scaledSize:$scaledSize:force_original_aspect_ratio=decrease',
          if (alpha < 0.99)
            'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
          if (s.rotation.abs() > 0.1) ...[
            if (alpha >= 0.99) 'format=rgba',
            _rotateFilter(s.rotation),
          ],
        ];
        filterParts.add('[$stkIdx:v]${prepFilters.join(",")}$stkLabel');
        final out = '[vsx$idx]';
        final ov = _overlayFilter(
          project: project,
          targetId: s.id,
          cx: cx,
          cy: cy,
          outW: outW,
          outH: outH,
          start: start,
          end: end,
        );
        filterParts.add('$videoOut$stkLabel$ov$out');
        videoOut = out;
      } else if (layer.kind == 'text') {
        final t = layer.data as ReelTextLayer;
        final start = NumericGuard.sanitizeDouble(
            t.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            t.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final pngPath = textFiles[t.id];
        if (pngPath != null && File(pngPath).existsSync()) {
          final txtIdx = nextInputIndex++;
          inputs.addAll(['-i', _escPath(pngPath)]);
          final alpha = t.opacity.clamp(0.0, 1.0);
          final cx = (t.x * outW).round();
          final cy = (t.y * outH).round();
          final txtLabel = '[txt$idx]';
          final prepFilters = <String>[
            if (alpha < 0.99)
              'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
            if (t.rotation.abs() > 0.1) ...[
              if (alpha >= 0.99) 'format=rgba',
              _rotateFilter(t.rotation),
            ],
          ];
          if (prepFilters.isNotEmpty) {
            filterParts.add('[$txtIdx:v]${prepFilters.join(",")}$txtLabel');
          }
          final useLabel = prepFilters.isNotEmpty ? txtLabel : '[$txtIdx:v]';
          final out = '[vt$idx]';
          final ov = _overlayFilter(
            project: project,
            targetId: t.id,
            cx: cx,
            cy: cy,
            outW: outW,
            outH: outH,
            start: start,
            end: end,
          );
          filterParts.add('$videoOut$useLabel$ov$out');
          videoOut = out;
        } else {
          final esc = _escText(t.text);
          final fs = (t.fontSize.clamp(10.0, 64.0) *
                  t.scale.clamp(0.2, 5.0) *
                  uiScale)
              .round()
              .clamp(10, 420);
          final nx = t.x.clamp(0.0, 1.0).toStringAsFixed(6);
          final ny = t.y.clamp(0.0, 1.0).toStringAsFixed(6);
          final fontColor = _hexColor(t.color, extraAlpha: t.opacity);
          final fontOpt = fontFile != null ? "fontfile='$fontFile':" : '';
          final out = '[vt$idx]';
          filterParts.add(
            "${videoOut}drawtext=${fontOpt}text='$esc':fontcolor=$fontColor:fontsize=$fs:x='(w-text_w)*$nx':y='(h-text_h)*$ny':enable='between(t,$start,$end)'$out",
          );
          videoOut = out;
        }
      }
    }

    final audioInputsStart = nextInputIndex;
    for (final a in mixAudioTracks) {
      inputs.addAll(['-i', _escPath(a.sourcePath)]);
    }

    String? audioOutLabel;
    final audioLabels = <String>[
      if (baseHasAudio && mixAudioTracks.isNotEmpty) '[0:a]',
    ];
    for (int i = 0; i < mixAudioTracks.length; i++) {
      final label = '[au$i]';
      filterParts.add(
        audioTrackChain(
          mixAudioTracks[i],
          '[${audioInputsStart + i}:a]',
          label,
        ),
      );
      audioLabels.add(label);
    }
    if (audioLabels.length >= 2) {
      audioOutLabel = '[aout]';
      filterParts.add(
        '${audioLabels.join('')}amix=inputs=${audioLabels.length}:duration=longest:dropout_transition=2$audioOutLabel',
      );
    } else if (audioLabels.length == 1) {
      // A single source still goes through its filter chain, so map the
      // filtered label instead of the raw input stream.
      audioOutLabel = audioLabels.first;
    }

    final filterComplex = filterParts.join(';');
    final canCopyAudio = audioOutLabel == null;
    // Without a filter_complex, `[0:v]` is parsed as a lavfi link label rather
    // than an input stream selector and FFmpeg fails with "matches no streams".
    final videoMap = filterComplex.isEmpty ? '0:v' : videoOut;

    return <String>[
      ...inputs,
      if (filterComplex.isNotEmpty) ...['-filter_complex', filterComplex],
      '-map', videoMap,
      if (audioOutLabel != null)
        ...['-map', audioOutLabel]
      else if (baseHasAudio)
        ...['-map', '0:a?'],
      '-threads', '4',
      '-r', '$fps',
      '-c:v', preset.vCodec,
      '-pix_fmt', 'yuv420p',
      '-b:v', '${encodeBitrate ?? preset.vBitrate}k',
      '-preset', 'ultrafast',
      '-x264-params', 'threads=4:rc-lookahead=0',
      if (canCopyAudio)
        ...['-c:a', 'copy']
      else ...[
        '-c:a', preset.aCodec,
        '-b:a', '${preset.aBitrate}k',
      ],
      '-max_muxing_queue_size', '1024',
      if (faststart) ...['-movflags', '+faststart'],
      '-y', _escPath(outputPath),
    ];
  }

  /// Join two normalized segments with an xfade transition. Both inputs must
  /// already share resolution/fps/pixel format (guaranteed by Pass 1), and
  /// only two decoders are alive at once so memory stays bounded.
  List<String> buildTransitionJoinCommand({
    required String leftPath,
    required String rightPath,
    required String outputPath,
    required int leftDurationMs,
    required String transitionType,
    required double transitionSec,
    required int fps,
    required String vCodec,
    required int vBitrate,
    required String aCodec,
    required int aBitrate,
    // Join results are re-encoded in Pass 2, so avoid a needless faststart.
    int? intermediateBitrate,
    bool faststart = false,
  }) {
    final dur = NumericGuard.sanitizeDouble(transitionSec, 0.1, 2, 0.5);
    final leftMs = NumericGuard.sanitizeDouble(
            leftDurationMs.toDouble(), 1, 86400000, 1000)
        .round();
    final offMs = (leftMs - dur * 1000).round().clamp(0, 86400000);
    final offSec = (offMs / 1000).toStringAsFixed(3);
    final durSec = dur.toStringAsFixed(3);
    final type = _xfadeType(transitionType);
    final filterParts = <String>[
      '[0:v][1:v]xfade=transition=$type:duration=$durSec:offset=$offSec[vout]',
      '[1:a]adelay=delays=$offMs|$offMs[adelayed]',
      // normalize=0 avoids halving the level at every sequential join step.
      '[0:a][adelayed]amix=inputs=2:duration=longest:dropout_transition=0:normalize=0[aout]',
    ];

    return <String>[
      '-i', _escPath(leftPath),
      '-i', _escPath(rightPath),
      '-filter_complex', filterParts.join(';'),
      '-map', '[vout]',
      '-map', '[aout]',
      '-threads', '4',
      '-r', '$fps',
      '-c:v', vCodec,
      '-pix_fmt', 'yuv420p',
      '-b:v', '${intermediateBitrate ?? vBitrate}k',
      '-preset', 'ultrafast',
      '-x264-params', 'threads=4:rc-lookahead=0',
      '-c:a', aCodec,
      '-ar', '48000',
      '-ac', '2',
      '-b:a', '${aBitrate}k',
      '-max_muxing_queue_size', '1024',
      if (faststart) ...['-movflags', '+faststart'],
      '-y', _escPath(outputPath),
    ];
  }

  /// Build export command for [project] -> [outputPath].
  /// [canvasConfig] keeps export aspect ratio & background color identical to
  /// preview; [previewWidth] scales text/sticker sizes proportionally;
  /// [stickerFiles] maps sticker ID -> extracted local PNG path;
  /// [textFiles] maps text layer ID -> pre-rendered PNG path (exact font,
  /// wrapping, shadow, bg box & rotation match).
  /// [firstClipHasAudio] must come from ffprobe so `[0:a]` is never referenced
  /// on a silent video.
  List<String> buildCommand(
    ReelProject project,
    String outputPath, {
    required bool firstClipHasAudio,
    CanvasConfig? canvasConfig,
    double previewWidth = 340.0,
    Map<String, String> stickerFiles = const {},
    Map<String, String> textFiles = const {},
    Map<String, String> overlayFiles = const {},
  }) {
    if (project.videoTracks.isEmpty) {
      throw const ExportException('no_tracks', 'No video tracks to export');
    }
    final preset = project.exportPreset;
    final fps =
        NumericGuard.sanitizeDouble(preset.fps.toDouble(), 15, 60, 30).round();
    final dims = resolveOutputSize(project, canvasConfig);
    final outW = dims.width;
    final outH = dims.height;
    final safePreviewW =
        (previewWidth.isFinite && previewWidth > 40) ? previewWidth : 340.0;
    final uiScale = outW / safePreviewW;
    final bgHex = _opaqueHex(canvasConfig?.backgroundColor ?? 0xFF000000);

    if (outputPath.isEmpty) {
      throw const ExportException('bad_output', 'Output path empty');
    }
    if (!NumericGuard.isValidDouble(fps.toDouble())) {
      throw const ExportException('bad_fps', 'Invalid fps');
    }

    final inputs = <String>[];
    final videoLabels = <String>[];
    final filterParts = <String>[];

    // 1. Video inputs with crop/speed/rotation/flip + aspect-preserving fit/pad.
    for (int i = 0; i < project.videoTracks.length; i++) {
      final v = project.videoTracks[i];
      if (v.sourcePath.isEmpty) {
        throw ExportException('missing_source', 'Clip ${v.id} missing sourcePath');
      }
      if (!NumericGuard.isValidDuration(v.trimEnd - v.trimStart)) {
        throw ExportException('bad_trim', 'Clip ${v.id} bad trim');
      }
      if (v.trimEnd <= v.trimStart) {
        throw ExportException('bad_trim', 'Clip ${v.id} trimEnd <= trimStart');
      }
      final ss =
          NumericGuard.sanitizeDouble(v.trimStart.inMilliseconds / 1000, 0, 86400, 0);
      final to = NumericGuard.sanitizeDouble(
          v.trimEnd.inMilliseconds / 1000, ss, 86400, ss + 1);
      inputs.addAll(['-ss', '$ss', '-to', '$to', '-i', _escPath(v.sourcePath)]);

      final speed = NumericGuard.sanitizeSpeed(v.speed);
      final filters = <String>[];
      if (v.hasCrop) {
        final cw =
            NumericGuard.sanitizeDouble(v.cropRight - v.cropLeft, 0.1, 1, 1);
        final ch =
            NumericGuard.sanitizeDouble(v.cropBottom - v.cropTop, 0.1, 1, 1);
        final cx = NumericGuard.sanitizeDouble(v.cropLeft, 0, 1, 0);
        final cy = NumericGuard.sanitizeDouble(v.cropTop, 0, 1, 0);
        filters.add('crop=iw*$cw:ih*$ch:iw*$cx:ih*$cy');
      }
      if (speed != 1.0) filters.add('setpts=PTS/$speed');
      if (v.rotation != 0) {
        final r = v.rotation % 360;
        if (r == 90) {
          filters.add('transpose=1');
        } else if (r == 180) {
          filters.add('transpose=1,transpose=1');
        } else if (r == 270) {
          filters.add('transpose=2');
        }
      }
      if (v.flipH) filters.add('hflip');
      if (v.flipV) filters.add('vflip');
      // Match PreviewCanvas FittedBox(fit: BoxFit.contain) + background color.
      filters.add(
        'scale=$outW:$outH:force_original_aspect_ratio=decrease,'
        'pad=$outW:$outH:(ow-iw)/2:(oh-ih)/2:color=$bgHex,'
        'setsar=1',
      );
      final tmp = '[v$i]';
      filterParts.add('[$i:v]${filters.join(",")}$tmp');
      videoLabels.add(tmp);
    }

    // 2. Transitions / concat (only global clip-to-clip transitions where targetId == null).
    final clipTransitions =
        project.transitions.where((tr) => tr.targetId == null).toList();
    String concatLabel = '[vcat]';
    bool canUseXfade = clipTransitions.isNotEmpty && videoLabels.length >= 2;
    if (canUseXfade) {
      int runningMs = project.videoTracks[0].trimmedDuration.inMilliseconds;
      for (int i = 1; i < videoLabels.length; i++) {
        final tr = clipTransitions[(i - 1) % clipTransitions.length];
        final durMs = tr.duration.inMilliseconds.clamp(100, 2000);
        final nextMs = project.videoTracks[i].trimmedDuration.inMilliseconds;
        if (runningMs <= durMs || nextMs <= durMs) {
          canUseXfade = false;
          break;
        }
        runningMs += nextMs - durMs;
      }
    }

    if (canUseXfade) {
      String cur = videoLabels[0];
      Duration offset = project.videoTracks[0].trimmedDuration;
      for (int i = 1; i < videoLabels.length; i++) {
        final tr = clipTransitions[(i - 1) % clipTransitions.length];
        final durMs = tr.duration.inMilliseconds.clamp(100, 2000);
        final durSec = NumericGuard.sanitizeDouble(durMs / 1000, 0.1, 2, 0.5);
        final offSec = NumericGuard.sanitizeDouble(
            (offset.inMilliseconds - durMs) / 1000, 0, 86400, 0);
        final next = videoLabels[i];
        final out = i == videoLabels.length - 1 ? concatLabel : '[x$i]';
        final type = _xfadeType(tr.type);
        filterParts.add(
            '$cur${next}xfade=transition=$type:duration=$durSec:offset=$offSec$out');
        cur = out;
        offset +=
            project.videoTracks[i].trimmedDuration - Duration(milliseconds: durMs);
      }
    } else if (videoLabels.length == 1) {
      filterParts.add('${videoLabels[0]}null$concatLabel');
    } else {
      final ins = videoLabels.join('');
      filterParts
          .add('${ins}concat=n=${videoLabels.length}:v=1:a=0$concatLabel');
    }

    // 3. Global color filter.
    String videoOut = concatLabel;
    final filterId = project.filterSettings.filterId;
    if (filterId != null && filterId.isNotEmpty && filterId != 'none') {
      final intensity =
          NumericGuard.sanitizeOpacity(project.filterSettings.intensity);
      final eq =
          'eq=saturation=${(1 + (intensity - 0.5) * 0.5).clamp(0.5, 1.5)}';
      const out = '[vfx]';
      filterParts.add('$videoOut$eq$out');
      videoOut = out;
    }

    // 4. Shape layers via drawbox.
    for (final sh in project.shapeLayers) {
      final cx = (sh.x * outW).round().clamp(0, outW);
      final cy = (sh.y * outH).round().clamp(0, outH);
      final sz = (sh.scale * 80 * uiScale).round().clamp(10, outW);
      final col = _hexColor(sh.fillColor, extraAlpha: sh.opacity);
      final start = NumericGuard.sanitizeDouble(
          sh.startTime.inMilliseconds / 1000, 0, 86400, 0);
      final end = NumericGuard.sanitizeDouble(
          sh.endTime.inMilliseconds / 1000, start, 86400, start + 1);
      final out = '[vs${sh.id}]';
      filterParts.add(
        "${videoOut}drawbox=x=$cx-${sz ~/ 2}:y=$cy-${sz ~/ 2}:w=$sz:h=$sz:color=$col:t=fill:enable='between(t,$start,$end)'$out",
      );
      videoOut = out;
    }

    // 5. Image overlays, stickers & texts composited in exact zIndex order.
    final layers = <_ExportLayer>[
      for (final o in project.overlayTracks)
        if (o.imagePath.isNotEmpty && File(o.imagePath).existsSync())
          _ExportLayer(o.zIndex, 'overlay', o),
      for (final s in project.stickerLayers)
        if (stickerFiles.containsKey(s.id) &&
            File(stickerFiles[s.id]!).existsSync())
          _ExportLayer(s.zIndex, 'sticker', s),
      for (final t in project.textLayers)
        if (t.text.isNotEmpty) _ExportLayer(t.zIndex, 'text', t),
    ]..sort((a, b) => a.zIndex.compareTo(b.zIndex));

    final fontFile = _resolveFontFile();
    int nextInputIndex = project.videoTracks.length;
    int layerIdx = 0;

    for (final layer in layers) {
      layerIdx++;
      if (layer.kind == 'overlay') {
        final o = layer.data as ReelOverlayTrack;
        final imgIdx = nextInputIndex++;
        final imgPath = overlayFiles[o.id] ?? o.imagePath;
        inputs.addAll(['-i', _escPath(imgPath)]);
        final baseSize = math.min(outW, outH) * 0.5;
        final scaledSize =
            (baseSize * o.scale.clamp(0.2, 5.0)).round().clamp(16, outW);
        final alpha = o.opacity.clamp(0.0, 1.0);
        final start = NumericGuard.sanitizeDouble(
            o.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            o.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final cx = (o.x * outW).round();
        final cy = (o.y * outH).round();

        final imgLabel = '[img$layerIdx]';
        final prepFilters = <String>[
          'scale=$scaledSize:$scaledSize:force_original_aspect_ratio=decrease',
          if (alpha < 0.99)
            'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
          if (o.rotation.abs() > 0.1) ...[
            if (alpha >= 0.99) 'format=rgba',
            _rotateFilter(o.rotation),
          ],
        ];
        filterParts.add('[$imgIdx:v]${prepFilters.join(",")}$imgLabel');

        final out = '[vo$layerIdx]';
        final ov = _overlayFilter(
          project: project,
          targetId: o.id,
          cx: cx,
          cy: cy,
          outW: outW,
          outH: outH,
          start: start,
          end: end,
        );
        filterParts.add('$videoOut$imgLabel$ov$out');
        videoOut = out;
      } else if (layer.kind == 'sticker') {
        final s = layer.data as ReelStickerLayer;
        final stkIdx = nextInputIndex++;
        inputs.addAll(['-i', _escPath(stickerFiles[s.id]!)]);
        final scaledSize = (76.0 * s.scale.clamp(0.2, 5.0) * uiScale)
            .round()
            .clamp(16, outW);
        final alpha = s.opacity.clamp(0.0, 1.0);
        final start = NumericGuard.sanitizeDouble(
            s.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            s.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final cx = (s.x * outW).round();
        final cy = (s.y * outH).round();

        final stkLabel = '[stk$layerIdx]';
        final prepFilters = <String>[
          'scale=$scaledSize:$scaledSize:force_original_aspect_ratio=decrease',
          if (alpha < 0.99)
            'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
          if (s.rotation.abs() > 0.1) ...[
            if (alpha >= 0.99) 'format=rgba',
            _rotateFilter(s.rotation),
          ],
        ];
        filterParts.add('[$stkIdx:v]${prepFilters.join(",")}$stkLabel');

        final out = '[vsx$layerIdx]';
        final ov = _overlayFilter(
          project: project,
          targetId: s.id,
          cx: cx,
          cy: cy,
          outW: outW,
          outH: outH,
          start: start,
          end: end,
        );
        filterParts.add('$videoOut$stkLabel$ov$out');
        videoOut = out;
      } else if (layer.kind == 'text') {
        final t = layer.data as ReelTextLayer;
        final start = NumericGuard.sanitizeDouble(
            t.startTime.inMilliseconds / 1000, 0, 86400, 0);
        final end = NumericGuard.sanitizeDouble(
            t.endTime.inMilliseconds / 1000, start, 86400, start + 1);
        final pngPath = textFiles[t.id];
        if (pngPath != null && File(pngPath).existsSync()) {
          // Pixel-accurate text PNG (supports font, wrapping, shadow, bg & rotation).
          final txtIdx = nextInputIndex++;
          inputs.addAll(['-i', _escPath(pngPath)]);
          final alpha = t.opacity.clamp(0.0, 1.0);
          final cx = (t.x * outW).round();
          final cy = (t.y * outH).round();
          final txtLabel = '[txt$layerIdx]';
          final prepFilters = <String>[
            if (alpha < 0.99)
              'format=rgba,colorchannelmixer=aa=${alpha.toStringAsFixed(2)}',
            if (t.rotation.abs() > 0.1) ...[
              if (alpha >= 0.99) 'format=rgba',
              _rotateFilter(t.rotation),
            ],
          ];
          if (prepFilters.isNotEmpty) {
            filterParts.add('[$txtIdx:v]${prepFilters.join(",")}$txtLabel');
          }
          final useLabel = prepFilters.isNotEmpty ? txtLabel : '[$txtIdx:v]';
          final out = '[vt$layerIdx]';
          final ov = _overlayFilter(
            project: project,
            targetId: t.id,
            cx: cx,
            cy: cy,
            outW: outW,
            outH: outH,
            start: start,
            end: end,
          );
          filterParts.add('$videoOut$useLabel$ov$out');
          videoOut = out;
        } else {
          // Fallback drawtext if PNG rendering was unavailable.
          final esc = _escText(t.text);
          final fs = (t.fontSize.clamp(10.0, 64.0) *
                  t.scale.clamp(0.2, 5.0) *
                  uiScale)
              .round()
              .clamp(10, 420);
          final nx = t.x.clamp(0.0, 1.0).toStringAsFixed(6);
          final ny = t.y.clamp(0.0, 1.0).toStringAsFixed(6);
          final fontColor = _hexColor(t.color, extraAlpha: t.opacity);
          final boxOpt = t.bgColor != 0
              ? ':box=1:boxcolor=${_hexColor(t.bgColor, extraAlpha: t.opacity)}:boxborderw=${(6 * uiScale).round().clamp(2, 24)}'
              : '';
          final fontOpt = fontFile != null ? "fontfile='$fontFile':" : '';
          final out = '[vt$layerIdx]';
          filterParts.add(
            "${videoOut}drawtext=${fontOpt}text='$esc':fontcolor=$fontColor:fontsize=$fs$boxOpt:x='(w-text_w)*$nx':y='(h-text_h)*$ny':enable='between(t,$start,$end)'$out",
          );
          videoOut = out;
        }
      }
    }

    // 6. Audio inputs (placed AFTER video & overlay inputs).
    final audioInputsStart = nextInputIndex;
    final activeAudioTracks = project.audioTracks
        .where((a) => !a.mute && a.sourcePath.isNotEmpty)
        .toList();
    for (final a in activeAudioTracks) {
      inputs.addAll(['-i', _escPath(a.sourcePath)]);
    }

    final videoHasAudio =
        firstClipHasAudio && project.videoTracks.any((v) => !v.mute);
    // The single-pass graph handles exactly one clip (multi-clip exports use
    // the two-pass pipeline), so tempo/volume can be applied to its audio.
    final firstClip =
        project.videoTracks.isNotEmpty ? project.videoTracks.first : null;
    final firstSpeed =
        firstClip != null ? NumericGuard.sanitizeSpeed(firstClip.speed) : 1.0;
    final firstVolume =
        firstClip != null ? NumericGuard.sanitizeVolume(firstClip.volume) : 1.0;
    String firstAudioLabel = '[0:a]';
    if (videoHasAudio) {
      firstAudioLabel = '[a0]';
      filterParts.add(
        '[0:a]aresample=48000,'
        'aformat=sample_fmts=fltp:channel_layouts=stereo'
        '${firstVolume != 1.0 ? ',volume=${firstVolume.toStringAsFixed(2)}' : ''}'
        '${firstSpeed != 1.0 ? ',${atempoChain(firstSpeed)}' : ''}$firstAudioLabel',
      );
    }
    String? audioOutLabel;
    final audioLabels = <String>[
      if (videoHasAudio) firstAudioLabel,
    ];
    for (int i = 0; i < activeAudioTracks.length; i++) {
      final label = '[au$i]';
      filterParts.add(
        audioTrackChain(
          activeAudioTracks[i],
          '[${audioInputsStart + i}:a]',
          label,
        ),
      );
      audioLabels.add(label);
    }
    if (audioLabels.length >= 2) {
      audioOutLabel = '[aout]';
      filterParts.add(
        '${audioLabels.join('')}amix=inputs=${audioLabels.length}:duration=longest:dropout_transition=2$audioOutLabel',
      );
    } else if (audioLabels.length == 1) {
      audioOutLabel = audioLabels.first;
    }

    final filterComplex = filterParts.join(';');

    return <String>[
      ...inputs,
      if (filterComplex.isNotEmpty) ...['-filter_complex', filterComplex],
      '-map', videoOut,
      if (audioOutLabel != null) ...['-map', audioOutLabel],
      '-threads', '4',
      '-r', '$fps',
      '-c:v', preset.vCodec,
      '-pix_fmt', 'yuv420p',
      '-b:v', '${preset.vBitrate}k',
      '-preset', 'ultrafast',
      '-x264-params', 'threads=4:rc-lookahead=0',
      '-c:a', preset.aCodec,
      '-b:a', '${preset.aBitrate}k',
      '-max_muxing_queue_size', '1024',
      '-movflags', '+faststart',
      '-y', _escPath(outputPath),
    ];
  }

  /// FFmpeg's `atempo` filter only accepts 0.5–2.0 per instance, so speeds
  /// outside that range are expressed as a chain (e.g. 4x -> 2.0,2.0 and
  /// 0.25x -> 0.5,0.5). Keeps audio in sync with `setpts` at every speed.
  static String atempoChain(double speed) {
    var remaining = NumericGuard.sanitizeSpeed(speed);
    final parts = <String>[];
    while (remaining > 2.0 + 1e-9) {
      parts.add('atempo=2.0');
      remaining /= 2.0;
    }
    while (remaining < 0.5 - 1e-9) {
      parts.add('atempo=0.5');
      remaining /= 0.5;
    }
    if ((remaining - 1.0).abs() > 0.001) {
      parts.add('atempo=${remaining.toStringAsFixed(4)}');
    }
    return parts.join(',');
  }

  /// Filter chain for one user audio track: trim the source range, apply
  /// fade in/out and volume, then offset it on the timeline. Without this the
  /// export mixed every audio file raw from 0 s and ignored trim/volume/fades.
  static String audioTrackChain(
    ReelAudioTrack track,
    String inputLabel,
    String outputLabel,
  ) {
    final trimStart =
        (track.trimStart.inMilliseconds / 1000).clamp(0.0, 86400.0);
    final trimEnd = (track.trimEnd.inMilliseconds / 1000).clamp(0.0, 86400.0);
    final hasEnd = trimEnd > trimStart;
    final duration = hasEnd ? trimEnd - trimStart : 0.0;
    final offsetMs = track.startTime.inMilliseconds.clamp(0, 86400000);

    final parts = <String>[
      'atrim=start=${trimStart.toStringAsFixed(3)}'
          '${hasEnd ? ':end=${trimEnd.toStringAsFixed(3)}' : ''}',
      'asetpts=PTS-STARTPTS',
      'aresample=48000',
      'aformat=sample_fmts=fltp:channel_layouts=stereo',
    ];
    final fadeIn = track.fadeIn.inMilliseconds / 1000;
    if (fadeIn > 0) {
      parts.add('afade=t=in:st=0:d=${fadeIn.toStringAsFixed(3)}');
    }
    final fadeOut = track.fadeOut.inMilliseconds / 1000;
    if (fadeOut > 0 && hasEnd) {
      final st = (duration - fadeOut).clamp(0.0, duration);
      parts.add(
        'afade=t=out:st=${st.toStringAsFixed(3)}:d=${fadeOut.toStringAsFixed(3)}',
      );
    }
    if (offsetMs > 0) {
      parts.add('adelay=$offsetMs|$offsetMs');
    }
    final volume = NumericGuard.sanitizeVolume(track.volume);
    if (volume != 1.0) {
      parts.add('volume=${volume.toStringAsFixed(2)}');
    }
    return '$inputLabel${parts.join(',')}$outputLabel';
  }

  static String _rotateFilter(double degrees) {
    final rad = (degrees * math.pi / 180.0).toStringAsFixed(5);
    return 'rotate=$rad:c=none:ow=rotw($rad):oh=roth($rad)';
  }

  /// Builds an FFmpeg `overlay=...` filter string applying per-object
  /// entrance transitions (`slide_left`, `slide_right`, `slide_up`,
  /// `slide_down`) when a matching [ReelTransition.targetId] exists.
  static String _overlayFilter({
    required ReelProject project,
    required String targetId,
    required int cx,
    required int cy,
    required int outW,
    required int outH,
    required double start,
    required double end,
  }) {
    // Match Flutter's Align(Alignment(x * 2 - 1, y * 2 - 1)) positioning:
    // top-left = (canvasSize - objectSize) * normalizedPos, NOT center - size/2.
    final nx = (outW > 0 ? cx / outW : 0.5).clamp(0.0, 1.0).toStringAsFixed(6);
    final ny = (outH > 0 ? cy / outH : 0.5).clamp(0.0, 1.0).toStringAsFixed(6);
    final bx = "(main_w-overlay_w)*$nx";
    final by = "(main_h-overlay_h)*$ny";

    final tr =
        project.transitions.where((e) => e.targetId == targetId).firstOrNull;
    if (tr == null || tr.type == 'none' || tr.duration <= Duration.zero) {
      return "overlay=x='$bx':y='$by':enable='between(t,$start,$end)'";
    }
    final dur = (tr.duration.inMilliseconds / 1000.0).clamp(0.1, 2.0);
    final st = start.toStringAsFixed(3);
    final d = dur.toStringAsFixed(3);
    final dx = (outW * 0.25).round();
    final dy = (outH * 0.25).round();
    final ease = "(1-min(1\\,max(0\\,(t-$st)/$d)))";

    return switch (tr.type) {
      'slide_left' =>
        "overlay=x='$bx+$ease*$dx':y='$by':eval=frame:enable='between(t,$start,$end)'",
      'slide_right' =>
        "overlay=x='$bx-$ease*$dx':y='$by':eval=frame:enable='between(t,$start,$end)'",
      'slide_up' =>
        "overlay=x='$bx':y='$by+$ease*$dy':eval=frame:enable='between(t,$start,$end)'",
      'slide_down' =>
        "overlay=x='$bx':y='$by-$ease*$dy':eval=frame:enable='between(t,$start,$end)'",
      _ => "overlay=x='$bx':y='$by':enable='between(t,$start,$end)'",
    };
  }

  String _xfadeType(String t) {
    switch (t) {
      case 'slide':
        return 'slideleft';
      case 'wipe':
        return 'wiperight';
      case 'fade':
      default:
        return 'fade';
    }
  }
}
