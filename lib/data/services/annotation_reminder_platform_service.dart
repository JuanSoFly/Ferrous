import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Current Android notification permission and channel state for daily
/// annotation reminders.
@immutable
class AnnotationNotificationStatus {
  final bool permissionGranted;
  final bool notificationsEnabled;
  final bool channelEnabled;
  final int sdkInt;
  final bool canRequestPermission;

  const AnnotationNotificationStatus({
    required this.permissionGranted,
    required this.notificationsEnabled,
    required this.channelEnabled,
    required this.sdkInt,
    required this.canRequestPermission,
  });

  const AnnotationNotificationStatus.unsupported()
      : permissionGranted = false,
        notificationsEnabled = false,
        channelEnabled = false,
        sdkInt = 0,
        canRequestPermission = false;

  factory AnnotationNotificationStatus.fromMap(Map<dynamic, dynamic> map) {
    return AnnotationNotificationStatus(
      permissionGranted: (map['permissionGranted'] as bool?) ?? false,
      notificationsEnabled: (map['notificationsEnabled'] as bool?) ?? false,
      channelEnabled: (map['channelEnabled'] as bool?) ?? true,
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      canRequestPermission: (map['canRequestPermission'] as bool?) ?? false,
    );
  }

  /// True when Ferrous can post daily annotation reminders right now.
  bool get isFullyAllowed =>
      permissionGranted && notificationsEnabled && channelEnabled;
}

/// Compact annotation record synced to Android's app-private JSON snapshot
/// so daily alarms can format full-text `BigTextStyle` reminders without
/// booting a background Flutter isolate.
@immutable
class AnnotationReminderSnapshotEntry {
  final String id;
  final String bookId;
  final String bookTitle;
  final String bookAuthor;
  final String selectedText;
  final String? note;
  final int chapterIndex;

  const AnnotationReminderSnapshotEntry({
    required this.id,
    required this.bookId,
    required this.bookTitle,
    required this.bookAuthor,
    required this.selectedText,
    this.note,
    required this.chapterIndex,
  });

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'id': id,
      'bookId': bookId,
      'bookTitle': bookTitle,
      'bookAuthor': bookAuthor,
      'selectedText': selectedText,
      'note': note,
      'chapterIndex': chapterIndex,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AnnotationReminderSnapshotEntry &&
        other.id == id &&
        other.bookId == bookId &&
        other.bookTitle == bookTitle &&
        other.bookAuthor == bookAuthor &&
        other.selectedText == selectedText &&
        other.note == note &&
        other.chapterIndex == chapterIndex;
  }

  @override
  int get hashCode => Object.hash(
        id,
        bookId,
        bookTitle,
        bookAuthor,
        selectedText,
        note,
        chapterIndex,
      );
}

/// Deep-link target delivered when the user taps an "Annotation of the Day"
/// notification.
@immutable
class AnnotationLaunchRequest {
  final String annotationId;
  final String? bookId;

  const AnnotationLaunchRequest({
    required this.annotationId,
    this.bookId,
  });

  static AnnotationLaunchRequest? fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return null;
    final annotationId = (map['annotationId'] as String?)?.trim();
    if (annotationId == null || annotationId.isEmpty) return null;
    final bookId = (map['bookId'] as String?)?.trim();
    return AnnotationLaunchRequest(
      annotationId: annotationId,
      bookId: (bookId == null || bookId.isEmpty) ? null : bookId,
    );
  }
}

/// Outcome of an explicit "Send Test Notification" request.
@immutable
class AnnotationTestNotificationResult {
  final bool sent;
  final String? reason;

  const AnnotationTestNotificationResult({
    required this.sent,
    this.reason,
  });

  factory AnnotationTestNotificationResult.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) {
      return const AnnotationTestNotificationResult(
        sent: false,
        reason: 'unsupported',
      );
    }
    return AnnotationTestNotificationResult(
      sent: (map['sent'] as bool?) ?? false,
      reason: map['reason'] as String?,
    );
  }
}

/// Typed Dart wrapper over the `com.juansofly.ferrous/annotation_reminders`
/// [MethodChannel]. Safely no-ops on non-Android platforms and in unit tests.
class AnnotationReminderPlatformService {
  static const String channelName =
      'com.juansofly.ferrous/annotation_reminders';

  final MethodChannel _channel;
  final bool _isSupported;

  /// Fired when Android routes a warm-start notification tap to Dart.
  FutureOr<void> Function(AnnotationLaunchRequest request)? onOpenAnnotation;

  bool _handlerRegistered = false;

  AnnotationReminderPlatformService({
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
      case 'onOpenAnnotation':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final request = AnnotationLaunchRequest.fromMap(args);
        final handler = onOpenAnnotation;
        if (request != null && handler != null) {
          await handler(request);
        }
        return true;

      default:
        throw MissingPluginException(
          'Unimplemented annotation reminder callback: ${call.method}',
        );
    }
  }

  Future<AnnotationNotificationStatus> getNotificationStatus() async {
    if (!isSupported) return const AnnotationNotificationStatus.unsupported();
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getNotificationStatus',
      );
      if (map == null) {
        return const AnnotationNotificationStatus.unsupported();
      }
      return AnnotationNotificationStatus.fromMap(map);
    } on MissingPluginException {
      return const AnnotationNotificationStatus.unsupported();
    } on PlatformException {
      return const AnnotationNotificationStatus.unsupported();
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'requestNotificationPermission',
          )) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openNotificationSettings() async {
    if (!isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'openNotificationSettings',
          )) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> syncState({
    required bool enabled,
    required int hour,
    required int minute,
    required bool skipIfViewedToday,
    required String? lastViewedDate,
    required List<AnnotationReminderSnapshotEntry> annotations,
  }) async {
    if (!isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'syncState',
            <String, dynamic>{
              'enabled': enabled,
              'hour': hour,
              'minute': minute,
              'skipIfViewedToday': skipIfViewedToday,
              'lastViewedDate': lastViewedDate,
              'annotations': annotations.map((e) => e.toMap()).toList(),
            },
          )) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('AnnotationReminderPlatformService.syncState failed: ${e.message}');
      return false;
    }
  }

  Future<bool> recordAnnotationsViewedToday(String dateKey) async {
    if (!isSupported) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'recordAnnotationsViewedToday',
            <String, dynamic>{'dateKey': dateKey},
          )) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint(
        'AnnotationReminderPlatformService.recordAnnotationsViewedToday failed: ${e.message}',
      );
      return false;
    }
  }

  Future<AnnotationTestNotificationResult> sendTestNotification() async {
    if (!isSupported) {
      return const AnnotationTestNotificationResult(
        sent: false,
        reason: 'unsupported',
      );
    }
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'sendTestNotification',
      );
      return AnnotationTestNotificationResult.fromMap(map);
    } on MissingPluginException {
      return const AnnotationTestNotificationResult(
        sent: false,
        reason: 'unsupported',
      );
    } on PlatformException catch (e) {
      return AnnotationTestNotificationResult(
        sent: false,
        reason: e.message ?? 'error',
      );
    }
  }

  Future<AnnotationLaunchRequest?> consumePendingAnnotationLaunch() async {
    if (!isSupported) return null;
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'consumePendingAnnotationLaunch',
      );
      return AnnotationLaunchRequest.fromMap(map);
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
    onOpenAnnotation = null;
  }
}
