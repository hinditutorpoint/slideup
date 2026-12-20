import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Keeps a reel export alive while the app is in the background (spec section
/// 24). Android only lets a process survive that long when it runs a
/// foreground service, so the export starts one and mirrors its progress into
/// the persistent notification.
///
/// Every call is best effort: a missing notification permission or a service
/// already owned by another feature must never break the export itself.
class ReelExportNotificationService {
  ReelExportNotificationService._();

  static final ReelExportNotificationService instance =
      ReelExportNotificationService._();

  static const String _channelId = 'slideup_reel_export';
  static const int _serviceId = 6602;

  bool _initialized = false;
  bool _ownsService = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: _channelId,
        channelName: 'Reel exports',
        channelDescription: 'Keeps reel exports running in the background',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
        showBadge: false,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
    FlutterForegroundTask.initCommunicationPort();
    _initialized = true;
  }

  Future<void> start() async {
    try {
      await _ensureInitialized();
      final result = await FlutterForegroundTask.startService(
        serviceId: _serviceId,
        serviceTypes: [ForegroundServiceTypes.mediaProcessing],
        notificationTitle: 'Exporting reel',
        notificationText: 'Preparing…',
      );
      // Only stop the service later if this export actually started it; the
      // converter may already own a running service.
      _ownsService = result is ServiceRequestSuccess;
    } catch (_) {
      _ownsService = false;
    }
  }

  Future<void> update(String title, String text) async {
    try {
      if (!await FlutterForegroundTask.isRunningService) return;
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: text,
      );
    } catch (_) {}
  }

  Future<void> stop() async {
    try {
      if (_ownsService && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {
      // Ignore: the service is only a stability aid.
    } finally {
      _ownsService = false;
    }
  }
}
