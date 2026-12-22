import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Keeps audiobook chapter generation alive while the app is in the
/// background. A wakelock only keeps the CPU awake - Android can still kill a
/// backgrounded process - so queue processing runs a foreground service and
/// mirrors its progress into the persistent notification.
///
/// Every call is best effort: the converter or reel export may already own
/// the single flutter_foreground_task service, and that must never break
/// generation.
class AudiobookForegroundService {
  AudiobookForegroundService._();

  static final AudiobookForegroundService instance =
      AudiobookForegroundService._();

  static const String _channelId = 'slideup_audiobook_generation';
  static const int _serviceId = 6603;

  bool _initialized = false;
  bool _ownsService = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: _channelId,
        channelName: 'Audiobook generation',
        channelDescription: 'Keeps audiobook generation running in the background',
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

  Future<void> start({
    String title = 'Generating audiobook',
    String text = 'Preparing…',
  }) async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        // Another feature - or an earlier generation run - already owns the
        // service. Only refresh the notification when we are the owner;
        // never hijack someone else's.
        if (_ownsService) {
          await FlutterForegroundTask.updateService(
            notificationTitle: title,
            notificationText: text,
          );
        }
        return;
      }

      await _ensureInitialized();

      final result = await FlutterForegroundTask.startService(
        serviceId: _serviceId,
        serviceTypes: [ForegroundServiceTypes.mediaProcessing],
        notificationTitle: title,
        notificationText: text,
      );
      _ownsService = result is ServiceRequestSuccess;
    } catch (_) {
      _ownsService = false;
    }
  }

  Future<void> update(String title, String text) async {
    if (!_ownsService) return;
    try {
      if (!await FlutterForegroundTask.isRunningService) {
        _ownsService = false;
        return;
      }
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
