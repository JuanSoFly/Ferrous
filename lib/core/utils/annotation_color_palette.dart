import 'package:flutter/material.dart';

/// Shared palette and contrast helpers for standard and E-Ink annotation colors.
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

  /// Maps any stored annotation color to its corresponding E-Ink swatch.
  static int resolveEInkColor(int storedColor) {
    if (eInkColors.contains(storedColor)) return storedColor;
    final stdIdx = standardColors.indexOf(storedColor);
    if (stdIdx != -1) return eInkColors[stdIdx];
    return eInkColors.first;
  }

  /// Maps any stored annotation color to its corresponding standard swatch.
  static int resolveStandardColor(int storedColor) {
    if (standardColors.contains(storedColor)) return storedColor;
    final eInkIdx = eInkColors.indexOf(storedColor);
    if (eInkIdx != -1) return standardColors[eInkIdx];
    return standardColors.first;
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
