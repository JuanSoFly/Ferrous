import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Payload describing the native collapsed floating bubble head appearance.
@immutable
class BubbleHeadPayload {
  final String activeBookId;
  final String title;
  final String? coverPath;
  final int count;
  final bool isTtsPlaying;
  final bool isEInk;
  final int accentColor;
  final bool autoTuckEnabled;
  final String? themeName;
  final int? surfaceColor;
  final int? borderColor;
  final String? cornerStyle;

  const BubbleHeadPayload({
    required this.activeBookId,
    required this.title,
    this.coverPath,
    this.count = 1,
    this.isTtsPlaying = false,
    this.isEInk = false,
    this.accentColor = 0xFFE0623A,
    this.autoTuckEnabled = true,
    this.themeName,
    this.surfaceColor,
    this.borderColor,
    this.cornerStyle,
  });

  Map<String, dynamic> toMap({bool? startExpanded}) {
    return <String, dynamic>{
      'activeBookId': activeBookId,
      'title': title,
      'coverPath': coverPath,
      'count': count < 1 ? 1 : count,
      'isTtsPlaying': isTtsPlaying,
      'isEInk': isEInk,
      'accentColor': accentColor,
      'autoTuckEnabled': autoTuckEnabled,
      if (themeName != null) 'themeName': themeName,
      if (surfaceColor != null) 'surfaceColor': surfaceColor,
      if (borderColor != null) 'borderColor': borderColor,
      if (cornerStyle != null) 'cornerStyle': cornerStyle,
      if (startExpanded != null) 'startExpanded': startExpanded,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BubbleHeadPayload &&
        other.activeBookId == activeBookId &&
        other.title == title &&
        other.coverPath == coverPath &&
        other.count == count &&
        other.isTtsPlaying == isTtsPlaying &&
        other.isEInk == isEInk &&
        other.accentColor == accentColor &&
        other.autoTuckEnabled == autoTuckEnabled &&
        other.themeName == themeName &&
        other.surfaceColor == surfaceColor &&
        other.borderColor == borderColor &&
        other.cornerStyle == cornerStyle;
  }

  @override
  int get hashCode => Object.hash(
        activeBookId,
        title,
        coverPath,
        count,
        isTtsPlaying,
        isEInk,
        accentColor,
        autoTuckEnabled,
        themeName,
        surfaceColor,
        borderColor,
        cornerStyle,
      );
}

/// Snapshot of native Android overlay & `BubbleCanvasActivity` state queried
/// during cold startup so process-death recovery restores the exact display state.
@immutable
class BubbleNativeOverlayState {
  final bool isServiceRunning;
  final bool isCanvasVisible;
  final bool isExpanding;
  final BubbleHostMode hostMode;
  final bool isSuppressedForMainApp;

  const BubbleNativeOverlayState({
    required this.isServiceRunning,
    required this.isCanvasVisible,
    required this.isExpanding,
    this.hostMode = BubbleHostMode.none,
    this.isSuppressedForMainApp = false,
  });

  factory BubbleNativeOverlayState.fromMap(Map<dynamic, dynamic> map) {
    return BubbleNativeOverlayState(
      isServiceRunning: (map['isServiceRunning'] as bool?) ?? false,
      isCanvasVisible: (map['isCanvasVisible'] as bool?) ?? false,
      isExpanding: (map['isExpanding'] as bool?) ?? false,
      hostMode: BubbleHostMode.fromWireName(map['hostMode'] as String?),
      isSuppressedForMainApp: (map['isSuppressedForMainApp'] as bool?) ?? false,
    );
  }
}

/// Battery optimization & OEM diagnostic metadata returned by Android.
@immutable
class BubbleBatteryInfo {
  final bool isIgnoringBatteryOptimizations;
  final String manufacturer;
  final int sdkInt;
  final bool openedSettings;

  const BubbleBatteryInfo({
    required this.isIgnoringBatteryOptimizations,
    required this.manufacturer,
    required this.sdkInt,
    required this.openedSettings,
  });

  const BubbleBatteryInfo.unsupported()
      : isIgnoringBatteryOptimizations = true,
        manufacturer = '',
        sdkInt = 0,
        openedSettings = false;

  factory BubbleBatteryInfo.fromMap(Map<dynamic, dynamic> map) {
    return BubbleBatteryInfo(
      isIgnoringBatteryOptimizations:
          (map['isIgnoringBatteryOptimizations'] as bool?) ?? true,
      manufacturer: (map['manufacturer'] as String?) ?? '',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      openedSettings: (map['openedSettings'] as bool?) ?? false,
    );
  }

  /// True on OEM ROMs (MIUI/HyperOS, ColorOS, FunTouchOS) that often require
  /// an extra background pop-up / autostart toggle for floating overlays.
  bool get hasStrictOemPopupRestrictions {
    final m = manufacturer.toLowerCase();
    return m.contains('xiaomi') ||
        m.contains('redmi') ||
        m.contains('poco') ||
        m.contains('oppo') ||
        m.contains('realme') ||
        m.contains('oneplus') ||
        m.contains('vivo');
  }
}

/// Screen coordinates of the tapped collapsed native head when expanding.
@immutable
class BubbleExpandRequest {
  final double headScreenX;
  final double headScreenY;

  const BubbleExpandRequest({
    required this.headScreenX,
    required this.headScreenY,
  });

  factory BubbleExpandRequest.fromMap(Map<dynamic, dynamic>? map) {
    return BubbleExpandRequest(
      headScreenX: (map?['headScreenX'] as num?)?.toDouble() ?? 0.0,
      headScreenY: (map?['headScreenY'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// Android `AudioManager` focus change events forwarded from `TtsAudioFocusManager`.
enum BubbleAudioFocusEvent {
  loss('loss'),
  lossTransient('lossTransient'),
  duck('duck'),
  gain('gain');

  final String wireName;
  const BubbleAudioFocusEvent(this.wireName);

  static BubbleAudioFocusEvent? fromWireName(String? value) {
    switch (value) {
      case 'loss':
        return BubbleAudioFocusEvent.loss;
      case 'lossTransient':
        return BubbleAudioFocusEvent.lossTransient;
      case 'duck':
        return BubbleAudioFocusEvent.duck;
      case 'gain':
        return BubbleAudioFocusEvent.gain;
      default:
        return null;
    }
  }
}

/// Active Android Flutter host surface reported by `FerrousEngineHost`.
enum BubbleHostMode {
  none('none'),
  main('main'),
  bubble('bubble');

  final String wireName;
  const BubbleHostMode(this.wireName);

  static BubbleHostMode fromWireName(String? value) {
    switch (value) {
      case 'main':
        return BubbleHostMode.main;
      case 'bubble':
        return BubbleHostMode.bubble;
      case 'none':
      default:
        return BubbleHostMode.none;
    }
  }
}

/// Notification quick actions controlling active TTS playback while collapsed.
enum BubbleNotificationTtsAction {
  toggle('toggle'),
  stop('stop');

  final String wireName;
  const BubbleNotificationTtsAction(this.wireName);

  static BubbleNotificationTtsAction? fromWireName(String? value) {
    switch (value) {
      case 'toggle':
        return BubbleNotificationTtsAction.toggle;
      case 'stop':
        return BubbleNotificationTtsAction.stop;
      default:
        return null;
    }
  }
}

/// Typed Dart wrapper over the `com.juansofly.ferrous/bubbles` [MethodChannel].
///
/// Handles both Dart -> Kotlin commands (permissions, overlay lifecycle, TTS
/// audio focus/notification updates) and Kotlin -> Dart callbacks (expand tap,
/// collapsed stack dismiss, Home-press `onUserLeaveHint`, audio focus changes,
/// thermal status changes, and notification TTS controls).
class BubblePlatformService {
  static const String channelName = 'com.juansofly.ferrous/bubbles';

  final MethodChannel _channel;
  final bool _isSupported;

  /// Fired when the user taps the collapsed native bubble head.
  /// Native Kotlin waits briefly for this callback before launching
  /// `BubbleCanvasActivity` so Dart can prepare `BubbleCanvasRoot`.
  FutureOr<void> Function(BubbleExpandRequest request)? onExpandRequested;

  /// Fired when the user drags the collapsed native bubble head onto the
  /// bottom `X` dismiss target.
  FutureOr<void> Function()? onCollapsedStackDismissed;

  /// Fired from `MainActivity.onUserLeaveHint()` on Home press or app switch.
  FutureOr<void> Function()? onUserLeaveHint;

  /// Fired when Android audio focus changes (`loss`, `lossTransient`, `duck`, `gain`).
  FutureOr<void> Function(BubbleAudioFocusEvent event)? onAudioFocusChanged;

  /// Fired on API 29+ when `PowerManager` thermal status changes (`0 = NONE`, `2 = MODERATE`).
  FutureOr<void> Function(int level)? onThermalStatusChanged;

  /// Fired when the user taps Play/Pause or Stop on the bubble notification.
  FutureOr<void> Function(BubbleNotificationTtsAction action)?
      onNotificationTtsAction;

  /// Fired when Android's active Flutter host surface transitions between
  /// `none`, `main`, and `bubble`.
  FutureOr<void> Function(BubbleHostMode mode)? onHostModeChanged;

  bool _handlerRegistered = false;

  BubblePlatformService({
    MethodChannel? channel,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _isSupported = _detectAndroidSupport() {
    if (_isSupported) {
      _registerMethodCallHandler();
    }
  }

  static bool _detectAndroidSupport() {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  bool get isSupported => _isSupported;

  void _registerMethodCallHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler(_handleIncomingCall);
  }

  Future<dynamic> _handleIncomingCall(MethodCall call) async {
    switch (call.method) {
      case 'onExpandRequested':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final handler = onExpandRequested;
        if (handler != null) {
          await handler(BubbleExpandRequest.fromMap(args));
        }
        return true;

      case 'onCollapsedStackDismissed':
        final handler = onCollapsedStackDismissed;
        if (handler != null) {
          await handler();
          return true;
        }
        throw MissingPluginException(
          'No Dart handler registered for onCollapsedStackDismissed',
        );

      case 'onUserLeaveHint':
        final handler = onUserLeaveHint;
        if (handler != null) {
          await handler();
        }
        return true;

      case 'onAudioFocusChanged':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final event = BubbleAudioFocusEvent.fromWireName(
          args?['event'] as String?,
        );
        final handler = onAudioFocusChanged;
        if (event != null && handler != null) {
          await handler(event);
        }
        return true;

      case 'onThermalStatusChanged':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final level = (args?['level'] as num?)?.toInt();
        final handler = onThermalStatusChanged;
        if (level != null && handler != null) {
          await handler(level);
        }
        return true;

      case 'onNotificationTtsAction':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final action = BubbleNotificationTtsAction.fromWireName(
          args?['action'] as String?,
        );
        final handler = onNotificationTtsAction;
        if (action != null && handler != null) {
          await handler(action);
        }
        return true;

      case 'onHostModeChanged':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final mode = BubbleHostMode.fromWireName(args?['mode'] as String?);
        final handler = onHostModeChanged;
        if (handler != null) {
          await handler(mode);
        }
        return true;

      default:
        throw MissingPluginException(
          'Unimplemented bubble callback: ${call.method}',
        );
    }
  }

  // --- Dart -> Kotlin API ---

  Future<bool> hasOverlayPermission() async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>('hasOverlayPermission')) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestOverlayPermission() async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>('requestOverlayPermission')) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> hasNotificationPermission() async {
    if (!_isSupported) return true;
    try {
      return (await _channel.invokeMethod<bool>('hasNotificationPermission')) ??
          true;
    } on PlatformException {
      return true;
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!_isSupported) return true;
    try {
      return (await _channel
              .invokeMethod<bool>('requestNotificationPermission')) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<BubbleBatteryInfo> openBatteryOptimizationInfo({
    bool openSettings = true,
  }) async {
    if (!_isSupported) return const BubbleBatteryInfo.unsupported();
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'openBatteryOptimizationInfo',
        <String, dynamic>{'openSettings': openSettings},
      );
      if (map == null) return const BubbleBatteryInfo.unsupported();
      return BubbleBatteryInfo.fromMap(map);
    } on PlatformException {
      return const BubbleBatteryInfo.unsupported();
    }
  }

  Future<bool> openAppDetailsSettings() async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>('openAppDetailsSettings')) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> enterBubbleSession(
    BubbleHeadPayload payload, {
    bool startExpanded = false,
  }) async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'enterBubbleSession',
            payload.toMap(startExpanded: startExpanded),
          )) ??
          false;
    } on PlatformException catch (e) {
      debugPrint('BubblePlatformService.enterBubbleSession failed: ${e.message}');
      return false;
    }
  }

  Future<bool> updateBubbleHead(BubbleHeadPayload payload) async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'updateBubbleHead',
            payload.toMap(),
          )) ??
          false;
    } on PlatformException catch (e) {
      debugPrint('BubblePlatformService.updateBubbleHead failed: ${e.message}');
      return false;
    }
  }

  Future<bool> collapseBubble() async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>('collapseBubble')) ?? false;
    } on PlatformException catch (e) {
      debugPrint('BubblePlatformService.collapseBubble failed: ${e.message}');
      return false;
    }
  }

  Future<bool> promoteToFullApp(
    String bookId, {
    bool keepRemainingBubbles = false,
  }) async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'promoteToFullApp',
            <String, dynamic>{
              'bookId': bookId,
              'keepRemainingBubbles': keepRemainingBubbles,
            },
          )) ??
          false;
    } on PlatformException catch (e) {
      debugPrint('BubblePlatformService.promoteToFullApp failed: ${e.message}');
      return false;
    }
  }

  Future<bool> closeAllBubblesAndExit({
    bool closeMainApp = false,
    bool preserveAudioFocus = false,
  }) async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'closeAllBubblesAndExit',
            <String, dynamic>{
              'closeMainApp': closeMainApp,
              'preserveAudioFocus': preserveAudioFocus,
            },
          )) ??
          false;
    } on PlatformException catch (e) {
      debugPrint(
        'BubblePlatformService.closeAllBubblesAndExit failed: ${e.message}',
      );
      return false;
    }
  }

  Future<bool> setTtsForegroundActive({
    required bool active,
    required String title,
    required bool isPlaying,
  }) async {
    if (!_isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'setTtsForegroundActive',
            <String, dynamic>{
              'active': active,
              'title': title,
              'isPlaying': isPlaying,
            },
          )) ??
          false;
    } on PlatformException catch (e) {
      debugPrint(
        'BubblePlatformService.setTtsForegroundActive failed: ${e.message}',
      );
      return false;
    }
  }

  Future<BubbleNativeOverlayState?> getNativeOverlayState() async {
    if (!_isSupported) return null;
    try {
      final map = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getNativeOverlayState');
      if (map == null) return null;
      return BubbleNativeOverlayState.fromMap(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  void dispose() {
    if (_handlerRegistered) {
      _channel.setMethodCallHandler(null);
      _handlerRegistered = false;
    }
    onExpandRequested = null;
    onCollapsedStackDismissed = null;
    onUserLeaveHint = null;
    onAudioFocusChanged = null;
    onThermalStatusChanged = null;
    onNotificationTtsAction = null;
    onHostModeChanged = null;
  }
}
