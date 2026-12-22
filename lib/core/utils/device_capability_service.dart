import 'dart:io' show Platform;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// Detects whether the current device is low-end so heavy AI features can be
/// disabled automatically (GPU upscaler shaders, extra inference threads).
///
/// Detection is done once and cached. The user can turn automatic low-end mode
/// off in Settings, which keeps the hardware facts but ignores them.
class DeviceCapabilityService {
  DeviceCapabilityService._();
  static final DeviceCapabilityService instance = DeviceCapabilityService._();

  // A device is treated as low-end when Android itself flags it as low-RAM,
  // when it has 3 GB of RAM or less, or when it has only 4 GB and 4 cores.
  static const int _lowEndMaxRamMb = 3072;
  static const int _midMaxRamMb = 4096;
  static const int _lowEndMaxCores = 4;

  /// True when low-end mode is active (hardware is low-end AND the user has not
  /// disabled automatic low-end mode).
  final ValueNotifier<bool> lowEndMode = ValueNotifier<bool>(false);
  bool get isLowEnd => lowEndMode.value;

  /// Total physical RAM in megabytes, when the platform reports it.
  int? totalRamMb;

  /// Number of logical CPU cores, when the platform reports it.
  int? processorCount;

  bool _hardwareLowEnd = false;
  bool _enabled = true;
  Future<bool>? _detecting;

  /// Runs detection once and applies [enabled]. Safe to call repeatedly.
  Future<bool> ensureDetected({bool? enabled}) {
    if (enabled != null) _enabled = enabled;
    _detecting ??= _detect();
    return _detecting!;
  }

  /// Applies the user's "automatic low-end mode" setting. When turned off,
  /// heavy features are allowed again immediately.
  void setEnabled(bool enabled) {
    _enabled = enabled;
    lowEndMode.value = enabled && _hardwareLowEnd;
  }

  /// Threads for on-device inference: leaves a core for playback/UI and caps
  /// at 2 on low-end devices to avoid thermal throttling.
  int aiThreads({int max = 4}) {
    final cores = processorCount ?? Platform.numberOfProcessors;
    if (cores <= 1) return 1;
    final cap = isLowEnd ? 2 : max;
    return (cores - 1).clamp(1, cap);
  }

  /// Short human readable summary for Settings, e.g. "3 GB RAM · 8 cores".
  String? get deviceSummary {
    if (totalRamMb == null) return null;
    final gb = (totalRamMb! / 1024).toStringAsFixed(totalRamMb! % 1024 == 0 ? 0 : 1);
    final cores = processorCount;
    return cores == null ? '$gb GB RAM' : '$gb GB RAM · $cores cores';
  }

  Future<bool> _detect() async {
    try {
      processorCount = Platform.numberOfProcessors;
      if (!kIsWeb && Platform.isAndroid) {
        final info = await DeviceInfoPlugin().androidInfo;
        totalRamMb = info.physicalRamSize; // Already in megabytes.
        final ram = totalRamMb!;
        final cores = processorCount!;
        _hardwareLowEnd = info.isLowRamDevice ||
            ram <= _lowEndMaxRamMb ||
            (ram <= _midMaxRamMb && cores <= _lowEndMaxCores);
      } else {
        // Desktop/iOS: only extremely small core counts count as low-end.
        _hardwareLowEnd = processorCount! <= 2;
      }
    } catch (e) {
      debugPrint('Device capability detection error: $e');
      _hardwareLowEnd = false;
    }
    lowEndMode.value = _enabled && _hardwareLowEnd;
    debugPrint(
      '📱 Low-end mode: ${lowEndMode.value} '
      '(RAM: ${totalRamMb ?? '?'} MB, cores: ${processorCount ?? '?'})',
    );
    return lowEndMode.value;
  }
}
