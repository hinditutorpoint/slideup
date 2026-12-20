import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/features/reel_editor/engine/export/ffmpeg_engine.dart';
import 'package:slideup/features/reel_editor/models/reel_project.dart';
import 'package:slideup/features/reel_editor/providers/history_provider.dart';

ReelProject _sampleProject() {
  final now = DateTime(2026, 1, 2, 3, 4, 5);
  return ReelProject(
    id: 'p1',
    name: 'Test Reel',
    createdAt: now,
    modifiedAt: now,
    videoTracks: [
      ReelVideoTrack(
        id: 'v1',
        sourcePath: '/media/a.mp4',
        sourceDuration: const Duration(seconds: 10),
        trimStart: const Duration(seconds: 1),
        trimEnd: const Duration(seconds: 6),
        speed: 2.0,
      ),
      ReelVideoTrack(
        id: 'v2',
        sourcePath: '/media/b.mp4',
        sourceDuration: const Duration(seconds: 10),
        startTime: const Duration(seconds: 5),
        trimEnd: const Duration(seconds: 5),
      ),
    ],
    textLayers: [
      ReelTextLayer(
        id: 't1',
        text: 'Hello',
        startTime: Duration.zero,
        endTime: const Duration(seconds: 2),
      ),
    ],
  );
}

void main() {
  group('ReelProject', () {
    test('JSON round-trip preserves tracks and layers', () {
      final original = _sampleProject();
      // Hive stores strings, so go through encode/decode like the repository.
      final restored = ReelProject.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.version, ReelProject.currentVersion);
      expect(restored.videoTracks.length, 2);
      expect(restored.videoTracks.first.sourcePath, '/media/a.mp4');
      expect(restored.videoTracks.first.speed, 2.0);
      expect(restored.textLayers.single.text, 'Hello');
      expect(restored.computedDuration, original.computedDuration);
    });

    test('computedDuration uses startTime + trimmed (speed-aware) duration', () {
      final p = _sampleProject();
      // v1: 5s source at 2x = 2.5s. v2: starts at 5s, 5s long = 10s total.
      expect(p.computedDuration, const Duration(seconds: 10));
    });

    test('computedDuration is zero without video tracks', () {
      final p = ReelProject.create('empty');
      expect(p.computedDuration, Duration.zero);
    });

    test('one malformed track does not discard the whole project', () {
      final json = _sampleProject().toJson();
      final good = (json['videoTracks'] as List).first;
      json['videoTracks'] = [42, good, 'not a map'];

      final restored = ReelProject.fromJson(json);

      expect(restored.videoTracks.length, 1);
      expect(restored.videoTracks.single.id, 'v1');
      // Other collections survive untouched.
      expect(restored.textLayers.single.id, 't1');
    });

    test('null JSON is rejected', () {
      expect(() => ReelProject.fromJson(null), throwsFormatException);
    });
  });

  group('HistoryNotifier', () {
    test('coalesces rapid pushes with the same id', () {
      final h = HistoryNotifier();
      final p = _sampleProject();
      h.push(p, coalesceId: 'slider');
      h.push(p, coalesceId: 'slider');
      expect(h.state.undoStack.length, 1);
    });

    test('does not coalesce an edit made right after undo', () {
      final h = HistoryNotifier();
      final p = _sampleProject();
      h.push(p, coalesceId: 'slider');
      expect(h.undo(p), isNotNull);
      expect(h.state.canUndo, isFalse);

      h.push(p, coalesceId: 'slider');
      expect(h.state.undoStack.length, 1);
    });
  });

  group('FfmpegEngine.atempoChain', () {
    test('is empty at 1x', () {
      expect(FfmpegEngine.atempoChain(1.0), isEmpty);
    });

    test('uses a single filter inside 0.5x-2x', () {
      expect(FfmpegEngine.atempoChain(1.5), 'atempo=1.5000');
    });

    test('chains filters above 2x', () {
      expect(FfmpegEngine.atempoChain(4.0), 'atempo=2.0,atempo=2.0000');
    });

    test('chains filters below 0.5x', () {
      expect(FfmpegEngine.atempoChain(0.25), 'atempo=0.5,atempo=0.5000');
    });

    test('net tempo matches the requested speed', () {
      for (final speed in [0.25, 0.5, 1.0, 1.75, 2.0, 3.0, 4.0]) {
        final chain = FfmpegEngine.atempoChain(speed);
        var net = 1.0;
        for (final part in chain.split(',').where((s) => s.isNotEmpty)) {
          net *= double.parse(part.substring('atempo='.length));
        }
        expect(net, closeTo(speed, 0.01), reason: 'speed $speed -> $chain');
      }
    });
  });

  group('FfmpegEngine.audioTrackChain', () {
    test('applies trim, offset, volume and fades', () {
      final chain = FfmpegEngine.audioTrackChain(
        ReelAudioTrack(
          id: 'a1',
          sourcePath: '/media/voice.m4a',
          startTime: const Duration(seconds: 2),
          trimStart: const Duration(seconds: 1),
          trimEnd: const Duration(seconds: 6),
          volume: 0.5,
          fadeIn: const Duration(milliseconds: 500),
          fadeOut: const Duration(seconds: 1),
        ),
        '[1:a]',
        '[au0]',
      );
      expect(chain, startsWith('[1:a]'));
      expect(chain, endsWith('[au0]'));
      expect(chain, contains('atrim=start=1.000:end=6.000'));
      expect(chain, contains('asetpts=PTS-STARTPTS'));
      expect(chain, contains('afade=t=in:st=0:d=0.500'));
      // Trimmed length is 5s, so a 1s fade-out starts at 4s.
      expect(chain, contains('afade=t=out:st=4.000:d=1.000'));
      expect(chain, contains('adelay=2000|2000'));
      expect(chain, contains('volume=0.50'));
    });

    test('omits optional filters at neutral settings', () {
      final chain = FfmpegEngine.audioTrackChain(
        ReelAudioTrack(
          id: 'a2',
          sourcePath: '/x.m4a',
          trimEnd: Duration.zero,
          fadeOut: const Duration(seconds: 1),
        ),
        '[2:a]',
        '[au1]',
      );
      expect(chain, contains('atrim=start=0.000'));
      expect(chain, isNot(contains(':end=')));
      // Without a known end the fade-out cannot be placed.
      expect(chain, isNot(contains('afade=t=out')));
      expect(chain, isNot(contains('adelay')));
      expect(chain, isNot(contains('volume=')));
    });
  });

  group('FfmpegEngine.buildTransitionJoinCommand', () {
    test('overlaps the right clip by the transition duration', () {
      final args = FfmpegEngine().buildTransitionJoinCommand(
        leftPath: '/tmp/left.mp4',
        rightPath: '/tmp/right.mp4',
        outputPath: '/tmp/out.mp4',
        leftDurationMs: 4000,
        transitionType: 'fade',
        transitionSec: 0.5,
        fps: 30,
        vCodec: 'libx264',
        vBitrate: 8000,
        aCodec: 'aac',
        aBitrate: 128,
      );
      final filter = args[args.indexOf('-filter_complex') + 1];
      expect(filter, contains('xfade=transition='));
      expect(filter, contains('duration=0.500:offset=3.500'));
      expect(filter, contains('adelay=delays=3500|3500'));
    });
  });
}
