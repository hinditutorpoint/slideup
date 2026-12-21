import 'package:flutter/material.dart';

import '../../../widgets/subtitle_display.dart';
import '../services/streaming_caption_service.dart';

/// Bottom-center live caption line fed by [StreamingCaptionService].
///
/// Rendered above the controls and keeps the latest final sentence visible
/// until the next update or until the streaming session stops.
class LiveCaptionOverlay extends StatelessWidget {
  const LiveCaptionOverlay({super.key, this.bottomPadding = 132});

  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final service = StreamingCaptionService.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: service.isRunning,
      builder: (context, running, _) {
        if (!running) return const SizedBox.shrink();
        return ValueListenableBuilder<String>(
          valueListenable: service.liveText,
          builder: (context, text, _) {
            if (text.isEmpty) return const SizedBox.shrink();
            return IgnorePointer(
              child: SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(24, 0, 24, bottomPadding),
                    child: SubtitleDisplay(
                      text: text,
                      fontSize: 15,
                      backgroundColor: Colors.black.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
