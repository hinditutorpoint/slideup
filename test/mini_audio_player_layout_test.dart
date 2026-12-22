import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/core/theme/app_theme.dart';
import 'package:slideup/models/media_file.dart';
import 'package:slideup/providers/audio_handler_provider.dart';
import 'package:slideup/providers/mini_player_provider.dart';
import 'package:slideup/providers/theme_provider.dart';
import 'package:slideup/services/audio_service.dart';
import 'package:slideup/widgets/mini_audio_player.dart';

void main() {
  final theme = AppTheme.getTheme(AppThemeMode.dark, Brightness.dark);

  for (final size in const [
    Size(320, 568),
    Size(360, 800),
    Size(800, 600),
    Size(200, 300),
    Size(320, 240),
  ]) {
    for (final tiny in [false, true]) {
      testWidgets('mini player fits at $size tiny=$tiny', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final handler = AudioPlayerHandler();
        handler.mediaItem.add(
          const MediaItem(
            id: '1',
            title: 'A really long track title that should be ellipsized',
            artist: 'A really long artist name that should be ellipsized too',
            album: 'Album',
          ),
        );

        final container = ProviderContainer(
          overrides: [audioHandlerProvider.overrideWithValue(handler)],
        );
        addTearDown(container.dispose);
        final media = MediaFile(
          id: '1',
          name: 'song.mp3',
          path: '/tmp/song.mp3',
          type: MediaType.audio,
          size: 1,
          dateModified: DateTime(2020, 1, 1),
        );
        container.read(miniPlayerProvider.notifier).show(media, [media]);
        if (tiny) {
          container.read(miniPlayerProvider.notifier).setTiny(true);
        }

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: theme,
              home: const Scaffold(body: Stack(children: [MiniAudioPlayer()])),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(tester.takeException(), isNull);
      });
    }
  }
}
