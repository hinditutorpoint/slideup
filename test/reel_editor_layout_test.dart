import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/features/reel_editor/ui/reel_editor_screen.dart';

/// Pumps the reel editor at several phone/tablet sizes and orientations and
/// fails on any RenderFlex overflow. Spec section 3 requires zero overflow.
void main() {
  for (final size in const [
    Size(320, 568),
    Size(375, 667),
    Size(360, 800),
    Size(800, 600), // tablet landscape
    Size(1280, 800), // large tablet landscape
  ]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';
    testWidgets('ReelEditorScreen has no overflow at $label', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;

      try {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: ReelEditorScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        for (final tab in const ['Layers', 'Trans.', 'Tracks', 'Props', 'AI']) {
          final finder = find.text(tab);
          if (finder.evaluate().isNotEmpty) {
            await tester.ensureVisible(finder.first);
            await tester.tap(finder.first);
            await tester.pump(const Duration(milliseconds: 300));
          }
        }
      } finally {
        FlutterError.onError = prevOnError;
      }

      final overflows = errors
          .where((e) => e.toString().contains('RenderFlex overflowed'))
          .toList();
      expect(
        overflows,
        isEmpty,
        reason: overflows.map((e) => e.exceptionAsString()).join('\n'),
      );
    });
  }
}
