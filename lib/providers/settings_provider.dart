import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../core/utils/device_capability_service.dart';

class AppSettings {
  final bool videoPopupEnabled;
  final bool backgroundAudioEnabled;
  final bool autoPlayNext;
  final bool askResumeLastPosition;
  final bool recentHistoryEnabled;
  final bool showUpNextButton;
  final int upNextLeadSeconds;
  final bool skipIntroVideo;
  final int skipIntroLeadSeconds;
  final bool skipIntroInteractionRequired;
  final bool swipeToSwitchEnabled;
  final String defaultVideoQuality;
  final String downloadLocation;
  final String? speechService;
  final bool isDefaultMediaPlayer;
  bool? errorDebuggingEnabled;
  final bool enableDoubleTapSeek;
  final bool enableSeekPreview;
  final bool enableDoubleTapAccumulator;
  final bool showNetworkClock;
  final bool showNetworkDataUsage;
  final bool preferMultilingualLiveCaptions;
  final bool autoLowEndMode;

  AppSettings({
    this.videoPopupEnabled = false,
    this.backgroundAudioEnabled = true,
    this.autoPlayNext = true,
    this.askResumeLastPosition = false,
    this.recentHistoryEnabled = true,
    this.showUpNextButton = true,
    this.upNextLeadSeconds = 15,
    this.skipIntroVideo = false,
    this.skipIntroLeadSeconds = 30,
    this.skipIntroInteractionRequired = false,
    this.swipeToSwitchEnabled = true,
    this.defaultVideoQuality = 'Auto',
    this.downloadLocation = '/storage/emulated/0/Download',
    this.speechService,
    this.isDefaultMediaPlayer = false,
    this.errorDebuggingEnabled = false,
    this.enableDoubleTapSeek = true,
    this.enableSeekPreview = true,
    this.enableDoubleTapAccumulator = true,
    this.showNetworkClock = true,
    this.showNetworkDataUsage = true,
    this.preferMultilingualLiveCaptions = false,
    this.autoLowEndMode = true,
  });

  AppSettings copyWith({
    bool? videoPopupEnabled,
    bool? backgroundAudioEnabled,
    bool? autoPlayNext,
    bool? askResumeLastPosition,
    bool? recentHistoryEnabled,
    bool? showUpNextButton,
    int? upNextLeadSeconds,
    bool? skipIntroVideo,
    int? skipIntroLeadSeconds,
    bool? skipIntroInteractionRequired,
    bool? swipeToSwitchEnabled,
    String? defaultVideoQuality,
    String? downloadLocation,
    String? speechService,
    bool? isDefaultMediaPlayer,
    bool? errorDebuggingEnabled,
    bool? enableDoubleTapSeek,
    bool? enableSeekPreview,
    bool? enableDoubleTapAccumulator,
    bool? showNetworkClock,
    bool? showNetworkDataUsage,
    bool? preferMultilingualLiveCaptions,
    bool? autoLowEndMode,
  }) {
    return AppSettings(
      videoPopupEnabled: videoPopupEnabled ?? this.videoPopupEnabled,
      backgroundAudioEnabled:
          backgroundAudioEnabled ?? this.backgroundAudioEnabled,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      askResumeLastPosition:
          askResumeLastPosition ?? this.askResumeLastPosition,
      recentHistoryEnabled: recentHistoryEnabled ?? this.recentHistoryEnabled,
      showUpNextButton: showUpNextButton ?? this.showUpNextButton,
      upNextLeadSeconds: upNextLeadSeconds ?? this.upNextLeadSeconds,
      skipIntroVideo: skipIntroVideo ?? this.skipIntroVideo,
      skipIntroLeadSeconds:
          skipIntroLeadSeconds ?? this.skipIntroLeadSeconds,
      skipIntroInteractionRequired:
          skipIntroInteractionRequired ?? this.skipIntroInteractionRequired,
      swipeToSwitchEnabled:
          swipeToSwitchEnabled ?? this.swipeToSwitchEnabled,
      defaultVideoQuality: defaultVideoQuality ?? this.defaultVideoQuality,
      downloadLocation: downloadLocation ?? this.downloadLocation,
      speechService: speechService ?? this.speechService,
      isDefaultMediaPlayer: isDefaultMediaPlayer ?? this.isDefaultMediaPlayer,
      errorDebuggingEnabled:
          errorDebuggingEnabled ?? this.errorDebuggingEnabled,
      enableDoubleTapSeek: enableDoubleTapSeek ?? this.enableDoubleTapSeek,
      enableSeekPreview: enableSeekPreview ?? this.enableSeekPreview,
      enableDoubleTapAccumulator:
          enableDoubleTapAccumulator ?? this.enableDoubleTapAccumulator,
      showNetworkClock: showNetworkClock ?? this.showNetworkClock,
      showNetworkDataUsage:
          showNetworkDataUsage ?? this.showNetworkDataUsage,
      preferMultilingualLiveCaptions:
          preferMultilingualLiveCaptions ?? this.preferMultilingualLiveCaptions,
      autoLowEndMode: autoLowEndMode ?? this.autoLowEndMode,
    );
  }
}

class SettingsNotifier extends Notifier<AppSettings> {
  late Box _settingsBox;
  bool _isInitialized = false;

  @override
  AppSettings build() {
    _init();
    return AppSettings();
  }

  Future<void> _init() async {
    if (_isInitialized) return;

    try {
      _settingsBox = await Hive.openBox('settings');

      state = AppSettings(
        videoPopupEnabled: _settingsBox.get(
          'videoPopupEnabled',
          defaultValue: false,
        ),
        backgroundAudioEnabled: _settingsBox.get(
          'backgroundAudioEnabled',
          defaultValue: true,
        ),
        autoPlayNext: _settingsBox.get('autoPlayNext', defaultValue: true),
        askResumeLastPosition: _settingsBox.get(
          'askResumeLastPosition',
          defaultValue: false,
        ),
        recentHistoryEnabled: _settingsBox.get(
          'recentHistoryEnabled',
          defaultValue: true,
        ),
        showUpNextButton: _settingsBox.get(
          'showUpNextButton',
          defaultValue: true,
        ),
        upNextLeadSeconds: _settingsBox.get(
          'upNextLeadSeconds',
          defaultValue: 15,
        ),
        skipIntroVideo: _settingsBox.get(
          'skipIntroVideo',
          defaultValue: false,
        ),
        skipIntroLeadSeconds: _settingsBox.get(
          'skipIntroLeadSeconds',
          defaultValue: 30,
        ),
        skipIntroInteractionRequired: _settingsBox.get(
          'skipIntroInteractionRequired',
          defaultValue: false,
        ),
        swipeToSwitchEnabled: _settingsBox.get(
          'swipeToSwitchEnabled',
          defaultValue: true,
        ),
        errorDebuggingEnabled: _settingsBox.get(
          'errorDebuggingEnabled',
          defaultValue: false,
        ),
        defaultVideoQuality: _settingsBox.get(
          'defaultVideoQuality',
          defaultValue: 'Auto',
        ),
        downloadLocation: _settingsBox.get(
          'downloadLocation',
          defaultValue: '/storage/emulated/0/Download',
        ),
        speechService: _settingsBox.get('speechService'),
        isDefaultMediaPlayer: _settingsBox.get(
          'isDefaultMediaPlayer',
          defaultValue: false,
        ),
        enableDoubleTapSeek: _settingsBox.get(
          'enableDoubleTapSeek',
          defaultValue: true,
        ),
        enableSeekPreview: _settingsBox.get(
          'enableSeekPreview',
          defaultValue: true,
        ),
        enableDoubleTapAccumulator: _settingsBox.get(
          'enableDoubleTapAccumulator',
          defaultValue: true,
        ),
        showNetworkClock: _settingsBox.get(
          'showNetworkClock',
          defaultValue: true,
        ),
        showNetworkDataUsage: _settingsBox.get(
          'showNetworkDataUsage',
          defaultValue: true,
        ),
        preferMultilingualLiveCaptions: _settingsBox.get(
          'preferMultilingualLiveCaptions',
          defaultValue: false,
        ),
        autoLowEndMode: _settingsBox.get(
          'autoLowEndMode',
          defaultValue: true,
        ),
      );

      _isInitialized = true;
    } catch (e) {
      debugPrint('Error initializing settings: $e');
    }
  }

  Future<void> _ensureInitialized() async {
    if (!_isInitialized) {
      await _init();
    }
  }

  Future<void> setVideoPopupEnabled(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('videoPopupEnabled', enabled);
    state = state.copyWith(videoPopupEnabled: enabled);
  }

  Future<void> setBackgroundAudioEnabled(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('backgroundAudioEnabled', enabled);
    state = state.copyWith(backgroundAudioEnabled: enabled);
  }

  Future<void> setAutoPlayNext(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('autoPlayNext', enabled);
    state = state.copyWith(autoPlayNext: enabled);
  }

  Future<void> setAskResumeLastPosition(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('askResumeLastPosition', enabled);
    state = state.copyWith(askResumeLastPosition: enabled);
  }

  Future<void> setRecentHistoryEnabled(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('recentHistoryEnabled', enabled);
    state = state.copyWith(recentHistoryEnabled: enabled);
  }

  Future<void> setShowUpNextButton(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('showUpNextButton', enabled);
    state = state.copyWith(showUpNextButton: enabled);
  }

  Future<void> setUpNextLeadSeconds(int seconds) async {
    await _ensureInitialized();
    await _settingsBox.put('upNextLeadSeconds', seconds);
    state = state.copyWith(upNextLeadSeconds: seconds);
  }

  Future<void> setSkipIntroVideo(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('skipIntroVideo', enabled);
    state = state.copyWith(skipIntroVideo: enabled);
  }

  Future<void> setSkipIntroLeadSeconds(int seconds) async {
    await _ensureInitialized();
    await _settingsBox.put('skipIntroLeadSeconds', seconds);
    state = state.copyWith(skipIntroLeadSeconds: seconds);
  }

  Future<void> setSkipIntroInteractionRequired(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('skipIntroInteractionRequired', enabled);
    state = state.copyWith(skipIntroInteractionRequired: enabled);
  }

  Future<void> setSwipeToSwitchEnabled(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('swipeToSwitchEnabled', enabled);
    state = state.copyWith(swipeToSwitchEnabled: enabled);
  }

  Future<void> setErrorDebuggingEnabled(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('errorDebuggingEnabled', enabled);
    state = state.copyWith(errorDebuggingEnabled: enabled);
  }

  Future<void> setVideoQuality(String quality) async {
    await _ensureInitialized();
    await _settingsBox.put('defaultVideoQuality', quality);
    state = state.copyWith(defaultVideoQuality: quality);
  }

  Future<void> setDownloadLocation(String location) async {
    await _ensureInitialized();
    await _settingsBox.put('downloadLocation', location);
    state = state.copyWith(downloadLocation: location);
  }

  Future<void> setAsDefaultPlayer(bool isDefault) async {
    await _ensureInitialized();
    await _settingsBox.put('isDefaultMediaPlayer', isDefault);
    state = state.copyWith(isDefaultMediaPlayer: isDefault);
  }

  Future<void> setEnableDoubleTapSeek(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('enableDoubleTapSeek', enabled);
    state = state.copyWith(enableDoubleTapSeek: enabled);
  }

  Future<void> setEnableSeekPreview(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('enableSeekPreview', enabled);
    state = state.copyWith(enableSeekPreview: enabled);
  }

  Future<void> setEnableDoubleTapAccumulator(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('enableDoubleTapAccumulator', enabled);
    state = state.copyWith(enableDoubleTapAccumulator: enabled);
  }

  Future<void> setShowNetworkClock(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('showNetworkClock', enabled);
    state = state.copyWith(showNetworkClock: enabled);
  }

  Future<void> setShowNetworkDataUsage(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('showNetworkDataUsage', enabled);
    state = state.copyWith(showNetworkDataUsage: enabled);
  }

  Future<void> setPreferMultilingualLiveCaptions(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('preferMultilingualLiveCaptions', enabled);
    state = state.copyWith(preferMultilingualLiveCaptions: enabled);
  }

  Future<void> setAutoLowEndMode(bool enabled) async {
    await _ensureInitialized();
    await _settingsBox.put('autoLowEndMode', enabled);
    state = state.copyWith(autoLowEndMode: enabled);
    DeviceCapabilityService.instance.setEnabled(enabled);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);
