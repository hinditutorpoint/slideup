import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/services/media_work_scheduler.dart';

void main() {
  final scheduler = MediaWorkScheduler.instance;

  setUp(scheduler.resetForTesting);
  tearDown(scheduler.resetForTesting);

  test('runs one job at a time', () async {
    var active = 0;
    var maxActive = 0;

    Future<bool> job(String id) => scheduler.schedule<bool>(
      id: id,
      priority: MediaWorkPriority.thumbnail,
      pauseOnly: false,
      task: (_) async {
        active++;
        maxActive = maxActive < active ? active : maxActive;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        active--;
        return true;
      },
    ).then((value) => value ?? false);

    await Future.wait([job('a'), job('b'), job('c')]);
    expect(maxActive, 1);
  });

  test('honors priority order', () async {
    final order = <String>[];
    Future<void> job(String id, MediaWorkPriority priority) =>
        scheduler.schedule<void>(
          id: id,
          priority: priority,
          pauseOnly: false,
          task: (_) async => order.add(id),
        );

    final futures = [
      job('prefetch', MediaWorkPriority.prefetch),
      job('thumbnail', MediaWorkPriority.thumbnail),
      job('seek', MediaWorkPriority.seekPreview),
      job('storyboard', MediaWorkPriority.storyboard),
    ];
    // The first job starts synchronously when scheduled; pause a microtask so
    // the rest are queued before the pump picks them up.
    await Future.wait(futures);
    expect(order, ['prefetch', 'seek', 'storyboard', 'thumbnail']);
  });

  test('pause-only work waits while playing and runs after pause', () async {
    scheduler.setPlaybackState(isPlaying: true, videoPath: 'video.mp4');
    var ran = false;

    final future = scheduler.schedule<bool>(
      id: 'storyboard',
      priority: MediaWorkPriority.storyboard,
      task: (_) async {
        ran = true;
        return true;
      },
    );

    await Future<void>.delayed(Duration.zero);
    expect(ran, isFalse);

    scheduler.setPlaybackState(isPlaying: false, videoPath: 'video.mp4');
    expect(await future, isTrue);
    expect(ran, isTrue);
  });

  test('resuming playback cancels queued pause-only work', () async {
    scheduler.setPlaybackState(isPlaying: false, videoPath: 'video.mp4');
    var ran = false;

    // A blocker keeps the queue from draining immediately.
    final blocker = scheduler.schedule<void>(
      id: 'blocker',
      priority: MediaWorkPriority.seekPreview,
      pauseOnly: false,
      task: (_) => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    final future = scheduler.schedule<bool>(
      id: 'queued',
      priority: MediaWorkPriority.prefetch,
      task: (_) async {
        ran = true;
        return true;
      },
    );

    scheduler.setPlaybackState(isPlaying: true, videoPath: 'video.mp4');
    expect(await future, isNull);
    expect(ran, isFalse);
    await blocker;
  });

  test('running pause-only work receives a cancellation token', () async {
    scheduler.setPlaybackState(isPlaying: false, videoPath: 'video.mp4');
    final started = Completer<void>();
    final cancelled = Completer<bool>();

    final future = scheduler.schedule<bool>(
      id: 'long',
      priority: MediaWorkPriority.storyboard,
      task: (token) async {
        started.complete();
        while (!token.isCancelled) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        cancelled.complete(true);
        return false;
      },
    );

    await started.future;
    scheduler.setPlaybackState(isPlaying: true, videoPath: 'video.mp4');
    expect(await cancelled.future, isTrue);
    expect(await future, isFalse);
  });

  test('deduplicates the same job id', () async {
    var runs = 0;
    Future<int?> job() => scheduler.schedule<int>(
      id: 'same',
      priority: MediaWorkPriority.thumbnail,
      pauseOnly: false,
      task: (_) async {
        runs++;
        return 7;
      },
    );

    final results = await Future.wait([job(), job(), job()]);
    expect(results, [7, 7, 7]);
    expect(runs, 1);
  });

  test('cancelByPrefix stops matching queued jobs only', () async {
    final blocker = scheduler.schedule<void>(
      id: 'blocker',
      priority: MediaWorkPriority.seekPreview,
      pauseOnly: false,
      task: (_) => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    var ran = false;
    final story = scheduler.schedule<bool>(
      id: 'storyboard:key',
      priority: MediaWorkPriority.storyboard,
      task: (_) async {
        ran = true;
        return true;
      },
    );
    final other = scheduler.schedule<bool>(
      id: 'thumbnail:key',
      priority: MediaWorkPriority.thumbnail,
      task: (_) async => true,
    );

    scheduler.cancelByPrefix('storyboard:');
    expect(await story, isNull);
    expect(ran, isFalse);
    expect(await other, isTrue);
    await blocker;
  });
}
