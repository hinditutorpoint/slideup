import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

const MethodChannel _appNetworkStatsChannel =
    MethodChannel('com.slideup.mediaplayer/network_stats');

// ═══════════════════════════════════════════════════════
// ✅ SLIDE-UP NETWORK SPEED / DATA + DIGITAL CLOCK OVERLAY
// Shows when controls are HIDDEN
// ═══════════════════════════════════════════════════════

class NetworkClockOverlayWidget extends StatefulWidget {
  final bool visible;
  final bool showClock;
  final bool showDataUsage;

  const NetworkClockOverlayWidget({
    super.key,
    required this.visible,
    this.showClock = true,
    this.showDataUsage = true,
  });

  @override
  State<NetworkClockOverlayWidget> createState() =>
      _NetworkClockOverlayWidgetState();
}

class _NetworkClockOverlayWidgetState extends State<NetworkClockOverlayWidget> {
  Timer? _timer;
  String _currentTime = '';
  String _networkSpeed = '0 KB/s';
  String _totalConsumed = '0 KB';

  int _lastRxBytes = 0;
  int _totalBytes = 0;
  bool _isFirstRead = true;
  bool _unsupported = false;

  @override
  void initState() {
    super.initState();
    _updateTime();
    _initNetworkTracking();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _updateTime();
      _updateNetworkStats();
    });
  }

  @override
  void didUpdateWidget(NetworkClockOverlayWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showDataUsage && !oldWidget.showDataUsage) {
      _unsupported = false;
      _isFirstRead = true;
      _totalBytes = 0;
      _initNetworkTracking();
    }
    if (widget.showClock && !oldWidget.showClock) {
      _updateTime();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _updateTime() {
    if (!mounted || !widget.showClock) return;
    setState(() {
      _currentTime = DateFormat('hh:mm:ss a').format(DateTime.now());
    });
  }

  /// SlideUp-only cumulative RX bytes for this app's UID, from native
  /// Android TrafficStats. Returns null when unavailable on the device.
  Future<int?> _readAppRxBytes() async {
    try {
      final res = await _appNetworkStatsChannel
          .invokeMethod<Map<dynamic, dynamic>>('getAppTraffic');
      final rx = res?['rx'];
      if (rx is num && rx >= 0) return rx.toInt();
      return null;
    } on PlatformException catch (e) {
      debugPrint('⚠️ App traffic stats unavailable: ${e.code}');
      return null;
    } catch (e) {
      debugPrint('⚠️ App traffic stats read error: $e');
      return null;
    }
  }

  Future<void> _initNetworkTracking() async {
    if (!widget.showDataUsage) return;
    final rx = await _readAppRxBytes();
    if (!mounted) return;
    if (rx == null) {
      _unsupported = true;
      setState(() {
        _networkSpeed = '—';
        _totalConsumed = '—';
      });
      return;
    }
    _lastRxBytes = rx;
    _isFirstRead = false;
  }

  Future<void> _updateNetworkStats() async {
    if (!mounted || !widget.showDataUsage || _isFirstRead || _unsupported) {
      return;
    }

    final currentRx = await _readAppRxBytes();
    if (!mounted || currentRx == null) return;

    final delta = currentRx - _lastRxBytes;
    _lastRxBytes = currentRx;
    if (delta < 0) {
      // Counter reset (e.g. device reboot): ignore the bogus negative delta.
      setState(() {
        _networkSpeed = _formatSpeed(0);
        _totalConsumed = _formatBytes(_totalBytes);
      });
      return;
    }

    if (delta > 0) _totalBytes += delta;
    setState(() {
      _networkSpeed = _formatSpeed(delta);
      _totalConsumed = _formatBytes(_totalBytes);
    });
  }

  String _formatSpeed(int bytesPerSecond) {
    if (bytesPerSecond <= 0) return '0 KB/s';
    if (bytesPerSecond < 1024) return '$bytesPerSecond B/s';
    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: widget.visible ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 250),
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Top Left: SlideUp speed + data ──
                if (widget.showDataUsage)
                  _InfoChip(
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.arrow_downward_rounded,
                            color: Colors.greenAccent,
                            size: 12,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            _networkSpeed,
                            style: const TextStyle(
                              color: Colors.greenAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              shadows: [
                                Shadow(blurRadius: 4, color: Colors.black87),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.data_usage_rounded,
                            color: Colors.white70,
                            size: 11,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            _totalConsumed,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.w400,
                              shadows: [
                                Shadow(blurRadius: 4, color: Colors.black87),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),

                const Spacer(),

                // ── Top Right: Digital Clock ──
                if (widget.showClock)
                  _InfoChip(
                    children: [
                      Text(
                        _currentTime,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black87),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════
// ✅ INFO CHIP — Subtle pill-shaped background
// ═══════════════════════════════════════════════════════

class _InfoChip extends StatelessWidget {
  final List<Widget> children;

  const _InfoChip({required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}
