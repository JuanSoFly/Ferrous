import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/services/annotation_reminder_platform_service.dart';

/// Persists Daily Annotation Reminder preferences in the shared Hive `'settings'`
/// box, keeps Android's offline annotation snapshot in sync with
/// [AnnotationRepository] and [BookRepository], tracks daily smart-skip visits,
/// and forwards notification-tap deep-link requests.
class AnnotationReminderController extends ChangeNotifier {
  static const String settingsBoxName = 'settings';
  static const String keyEnabled = 'annotation_reminder_enabled';
  static const String keyHour = 'annotation_reminder_hour';
  static const String keyMinute = 'annotation_reminder_minute';
  static const String keySkipIfViewedToday =
      'annotation_reminder_skip_if_viewed_today';
  static const String keyLastViewedDate =
      'annotation_reminder_last_viewed_date';

  static const int defaultHour = 9;
  static const int defaultMinute = 0;

  final AnnotationRepository _annotationRepository;
  final BookRepository _bookRepository;
  final AnnotationReminderPlatformService _platform;
  final DateTime Function() _clock;
  final Duration _debounceDuration;

  Box<dynamic>? _box;
  bool _initialized = false;
  bool _listenersAttached = false;
  bool _disposed = false;

  bool _enabled = false;
  int _hour = defaultHour;
  int _minute = defaultMinute;
  bool _skipIfViewedToday = true;
  String? _lastViewedDate;

  int _eligibleAnnotationCount = 0;
  int _eligibleBookCount = 0;
  String? _lastSyncedSignature;
  Timer? _debounceTimer;

  /// Invoked when the user taps a daily annotation notification (cold or warm).
  FutureOr<void> Function(AnnotationLaunchRequest request)?
      onOpenAnnotationRequested;

  AnnotationReminderController({
    required AnnotationRepository annotationRepository,
    required BookRepository bookRepository,
    required AnnotationReminderPlatformService platform,
    Box<dynamic>? box,
    DateTime Function()? clock,
    Duration debounceDuration = const Duration(milliseconds: 250),
  })  : _annotationRepository = annotationRepository,
        _bookRepository = bookRepository,
        _platform = platform,
        _box = box,
        _clock = clock ?? DateTime.now,
        _debounceDuration = debounceDuration {
    if (_box != null) {
      _readFromBox(_box!);
    }
  }

  AnnotationReminderPlatformService get platform => _platform;
  bool get isInitialized => _initialized;
  bool get enabled => _enabled;
  int get hour => _hour;
  int get minute => _minute;
  TimeOfDay get reminderTime => TimeOfDay(hour: _hour, minute: _minute);
  bool get skipIfViewedToday => _skipIfViewedToday;
  String? get lastViewedDate => _lastViewedDate;
  int get eligibleAnnotationCount => _eligibleAnnotationCount;
  int get eligibleBookCount => _eligibleBookCount;

  static String formatDateKey(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  Future<void> init() async {
    if (_disposed) return;

    if (_box == null || !_box!.isOpen) {
      try {
        _box = await Hive.openBox(
          settingsBoxName,
          compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
        );
      } catch (e) {
        debugPrint('AnnotationReminderController.init failed opening box: $e');
      }
    }

    if (_box != null && _box!.isOpen) {
      _readFromBox(_box!);
    }

    if (!_listenersAttached) {
      _listenersAttached = true;
      _annotationRepository.addListener(_handleRepositoryChanged);
      _bookRepository.addListener(_handleRepositoryChanged);
    }

    _platform.onOpenAnnotation = _handleIncomingOpenAnnotation;

    _initialized = true;
    await syncNow(force: true);
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _readFromBox(Box<dynamic> box) {
    final rawEnabled = box.get(keyEnabled);
    if (rawEnabled is bool) {
      _enabled = rawEnabled;
    }

    final rawHour = box.get(keyHour);
    if (rawHour is int) {
      _hour = rawHour.clamp(0, 23);
    } else {
      _hour = defaultHour;
    }

    final rawMinute = box.get(keyMinute);
    if (rawMinute is int) {
      _minute = rawMinute.clamp(0, 59);
    } else {
      _minute = defaultMinute;
    }

    final rawSkip = box.get(keySkipIfViewedToday);
    if (rawSkip is bool) {
      _skipIfViewedToday = rawSkip;
    }

    final rawLastViewed = box.get(keyLastViewedDate);
    if (rawLastViewed is String && rawLastViewed.trim().isNotEmpty) {
      _lastViewedDate = rawLastViewed.trim();
    }
  }

  Future<Box<dynamic>?> _ensureBox() async {
    if (_box != null && _box!.isOpen) return _box;
    try {
      _box = await Hive.openBox(
        settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      return _box;
    } catch (e) {
      debugPrint('AnnotationReminderController._ensureBox failed: $e');
      return null;
    }
  }

  Future<void> setEnabled(bool value) async {
    if (_disposed) return;
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();

    final box = await _ensureBox();
    try {
      await box?.put(keyEnabled, value);
    } catch (e) {
      debugPrint('Failed to persist $keyEnabled: $e');
    }

    await syncNow();
  }

  Future<void> setReminderTime(int hour, int minute) async {
    if (_disposed) return;
    final clampedHour = hour.clamp(0, 23);
    final clampedMinute = minute.clamp(0, 59);
    if (_hour == clampedHour && _minute == clampedMinute) return;

    _hour = clampedHour;
    _minute = clampedMinute;
    notifyListeners();

    final box = await _ensureBox();
    try {
      await box?.put(keyHour, clampedHour);
      await box?.put(keyMinute, clampedMinute);
    } catch (e) {
      debugPrint('Failed to persist reminder time: $e');
    }

    await syncNow();
  }

  Future<void> setReminderTimeOfDay(TimeOfDay time) {
    return setReminderTime(time.hour, time.minute);
  }

  Future<void> setSkipIfViewedToday(bool value) async {
    if (_disposed) return;
    if (_skipIfViewedToday == value) return;
    _skipIfViewedToday = value;
    notifyListeners();

    final box = await _ensureBox();
    try {
      await box?.put(keySkipIfViewedToday, value);
    } catch (e) {
      debugPrint('Failed to persist $keySkipIfViewedToday: $e');
    }

    await syncNow();
  }

  /// Applies restored reminder settings from a backup in one batch and forces
  /// a fresh native snapshot/alarm sync.
  Future<void> applyRestoredSettings({
    bool? enabled,
    int? hour,
    int? minute,
    bool? skipIfViewedToday,
  }) async {
    if (_disposed) return;
    if (enabled != null) {
      _enabled = enabled;
    }
    if (hour != null) {
      _hour = hour.clamp(0, 23);
    }
    if (minute != null) {
      _minute = minute.clamp(0, 59);
    }
    if (skipIfViewedToday != null) {
      _skipIfViewedToday = skipIfViewedToday;
    }

    final box = await _ensureBox();
    try {
      if (enabled != null) {
        await box?.put(keyEnabled, _enabled);
      }
      if (hour != null) {
        await box?.put(keyHour, _hour);
      }
      if (minute != null) {
        await box?.put(keyMinute, _minute);
      }
      if (skipIfViewedToday != null) {
        await box?.put(keySkipIfViewedToday, _skipIfViewedToday);
      }
    } catch (e) {
      debugPrint('Failed to persist restored annotation reminder settings: $e');
    }

    await syncNow(force: true);
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Records that the user opened or resumed onto the Annotations tab today
  /// (local calendar day) so smart-skip can bypass today's reminder without
  /// rewriting the full annotation snapshot.
  Future<void> markAnnotationsViewedToday() async {
    if (_disposed) return;
    final dateKey = formatDateKey(_clock());
    if (_lastViewedDate == dateKey) return;

    _lastViewedDate = dateKey;
    final snapshot = _buildEligibleSnapshot();
    _lastSyncedSignature = _computeSignature(snapshot.entries);

    final box = await _ensureBox();
    try {
      await box?.put(keyLastViewedDate, dateKey);
    } catch (e) {
      debugPrint('Failed to persist $keyLastViewedDate: $e');
    }

    await _platform.recordAnnotationsViewedToday(dateKey);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<AnnotationTestNotificationResult> sendTestNotification() async {
    if (_disposed) {
      return const AnnotationTestNotificationResult(
        sent: false,
        reason: 'disposed',
      );
    }
    // Flush any pending debounced snapshot update so native has the latest list.
    if (_debounceTimer != null) {
      await syncNow();
    }
    return _platform.sendTestNotification();
  }

  Future<void> consumePendingLaunchIfAny() async {
    if (_disposed) return;
    final request = await _platform.consumePendingAnnotationLaunch();
    if (_disposed || request == null) return;
    await _handleIncomingOpenAnnotation(request);
  }

  Future<void> _handleIncomingOpenAnnotation(
    AnnotationLaunchRequest request,
  ) async {
    if (_disposed) return;
    final handler = onOpenAnnotationRequested;
    if (handler != null) {
      await handler(request);
    }
  }

  void _handleRepositoryChanged() {
    if (_disposed) return;
    final snapshot = _buildEligibleSnapshot();
    final countsChanged = snapshot.entries.length != _eligibleAnnotationCount ||
        snapshot.bookCount != _eligibleBookCount;
    final signature = _computeSignature(snapshot.entries);

    if (!countsChanged && signature == _lastSyncedSignature) {
      // Unrelated BookRepository update (e.g., reading progress or cover gen).
      return;
    }

    _eligibleAnnotationCount = snapshot.entries.length;
    _eligibleBookCount = snapshot.bookCount;
    notifyListeners();

    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDuration, () {
      _debounceTimer = null;
      if (!_disposed) {
        unawaited(syncNow());
      }
    });
  }

  /// Immediately rebuilds the non-orphaned annotation snapshot and syncs state
  /// to native Android when changed (or when [force] is `true`).
  Future<void> syncNow({bool force = false}) async {
    if (_disposed) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    final snapshot = _buildEligibleSnapshot();
    final countsChanged = snapshot.entries.length != _eligibleAnnotationCount ||
        snapshot.bookCount != _eligibleBookCount;
    _eligibleAnnotationCount = snapshot.entries.length;
    _eligibleBookCount = snapshot.bookCount;

    final signature = _computeSignature(snapshot.entries);
    if (!force && signature == _lastSyncedSignature) {
      if (countsChanged && !_disposed) {
        notifyListeners();
      }
      return;
    }

    _lastSyncedSignature = signature;
    if (countsChanged && !_disposed) {
      notifyListeners();
    }

    await _platform.syncState(
      enabled: _enabled,
      hour: _hour,
      minute: _minute,
      skipIfViewedToday: _skipIfViewedToday,
      lastViewedDate: _lastViewedDate,
      annotations: snapshot.entries,
    );
  }

  ({List<AnnotationReminderSnapshotEntry> entries, int bookCount})
      _buildEligibleSnapshot() {
    final annotations = _annotationRepository.getAllAnnotations();
    final entries = <AnnotationReminderSnapshotEntry>[];
    final bookIds = <String>{};

    for (final annotation in annotations) {
      final book = _bookRepository.getBook(annotation.bookId);
      if (book == null) continue;
      if (annotation.selectedText.trim().isEmpty) continue;

      final trimmedNote = annotation.note?.trim();
      entries.add(
        AnnotationReminderSnapshotEntry(
          id: annotation.id,
          bookId: annotation.bookId,
          bookTitle: book.title,
          bookAuthor: book.author,
          selectedText: annotation.selectedText,
          note: (trimmedNote == null || trimmedNote.isEmpty)
              ? null
              : trimmedNote,
          chapterIndex: annotation.chapterIndex,
        ),
      );
      bookIds.add(book.id);
    }

    entries.sort((a, b) => a.id.compareTo(b.id));
    return (entries: entries, bookCount: bookIds.length);
  }

  String _computeSignature(List<AnnotationReminderSnapshotEntry> entries) {
    final buffer = StringBuffer()
      ..write(_enabled ? '1' : '0')
      ..write('|')
      ..write(_hour)
      ..write(':')
      ..write(_minute)
      ..write('|')
      ..write(_skipIfViewedToday ? '1' : '0')
      ..write('|')
      ..write(_lastViewedDate ?? '')
      ..write('|')
      ..write(entries.length);

    for (final e in entries) {
      buffer
        ..write('\u001E')
        ..write(e.id.length)
        ..write(':')
        ..write(e.id)
        ..write('|')
        ..write(e.bookId.length)
        ..write(':')
        ..write(e.bookId)
        ..write('|')
        ..write(e.bookTitle.length)
        ..write(':')
        ..write(e.bookTitle)
        ..write('|')
        ..write(e.bookAuthor.length)
        ..write(':')
        ..write(e.bookAuthor)
        ..write('|')
        ..write(e.selectedText.length)
        ..write(':')
        ..write(e.selectedText)
        ..write('|')
        ..write(e.note == null ? -1 : e.note!.length)
        ..write(':')
        ..write(e.note ?? '')
        ..write('|')
        ..write(e.chapterIndex);
    }
    return buffer.toString();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (_listenersAttached) {
      _annotationRepository.removeListener(_handleRepositoryChanged);
      _bookRepository.removeListener(_handleRepositoryChanged);
      _listenersAttached = false;
    }
    if (_platform.onOpenAnnotation == _handleIncomingOpenAnnotation) {
      _platform.onOpenAnnotation = null;
    }
    onOpenAnnotationRequested = null;
    super.dispose();
  }
}
