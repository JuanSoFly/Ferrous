import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Shared helper for accurate reader font weight mapping, bold weight escalation,
/// and memoized Google Fonts variant resolution across reflowable readers.
class ReaderFontHelper {
  ReaderFontHelper._();

  static const List<String> _systemFallback = <String>[
    'Roboto',
    'Noto Sans',
    'sans-serif',
  ];

  static final Map<
      String,
      ({
        String? fontFamily,
        List<String> fontFamilyFallback,
        FontWeight fontWeight,
      })> _cache = {};

  /// Clears the memoized font resolution cache (intended for tests).
  @visibleForTesting
  static void clearCache() => _cache.clear();

  /// Maps integer weights (100..900) accurately to [FontWeight.w100]..[FontWeight.w900].
  static FontWeight weightFromInt(int weight) {
    return FontWeight.values[((weight ~/ 100) - 1).clamp(0, 8)];
  }

  /// Returns a heavier weight for headings and bold spans so bold text remains
  /// visibly heavier than the user's selected body weight.
  static FontWeight boldWeightFor(FontWeight baseWeight) {
    if (baseWeight.value <= FontWeight.w500.value) return FontWeight.w700;
    if (baseWeight.value <= FontWeight.w700.value) return FontWeight.w800;
    return FontWeight.w900;
  }

  /// Resolves the Google Fonts variant family and fallback stack for [familyName]
  /// at [weightInt] (100..900), memoized by `'$familyName:$weightInt'`.
  static ({
    String? fontFamily,
    List<String> fontFamilyFallback,
    FontWeight fontWeight,
  }) resolveFont(String familyName, int weightInt) {
    final targetWeight = weightFromInt(weightInt);
    final cacheKey = '$familyName:$weightInt';
    final cached = _cache[cacheKey];
    if (cached != null) return cached;

    if (familyName.isEmpty || familyName == 'default') {
      final resolved = (
        fontFamily: null,
        fontFamilyFallback: _systemFallback,
        fontWeight: targetWeight,
      );
      _cache[cacheKey] = resolved;
      return resolved;
    }

    try {
      final textStyle = GoogleFonts.getFont(
        familyName,
        fontWeight: targetWeight,
      );
      final fallback = <String>[
        if (textStyle.fontFamilyFallback != null)
          ...textStyle.fontFamilyFallback!,
        for (final systemFont in _systemFallback)
          if (!(textStyle.fontFamilyFallback?.contains(systemFont) ?? false))
            systemFont,
      ];
      final resolved = (
        fontFamily: textStyle.fontFamily,
        fontFamilyFallback: List<String>.unmodifiable(fallback),
        fontWeight: targetWeight,
      );
      _cache[cacheKey] = resolved;
      return resolved;
    } catch (_) {
      final resolved = (
        fontFamily: familyName,
        fontFamilyFallback: _systemFallback,
        fontWeight: targetWeight,
      );
      _cache[cacheKey] = resolved;
      return resolved;
    }
  }

  /// Resolves the bold variant family and fallback stack relative to [baseWeightInt].
  static ({
    String? fontFamily,
    List<String> fontFamilyFallback,
    FontWeight fontWeight,
  }) resolveBoldFont(String familyName, int baseWeightInt) {
    final boldWeight = boldWeightFor(weightFromInt(baseWeightInt));
    return resolveFont(familyName, boldWeight.value);
  }
}
