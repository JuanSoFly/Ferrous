import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// Persists optional Floating Reading Bubbles user preferences in the shared
/// Hive `'settings'` box.
///
/// All bubble entry points and background services stay completely dormant
/// while [bubbleModeEnabled] is `false` (the default).
class BubbleSettingsController extends ChangeNotifier {
  static const String settingsBoxName = 'settings';
  static const String keyBubbleModeEnabled = 'bubble_mode_enabled';
  static const String keyAutoMinimizeOnHome = 'bubble_auto_minimize_on_home';
  static const String keyAutoTuck = 'bubble_auto_tuck';
  static const String keyMaxCount = 'bubble_max_count';

  static const int defaultMaxCount = 5;
  static const int minMaxCount = 1;
  static const int maxAllowedCount = 8;

  Box<dynamic>? _box;
  bool _initialized = false;
  bool _bubbleModeEnabled = false;
  bool _autoMinimizeOnHome = false;
  bool _autoTuck = true;
  int _maxCount = defaultMaxCount;

  BubbleSettingsController({Box<dynamic>? box}) : _box = box {
    if (_box != null) {
      _readFromBox(_box!);
      _initialized = true;
    }
  }

  bool get isInitialized => _initialized;

  /// Master opt-in switch. Default `false`.
  bool get bubbleModeEnabled => _bubbleModeEnabled;

  /// Secondary sub-toggle: auto-minimize active full-screen reader on Home press.
  /// Default `false`.
  bool get autoMinimizeOnHome => _autoMinimizeOnHome;

  /// Whether auto-minimize on Home press is effectively active.
  bool get effectiveAutoMinimizeOnHome =>
      _bubbleModeEnabled && _autoMinimizeOnHome;

  /// Tuck collapsed floating head 25% into the snapped screen edge at 78%
  /// opacity after 5 seconds of inactivity. Default `true`.
  bool get autoTuck => _autoTuck;

  /// Soft cap on simultaneously open bubble books. Default `5`.
  int get maxCount => _maxCount;

  Future<void> init() async {
    if (_initialized && _box != null && _box!.isOpen) return;
    try {
      _box = await Hive.openBox(
        settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      _readFromBox(_box!);
    } catch (e) {
      debugPrint('BubbleSettingsController.init failed: $e');
    } finally {
      _initialized = true;
      notifyListeners();
    }
  }

  void _readFromBox(Box<dynamic> box) {
    final rawEnabled = box.get(keyBubbleModeEnabled);
    if (rawEnabled is bool) {
      _bubbleModeEnabled = rawEnabled;
    }

    final rawAutoMinimize = box.get(keyAutoMinimizeOnHome);
    if (rawAutoMinimize is bool) {
      _autoMinimizeOnHome = rawAutoMinimize;
    }

    final rawAutoTuck = box.get(keyAutoTuck);
    if (rawAutoTuck is bool) {
      _autoTuck = rawAutoTuck;
    }

    final rawMaxCount = box.get(keyMaxCount);
    if (rawMaxCount is int) {
      _maxCount = rawMaxCount.clamp(minMaxCount, maxAllowedCount);
    } else {
      _maxCount = defaultMaxCount;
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
      debugPrint('BubbleSettingsController._ensureBox failed: $e');
      return null;
    }
  }

  Future<void> setBubbleModeEnabled(bool enabled) async {
    if (_bubbleModeEnabled == enabled) return;
    _bubbleModeEnabled = enabled;
    notifyListeners();
    final box = await _ensureBox();
    try {
      await box?.put(keyBubbleModeEnabled, enabled);
    } catch (e) {
      debugPrint('Failed to persist $keyBubbleModeEnabled: $e');
    }
  }

  Future<void> setAutoMinimizeOnHome(bool enabled) async {
    if (_autoMinimizeOnHome == enabled) return;
    _autoMinimizeOnHome = enabled;
    notifyListeners();
    final box = await _ensureBox();
    try {
      await box?.put(keyAutoMinimizeOnHome, enabled);
    } catch (e) {
      debugPrint('Failed to persist $keyAutoMinimizeOnHome: $e');
    }
  }

  Future<void> setAutoTuck(bool enabled) async {
    if (_autoTuck == enabled) return;
    _autoTuck = enabled;
    notifyListeners();
    final box = await _ensureBox();
    try {
      await box?.put(keyAutoTuck, enabled);
    } catch (e) {
      debugPrint('Failed to persist $keyAutoTuck: $e');
    }
  }

  Future<void> setMaxCount(int count) async {
    final clamped = count.clamp(minMaxCount, maxAllowedCount);
    if (_maxCount == clamped) return;
    _maxCount = clamped;
    notifyListeners();
    final box = await _ensureBox();
    try {
      await box?.put(keyMaxCount, clamped);
    } catch (e) {
      debugPrint('Failed to persist $keyMaxCount: $e');
    }
  }

  /// Applies restored bubble settings in one batch, clamping [maxCount] and
  /// persisting to Hive before notifying listeners.
  Future<void> applyRestoredSettings({
    bool? bubbleModeEnabled,
    bool? autoMinimizeOnHome,
    bool? autoTuck,
    int? maxCount,
  }) async {
    if (bubbleModeEnabled != null) {
      _bubbleModeEnabled = bubbleModeEnabled;
    }
    if (autoMinimizeOnHome != null) {
      _autoMinimizeOnHome = autoMinimizeOnHome;
    }
    if (autoTuck != null) {
      _autoTuck = autoTuck;
    }
    if (maxCount != null) {
      _maxCount = maxCount.clamp(minMaxCount, maxAllowedCount);
    }

    final box = await _ensureBox();
    try {
      if (bubbleModeEnabled != null) {
        await box?.put(keyBubbleModeEnabled, _bubbleModeEnabled);
      }
      if (autoMinimizeOnHome != null) {
        await box?.put(keyAutoMinimizeOnHome, _autoMinimizeOnHome);
      }
      if (autoTuck != null) {
        await box?.put(keyAutoTuck, _autoTuck);
      }
      if (maxCount != null) {
        await box?.put(keyMaxCount, _maxCount);
      }
    } catch (e) {
      debugPrint('Failed to persist restored bubble settings: $e');
    }
    notifyListeners();
  }
}
