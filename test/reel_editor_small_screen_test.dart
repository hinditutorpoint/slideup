import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/features/reel_editor/ui/reel_editor_screen.dart';

void main() {
  testWidgets('ReelEditorScreen has no overflow on 320x568 small screen',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add(details);
    };

    try {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: ReelEditorScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Tap through key compact dock tabs on a small viewport.
      for (final label in const ['Layers', 'Trans.', 'Tracks', 'Props', 'AI']) {
        final finder = find.text(label);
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
