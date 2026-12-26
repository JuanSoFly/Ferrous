import 'package:flutter/material.dart';
import 'package:ferrous/core/theme/ambiance_texture_cache.dart';

/// Central tokens and physics for Kindle Carta 1300 E-Ink Paper mode.
class EInkTokens {
  EInkTokens._();

  // 1. Primary Paper Surface (All Screen BGs, Reader BG, Nav Bars)
  // Warm matte Carta e-paper — never cold gray or pure #FFFFFF.
  static const Color paperSurface = Color(0xFFEAE6DF);

  // 2. Secondary Paper Surface (Cards, Search Input, Unselected Tabs)
  static const Color paperSecondary = Color(0xFFE0DCD3);

  // 3. Halftone Highlight Surface (Quotes & Text Highlights)
  // Warm halftone gray — strictly ban all yellow #FFF... marker colors.
  static const Color halftoneHighlight = Color(0xFFD5D0C5);

  // 4. Primary Carbon Ink (Text, Borders, Active Fills, Icons)
  // Dense matte ink, never #000000.
  static const Color carbonInk = Color(0xFF1A1A18);

  // 5. Secondary Ink (Subtitles, Author Names, Dates, Percentages)
  static const Color secondaryInk = Color(0xFF3D3C38);

  // 6. Structural Hairline Ink (Dividers & Card Borders)
  static const Color hairlineInk = Color(0xFF9E9A90);

  // Inactive Nav Ink
  static const Color inactiveNavInk = Color(0xFF4A4945);

  // Editorial leader lines
  static const Color leaderLine = Color(0xFFC2BEB4);

  /// Grayscale (100%), Contrast (125%), Brightness (95%) matrix for book cover images.
  /// Guarantees zero RGB color leaks through in E-Ink Paper mode.
  static const ColorFilter coverFilter = ColorFilter.matrix(<double>[
    0.2525, 0.8493, 0.0857, 0, -30.3,
    0.2525, 0.8493, 0.0857, 0, -30.3,
    0.2525, 0.8493, 0.0857, 0, -30.3,
    0,      0,      0,      1, 0,
  ]);

  /// Subtle physical carbon ink-bleed text shadow: 0 0 0.35px rgba(26, 26, 24, 0.25).
  static const Shadow inkBleed = Shadow(
    color: Color(0x401A1A18),
    offset: Offset.zero,
    blurRadius: 0.35,
  );
}

/// Full-viewport matte paper grain noise overlay.
/// Simulates physical Kindle Carta 1300 micro-texture via [AmbianceTextureCache].
class EInkPaperNoiseOverlay extends StatelessWidget {
  const EInkPaperNoiseOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return const AmbianceSurfaceOverlay(
      pattern: AmbianceSurfacePattern.cartaNoise,
      opacity: 0.045,
      tintColor: Colors.black,
    );
  }
}
