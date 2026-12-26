import 'package:flutter/material.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Shared palette and contrast helpers for standard, themed, and E-Ink annotation colors.
class AnnotationColorPalette {
  static const List<int> standardColors = [
    0xFFFFF176, // Yellow
    0xFFFF8A80, // Red
    0xFF81C784, // Green
    0xFF64B5F6, // Blue
    0xFFBA68C8, // Purple
  ];

  static const List<int> eInkColors = [
    0xFFD6D1C6, // Soft Paper
    0xFFC4BFB4, // Halftone
    0xFFA8A398, // Mid Tone
    0xFF5E5B54, // Deep Slate
    0xFF1A1A18, // Carbon Ink
  ];

  static const Color eInkDarkInk = Color(0xFF1A1A18);
  static const Color eInkLightInk = Color(0xFFEAE6DF);
  static const Color eInkBorderMuted = Color(0xFF9E9A90);

  /// Returns the 5 curated highlight swatch ARGB ints for [theme].
  static List<int> swatchesForTheme(AppTheme theme) {
    return AppAmbianceTheme.forTheme(theme).highlights.annotationSwatches;
  }

  /// Resolves the canonical 0..4 swatch slot index for any [storedColor]
  /// across `standardColors`, `eInkColors`, and all 8 theme palettes.
  static int resolveSlotIndex(int storedColor) {
    final stdIdx = standardColors.indexOf(storedColor);
    if (stdIdx != -1) return stdIdx;
    final eInkIdx = eInkColors.indexOf(storedColor);
    if (eInkIdx != -1) return eInkIdx;
    for (final appTheme in AppTheme.values) {
      final idx = swatchesForTheme(appTheme).indexOf(storedColor);
      if (idx != -1) return idx;
    }
    return 0;
  }

  /// Maps any stored annotation color cleanly into [theme]'s 5-swatch palette
  /// so switching themes preserves highlight grouping without losing contrast.
  static int resolveColorForTheme(AppTheme theme, int storedColor) {
    final swatches = swatchesForTheme(theme);
    if (swatches.contains(storedColor)) return storedColor;
    final idx = resolveSlotIndex(storedColor).clamp(0, swatches.length - 1);
    return swatches[idx];
  }

  /// High-contrast foreground ink color for text/icons rendered over [color]
  /// under [theme].
  static Color foregroundFor(AppTheme theme, int color) {
    if (theme == AppTheme.eInk) {
      return eInkForegroundFor(color);
    }
    return Color(color).computeLuminance() < 0.36
        ? Colors.white
        : const Color(0xFF141414);
  }

  /// Left accent bar color for an annotation card under [theme].
  static Color leftBarFor(AppTheme theme, int color) {
    if (theme == AppTheme.eInk) {
      return eInkLeftBarFor(color);
    }
    return Color(resolveColorForTheme(theme, color));
  }

  /// Inline reader highlight background alpha tuned for [theme].
  static double highlightFillAlphaFor(AppTheme theme) {
    return AppAmbianceTheme.forTheme(theme).highlights.highlightFillAlpha;
  }

  /// Maps any stored annotation color to its corresponding E-Ink swatch.
  static int resolveEInkColor(int storedColor) {
    if (eInkColors.contains(storedColor)) return storedColor;
    final idx = resolveSlotIndex(storedColor);
    return eInkColors[idx.clamp(0, eInkColors.length - 1)];
  }

  /// Maps any stored annotation color to its corresponding standard swatch.
  static int resolveStandardColor(int storedColor) {
    if (standardColors.contains(storedColor)) return storedColor;
    final idx = resolveSlotIndex(storedColor);
    return standardColors[idx.clamp(0, standardColors.length - 1)];
  }

  /// High-contrast text/icon color for a given E-Ink highlight background.
  static Color eInkForegroundFor(int eInkColor) {
    return Color(eInkColor).computeLuminance() < 0.25 ? eInkLightInk : eInkDarkInk;
  }

  /// Left accent bar color for a given E-Ink highlight background.
  static Color eInkLeftBarFor(int eInkColor) {
    return Color(eInkColor).computeLuminance() < 0.25 ? eInkBorderMuted : eInkDarkInk;
  }

  /// Recursively overrides [TextSpan.style.color] (and optionally
  /// [TextSpan.style.backgroundColor]) on [spans] so `flutter_html` child spans
  /// inherit high-contrast E-Ink foreground/background colors instead of
  /// keeping parent dark text or transparent background overrides.
  static List<InlineSpan> recolorInlineSpans(
    List<InlineSpan> spans, {
    required Color color,
    Color? backgroundColor,
  }) {
    return spans.map((span) {
      if (span is TextSpan) {
        return TextSpan(
          text: span.text,
          style: (span.style ?? const TextStyle()).copyWith(
            color: color,
            backgroundColor: backgroundColor ?? span.style?.backgroundColor,
          ),
          recognizer: span.recognizer,
          mouseCursor: span.mouseCursor,
          onEnter: span.onEnter,
          onExit: span.onExit,
          semanticsLabel: span.semanticsLabel,
          locale: span.locale,
          spellOut: span.spellOut,
          children: span.children != null
              ? recolorInlineSpans(
                  span.children!,
                  color: color,
                  backgroundColor: backgroundColor,
                )
              : null,
        );
      }
      return span;
    }).toList();
  }
}
