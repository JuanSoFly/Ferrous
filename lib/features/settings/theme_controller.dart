import 'package:hive_flutter/hive_flutter.dart';
import 'package:state_notifier/state_notifier.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class ThemeController extends StateNotifier<AppTheme> {
  static const String _boxName = 'settings';
  static const String _keyTheme = 'app_theme';

  void Function(AppTheme theme, {required bool isUserInitiated})? onThemeChanged;

  ThemeController({
    this.onThemeChanged,
  }) : super(AppTheme.ferrous) {
    _loadTheme();
  }

  /// Current active [AppTheme].
  AppTheme get currentTheme => state;

  Future<void> _loadTheme() async {
    final box = await Hive.openBox(_boxName);
    final themeName = box.get(_keyTheme) as String?;

    if (themeName != null) {
      try {
        state = AppTheme.values.byName(themeName);
      } catch (_) {
        state = AppTheme.ferrous; // Fallback
      }
    }
    onThemeChanged?.call(state, isUserInitiated: false);
  }

  Future<void> setTheme(AppTheme theme) async {
    state = theme;
    final box = await Hive.openBox(_boxName);
    await box.put(_keyTheme, theme.name);
    onThemeChanged?.call(theme, isUserInitiated: true);
  }

  /// Applies a restored [theme] from a backup without triggering user-initiated
  /// dimension/layout sync resets.
  Future<void> applyRestoredTheme(AppTheme theme) async {
    state = theme;
    final box = await Hive.openBox(_boxName);
    await box.put(_keyTheme, theme.name);
    onThemeChanged?.call(theme, isUserInitiated: false);
  }
}
