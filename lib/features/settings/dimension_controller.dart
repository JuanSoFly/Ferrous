import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:state_notifier/state_notifier.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// State snapshot for Ferrous App Dimension.
class DimensionState {
  final AppDimension dimension;
  final bool autoSyncWithTheme;
  /// Monotonic counter incremented only on user-initiated theme switches while
  /// [autoSyncWithTheme] is enabled so Library resets to [BookViewMode.themeDefault]
  /// without overriding saved view modes on cold startup.
  final int themeLayoutSyncRevision;

  const DimensionState({
    this.dimension = AppDimension.modernist,
    this.autoSyncWithTheme = true,
    this.themeLayoutSyncRevision = 0,
  });

  DimensionConfig get config => DimensionConfig.forDimension(dimension);

  DimensionState copyWith({
    AppDimension? dimension,
    bool? autoSyncWithTheme,
    int? themeLayoutSyncRevision,
  }) {
    return DimensionState(
      dimension: dimension ?? this.dimension,
      autoSyncWithTheme: autoSyncWithTheme ?? this.autoSyncWithTheme,
      themeLayoutSyncRevision:
          themeLayoutSyncRevision ?? this.themeLayoutSyncRevision,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DimensionState &&
          runtimeType == other.runtimeType &&
          dimension == other.dimension &&
          autoSyncWithTheme == other.autoSyncWithTheme &&
          themeLayoutSyncRevision == other.themeLayoutSyncRevision;

  @override
  int get hashCode => Object.hash(
        dimension,
        autoSyncWithTheme,
        themeLayoutSyncRevision,
      );
}

/// Controller managing active App Dimension and Theme Coupling.
class DimensionController extends StateNotifier<DimensionState> {
  static const String _boxName = 'settings';
  static const String _keyDimension = 'app_dimension';
  static const String _keyAutoSync = 'sync_dimension_with_theme';

  DimensionController() : super(const DimensionState()) {
    _loadDimension();
  }

  /// Current active [DimensionState].
  DimensionState get currentState => state;

  Future<void> _loadDimension() async {
    try {
      final box = await Hive.openBox(
        _boxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      final dimensionName = box.get(_keyDimension) as String?;
      final autoSync = box.get(_keyAutoSync, defaultValue: true) as bool;

      AppDimension loadedDimension = AppDimension.modernist;
      if (dimensionName != null) {
        try {
          loadedDimension = AppDimension.values.byName(dimensionName);
        } catch (_) {
          loadedDimension = AppDimension.modernist;
        }
      }

      state = DimensionState(
        dimension: loadedDimension,
        autoSyncWithTheme: autoSync,
      );
    } catch (e) {
      debugPrint('Error loading dimension settings: $e');
    }
  }

  Future<void> setDimension(AppDimension dimension) async {
    state = state.copyWith(dimension: dimension);
    try {
      final box = await Hive.openBox(
        _boxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await box.put(_keyDimension, dimension.name);
    } catch (e) {
      debugPrint('Error persisting dimension: $e');
    }
  }

  Future<void> setAutoSync(bool enabled) async {
    state = state.copyWith(autoSyncWithTheme: enabled);
    try {
      final box = await Hive.openBox(
        _boxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await box.put(_keyAutoSync, enabled);
    } catch (e) {
      debugPrint('Error persisting auto-sync: $e');
    }
  }

  /// Applies restored dimension and auto-sync preferences from a backup without
  /// bumping [DimensionState.themeLayoutSyncRevision].
  Future<void> applyRestoredState({
    required AppDimension dimension,
    required bool autoSyncWithTheme,
  }) async {
    state = state.copyWith(
      dimension: dimension,
      autoSyncWithTheme: autoSyncWithTheme,
    );
    try {
      final box = await Hive.openBox(
        _boxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await box.put(_keyDimension, dimension.name);
      await box.put(_keyAutoSync, autoSyncWithTheme);
    } catch (e) {
      debugPrint('Error persisting restored dimension state: $e');
    }
  }

  /// Called by ThemeController whenever the color theme loads or changes.
  /// When [isUserInitiated] is true and [DimensionState.autoSyncWithTheme] is
  /// enabled, also bumps [DimensionState.themeLayoutSyncRevision] so the
  /// Library switches its view mode to `BookViewMode.themeDefault`.
  Future<void> onThemeChanged(
    AppTheme theme, {
    bool isUserInitiated = false,
  }) async {
    if (!state.autoSyncWithTheme) return;
    final targetDimension = DimensionConfig.dimensionForTheme(theme);
    final nextRevision = isUserInitiated
        ? state.themeLayoutSyncRevision + 1
        : state.themeLayoutSyncRevision;
    final dimensionChanged = targetDimension != state.dimension;

    if (dimensionChanged || isUserInitiated) {
      state = state.copyWith(
        dimension: targetDimension,
        themeLayoutSyncRevision: nextRevision,
      );
    }
    if (dimensionChanged) {
      try {
        final box = await Hive.openBox(
          _boxName,
          compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
        );
        await box.put(_keyDimension, targetDimension.name);
      } catch (e) {
        debugPrint('Error persisting dimension: $e');
      }
    }
  }
}
