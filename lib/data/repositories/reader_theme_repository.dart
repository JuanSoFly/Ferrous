import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';

class ReaderThemeRepository extends ChangeNotifier {
  static const String _boxName = 'reader_theme';
  static const String _key = 'config';
  static const String _keyHighlightStyle = 'tts_highlight_style';
  static const String _keyHighlightMode = 'tts_highlight_mode';
  static const String _keyTtsSpeechRate = 'tts_speech_rate';
  static const double defaultTtsSpeechRate = 0.8;
  static const double minTtsSpeechRate = 0.5;
  static const double maxTtsSpeechRate = 2.0;

  Box<ReaderThemeConfig>? _box;
  ReaderThemeConfig _config = const ReaderThemeConfig();
  TtsHighlightStyle _highlightStyle = TtsHighlightStyle.softPill;
  TtsHighlightMode _highlightMode = TtsHighlightMode.word;
  double _ttsSpeechRate = defaultTtsSpeechRate;
  bool _initialized = false;
  Timer? _debounceSaveTimer;

  ReaderThemeConfig get config => _config;
  TtsHighlightStyle get highlightStyle => _highlightStyle;
  TtsHighlightMode get highlightMode => _highlightMode;
  double get ttsSpeechRate => _ttsSpeechRate;
  bool get isInitialized => _initialized;

  Future<void> init() async {
    try {
      _box = await Hive.openBox<ReaderThemeConfig>(
        _boxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
    } catch (e) {
      debugPrint('Error opening ReaderThemeConfig box: $e. Deleting and recreating box.');
      try {
        await Hive.deleteBoxFromDisk(_boxName);
        _box = await Hive.openBox<ReaderThemeConfig>(
          _boxName,
          compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
        );
      } catch (e2) {
        debugPrint('Failed to recover box: $e2. Operating without persistence.');
        _initialized = false;
        notifyListeners();
        return;
      }
    }
    
    // Ensure we handle potential type mismatches or incomplete data
    try {
      _config = _box!.get(_key, defaultValue: const ReaderThemeConfig())!;
      if (_config.fontSize < 12.0 || _config.fontSize > 100.0) {
        _config = _config.copyWith(fontSize: _config.fontSize.clamp(12.0, 100.0));
        _box?.put(_key, _config).catchError((_) {});
      }
    } catch (e) {
      debugPrint('Error reading config: $e. Using default.');
      _config = const ReaderThemeConfig();
      // Overwrite the corrupted/incompatible entry
      try {
        await _box!.put(_key, _config);
      } catch (_) {}
    }
    
    Box? settingsBox;
    try {
      settingsBox = await Hive.openBox(
        'settings',
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
    } catch (e) {
      debugPrint('Error opening settings box: $e. Using defaults.');
    }

    try {
      final styleString = settingsBox?.get(_keyHighlightStyle) as String?;
      if (styleString != null) {
        _highlightStyle = TtsHighlightStyle.values.byName(styleString);
      }
    } catch (e) {
      debugPrint('Error reading tts highlight style: $e. Using default.');
      _highlightStyle = TtsHighlightStyle.softPill;
    }

    try {
      final modeString = settingsBox?.get(_keyHighlightMode) as String?;
      if (modeString != null) {
        _highlightMode = TtsHighlightMode.values.byName(modeString);
      }
    } catch (e) {
      debugPrint('Error reading tts highlight mode: $e. Using default.');
      _highlightMode = TtsHighlightMode.word;
    }

    try {
      final rawRate = settingsBox?.get(_keyTtsSpeechRate);
      if (rawRate is num) {
        final rateDouble = rawRate.toDouble();
        if (rateDouble.isFinite) {
          final clamped = rateDouble.clamp(minTtsSpeechRate, maxTtsSpeechRate);
          _ttsSpeechRate = (clamped * 10).round() / 10.0;
        } else {
          _ttsSpeechRate = defaultTtsSpeechRate;
        }
      }
    } catch (e) {
      debugPrint('Error reading tts speech rate: $e. Using default.');
      _ttsSpeechRate = defaultTtsSpeechRate;
    }
    
    _initialized = true;
    notifyListeners();
  }

  Future<void> setTtsHighlightStyle(TtsHighlightStyle style) async {
    _highlightStyle = style;
    notifyListeners();
    try {
      final settingsBox = await Hive.openBox(
        'settings',
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await settingsBox.put(_keyHighlightStyle, style.name);
    } catch (e) {
      debugPrint('Failed to persist tts highlight style: $e');
    }
  }

  Future<void> setTtsHighlightMode(TtsHighlightMode mode) async {
    _highlightMode = mode;
    notifyListeners();
    try {
      final settingsBox = await Hive.openBox(
        'settings',
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await settingsBox.put(_keyHighlightMode, mode.name);
    } catch (e) {
      debugPrint('Failed to persist tts highlight mode: $e');
    }
  }

  Future<void> setTtsSpeechRate(double rate) async {
    if (!rate.isFinite) return;
    final sanitized =
        ((rate.clamp(minTtsSpeechRate, maxTtsSpeechRate)) * 10).round() / 10.0;
    if ((_ttsSpeechRate - sanitized).abs() < 0.0001) return;
    _ttsSpeechRate = sanitized;
    notifyListeners();
    try {
      final settingsBox = await Hive.openBox(
        'settings',
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await settingsBox.put(_keyTtsSpeechRate, sanitized);
    } catch (e) {
      debugPrint('Failed to persist tts speech rate: $e');
    }
  }

  Future<void> updateConfig(ReaderThemeConfig newConfig) async {
    final clampedFontSize = newConfig.fontSize.clamp(12.0, 100.0);
    final sanitized = newConfig.fontSize != clampedFontSize
        ? newConfig.copyWith(fontSize: clampedFontSize)
        : newConfig;
    _config = sanitized;
    notifyListeners();
    
    // Debounce disk writes (~300ms) so rapid updates never block the UI thread
    _debounceSaveTimer?.cancel();
    _debounceSaveTimer = Timer(const Duration(milliseconds: 300), () {
      _persistConfig();
    });
  }

  void _persistConfig() {
    if (_box != null) {
      try {
        _box!.put(_key, _config).catchError((e) {
          debugPrint('Failed to persist config: $e');
        });
      } catch (e) {
        debugPrint('Failed to persist config: $e');
      }
    }
  }

  /// Immediately commits any pending debounced theme config write to Hive.
  Future<void> flush() async {
    if (_debounceSaveTimer?.isActive ?? false) {
      _debounceSaveTimer?.cancel();
      _debounceSaveTimer = null;
    }
    if (_box != null && _box!.isOpen) {
      try {
        await _box!.put(_key, _config);
        await _box!.flush();
      } catch (e) {
        debugPrint('Failed to flush reader theme config: $e');
      }
    }
  }

  /// Applies restored reader typography and TTS settings immediately without
  /// debouncing, cancelling any queued save timer.
  Future<void> applyRestoredSettings({
    required ReaderThemeConfig config,
    TtsHighlightStyle? highlightStyle,
    TtsHighlightMode? highlightMode,
    double? ttsSpeechRate,
  }) async {
    if (_debounceSaveTimer?.isActive ?? false) {
      _debounceSaveTimer?.cancel();
      _debounceSaveTimer = null;
    }

    final clampedFontSize = config.fontSize.clamp(12.0, 100.0);
    _config = config.copyWith(
      fontSize: clampedFontSize,
      lineHeight: ReaderThemeConfig.sanitizeLineHeight(config.lineHeight),
    );

    if (highlightStyle != null) {
      _highlightStyle = highlightStyle;
    }
    if (highlightMode != null) {
      _highlightMode = highlightMode;
    }
    if (ttsSpeechRate != null && ttsSpeechRate.isFinite) {
      final clamped = ttsSpeechRate.clamp(minTtsSpeechRate, maxTtsSpeechRate);
      _ttsSpeechRate = (clamped * 10).round() / 10.0;
    }

    try {
      if (_box == null || !_box!.isOpen) {
        _box = await Hive.openBox<ReaderThemeConfig>(
          _boxName,
          compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
        );
      }
      await _box!.put(_key, _config);
      await _box!.flush();
    } catch (e) {
      debugPrint('Failed to persist restored reader theme config: $e');
    }

    try {
      final settingsBox = await Hive.openBox(
        'settings',
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      if (highlightStyle != null) {
        await settingsBox.put(_keyHighlightStyle, _highlightStyle.name);
      }
      if (highlightMode != null) {
        await settingsBox.put(_keyHighlightMode, _highlightMode.name);
      }
      if (ttsSpeechRate != null && ttsSpeechRate.isFinite) {
        await settingsBox.put(_keyTtsSpeechRate, _ttsSpeechRate);
      }
      await settingsBox.flush();
    } catch (e) {
      debugPrint('Failed to persist restored TTS reader settings: $e');
    }

    notifyListeners();
  }

  @override
  void dispose() {
    if (_debounceSaveTimer?.isActive ?? false) {
      _debounceSaveTimer?.cancel();
      _persistConfig();
    }
    super.dispose();
  }

  Future<void> setFontSize(double size) async {
    final clamped = size.clamp(12.0, 100.0);
    if (_config.fontSize == clamped) return;
    await updateConfig(_config.copyWith(fontSize: clamped));
  }
  
  Future<void> setFontFamily(String family) async {
    await updateConfig(_config.copyWith(fontFamily: family));
  }

  Future<void> setLineHeight(double height) async {
    await updateConfig(_config.copyWith(lineHeight: height));
  }

  Future<void> setParagraphSpacing(double spacing) async {
    await updateConfig(_config.copyWith(paragraphSpacing: spacing));
  }

  Future<void> setTextAlign(String align) async {
    await updateConfig(_config.copyWith(textAlign: align));
  }
  
  Future<void> setWordSpacing(double spacing) async {
    await updateConfig(_config.copyWith(wordSpacing: spacing));
  }

  Future<void> togglePageMargins() async {
    await updateConfig(_config.copyWith(pageMargins: !_config.pageMargins));
  }

  Future<void> togglePageFlip() async {
    await updateConfig(_config.copyWith(pageFlip: !_config.pageFlip));
  }

  Future<void> setPageFlip(bool enabled) async {
    await updateConfig(_config.copyWith(pageFlip: enabled));
  }

  Future<void> setPaperTexture(String texture) async {
    await updateConfig(_config.copyWith(paperTexture: texture));
  }

  Future<void> toggleBookSpine() async {
    await updateConfig(_config.copyWith(showBookSpine: !_config.showBookSpine));
  }
  
  Future<void> toggleParagraphIndent() async {
    await updateConfig(_config.copyWith(paragraphIndent: !_config.paragraphIndent));
  }
  
  Future<void> toggleHyphenation() async {
    await updateConfig(_config.copyWith(hyphenation: !_config.hyphenation));
  }

  Future<void> setFontWeight(int weight) async {
    await updateConfig(_config.copyWith(fontWeight: weight));
  }

  Future<void> togglePublisherStyles() async {
    await updateConfig(_config.copyWith(usePublisherStyles: !_config.usePublisherStyles));
  }

  Future<void> setPublisherStyles(bool enabled) async {
    await updateConfig(_config.copyWith(usePublisherStyles: enabled));
  }
}
