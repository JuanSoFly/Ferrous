import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/ambiance_texture_cache.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Decorative corner/edge signature painted on cards, sheets, and dialogs.
enum AmbianceCornerDecorator {
  none,
  terminalBrackets,
  doubleEditorialRule,
  topFrostEdge,
  hardPrintShadow,
}

/// Bespoke switch silhouette and interaction physics per theme.
enum AmbianceSwitchStyle {
  rivetedIron,
  binaryRocker,
  vellumBrass,
  swissPrecision,
  obsidianOrbital,
  bambooPebble,
  nordicFacet,
  kindleMechanical,
}

/// Bespoke slider track & thumb geometry per theme.
enum AmbianceSliderStyle {
  etchedDiamond,
  steppedCursor,
  fountainWax,
  swissTicked,
  eclipseRing,
  reedPebble,
  frostCrystal,
  kindleHardware,
}

/// Active navigation bar indicator language per theme.
enum AmbianceNavIndicatorStyle {
  copperRail,
  phosphorBlock,
  inkNotch,
  cobaltCapsule,
  orbitalDot,
  mossTeardrop,
  crystalBar,
  carbonBar,
}

/// Tab & segmented control treatment per theme.
enum AmbianceTabStyle {
  forgePill,
  terminalBracket,
  editorialRule,
  swissUnderline,
  starlightPill,
  botanicalWash,
  frostBlock,
  kindleRule,
}

/// Linear reading progress bar silhouette per theme.
enum AmbianceProgressBarStyle {
  copperCapped,
  segmentedBlocks,
  ribbonNotched,
  swissHairline,
  celestialFilament,
  organicRounded,
  glacierGradient,
  kindleSolid,
}

/// Tactile press feedback language for cards and buttons.
enum AmbianceButtonPressStyle {
  scale,
  invert,
  crispSnap,
}

/// Bespoke no-cover book placeholder craft per theme.
enum AmbiancePlaceholderStyle {
  foundryIron,
  crtDossier,
  sepiaClothbound,
  swissPoster,
  oledObsidian,
  matchaWashi,
  nordHorizon,
  eInkCarta,
}

/// Material craft, borders, and procedural surface tokens for a theme.
@immutable
class AmbianceSurfaceStyle {
  final AmbianceSurfacePattern surfacePattern;
  final AmbianceSurfacePattern accentSurfacePattern;
  final double surfaceOverlayOpacity;
  final double accentSurfaceOverlayOpacity;
  final Color? surfacePatternTint;
  final Color primarySurface;
  final Color secondarySurface;
  final Color elevatedSurface;
  final Color dividerColor;
  final Color borderColor;
  final Color activeBorderColor;
  final double hairlineBorderWidth;
  final double structuralBorderWidth;
  final Color? topSpecularHighlightColor;
  final AmbianceCornerDecorator cornerDecorator;
  final bool enableViewportBackdrop;

  const AmbianceSurfaceStyle({
    required this.surfacePattern,
    required this.accentSurfacePattern,
    required this.surfaceOverlayOpacity,
    required this.accentSurfaceOverlayOpacity,
    this.surfacePatternTint,
    required this.primarySurface,
    required this.secondarySurface,
    required this.elevatedSurface,
    required this.dividerColor,
    required this.borderColor,
    required this.activeBorderColor,
    required this.hairlineBorderWidth,
    required this.structuralBorderWidth,
    this.topSpecularHighlightColor,
    required this.cornerDecorator,
    required this.enableViewportBackdrop,
  });

  AmbianceSurfaceStyle lerp(AmbianceSurfaceStyle other, double t) {
    final snapOther = t >= 0.5;
    return AmbianceSurfaceStyle(
      surfacePattern: snapOther ? other.surfacePattern : surfacePattern,
      accentSurfacePattern:
          snapOther ? other.accentSurfacePattern : accentSurfacePattern,
      surfaceOverlayOpacity:
          lerpDouble(surfaceOverlayOpacity, other.surfaceOverlayOpacity, t)!,
      accentSurfaceOverlayOpacity: lerpDouble(
        accentSurfaceOverlayOpacity,
        other.accentSurfaceOverlayOpacity,
        t,
      )!,
      surfacePatternTint:
          Color.lerp(surfacePatternTint, other.surfacePatternTint, t),
      primarySurface: Color.lerp(primarySurface, other.primarySurface, t)!,
      secondarySurface:
          Color.lerp(secondarySurface, other.secondarySurface, t)!,
      elevatedSurface: Color.lerp(elevatedSurface, other.elevatedSurface, t)!,
      dividerColor: Color.lerp(dividerColor, other.dividerColor, t)!,
      borderColor: Color.lerp(borderColor, other.borderColor, t)!,
      activeBorderColor:
          Color.lerp(activeBorderColor, other.activeBorderColor, t)!,
      hairlineBorderWidth:
          lerpDouble(hairlineBorderWidth, other.hairlineBorderWidth, t)!,
      structuralBorderWidth:
          lerpDouble(structuralBorderWidth, other.structuralBorderWidth, t)!,
      topSpecularHighlightColor: Color.lerp(
        topSpecularHighlightColor,
        other.topSpecularHighlightColor,
        t,
      ),
      cornerDecorator: snapOther ? other.cornerDecorator : cornerDecorator,
      enableViewportBackdrop:
          snapOther ? other.enableViewportBackdrop : enableViewportBackdrop,
    );
  }
}

/// Corner geometry tokens harmonized with orthogonal [AppDimension] layouts.
@immutable
class AmbianceRadiusSpec {
  final double card;
  final double control;
  final double pill;
  final double sheet;
  final double dialog;
  final double badge;
  final double minCardRadius;
  final double maxCardRadius;

  const AmbianceRadiusSpec({
    required this.card,
    required this.control,
    required this.pill,
    required this.sheet,
    required this.dialog,
    required this.badge,
    required this.minCardRadius,
    required this.maxCardRadius,
  });

  /// Harmonizes a spatial [AppDimension]'s [dimensionRadius] with this theme's
  /// material geometry so none of the 40 (Dimension x Theme) mixes clash.
  double resolveWithDimension(double dimensionRadius) {
    if (maxCardRadius <= 2.0) {
      return dimensionRadius <= 0.0 ? 0.0 : maxCardRadius;
    }
    return dimensionRadius.clamp(minCardRadius, maxCardRadius);
  }

  AmbianceRadiusSpec lerp(AmbianceRadiusSpec other, double t) {
    return AmbianceRadiusSpec(
      card: lerpDouble(card, other.card, t)!,
      control: lerpDouble(control, other.control, t)!,
      pill: lerpDouble(pill, other.pill, t)!,
      sheet: lerpDouble(sheet, other.sheet, t)!,
      dialog: lerpDouble(dialog, other.dialog, t)!,
      badge: lerpDouble(badge, other.badge, t)!,
      minCardRadius: lerpDouble(minCardRadius, other.minCardRadius, t)!,
      maxCardRadius: lerpDouble(maxCardRadius, other.maxCardRadius, t)!,
    );
  }
}

/// Elevation and shadow discipline per theme (zero blur on E-Ink & Console,
/// zero foggy mud on OLED Midnight).
@immutable
class AmbianceShadowSpec {
  final List<BoxShadow>? cardShadow;
  final List<BoxShadow>? popupShadow;
  final List<BoxShadow>? dialogShadow;

  const AmbianceShadowSpec({
    this.cardShadow,
    this.popupShadow,
    this.dialogShadow,
  });

  AmbianceShadowSpec lerp(AmbianceShadowSpec other, double t) {
    return AmbianceShadowSpec(
      cardShadow: BoxShadow.lerpList(cardShadow, other.cardShadow, t),
      popupShadow: BoxShadow.lerpList(popupShadow, other.popupShadow, t),
      dialogShadow: BoxShadow.lerpList(dialogShadow, other.dialogShadow, t),
    );
  }
}

/// Modal backdrop scrim configuration (base tint + cached GPU tile pattern).
@immutable
class AmbianceScrimSpec {
  final AmbianceScrimPattern pattern;
  final Color baseColor;
  final double opacity;
  final Color? patternColor;
  final double patternOpacity;

  const AmbianceScrimSpec({
    required this.pattern,
    required this.baseColor,
    required this.opacity,
    this.patternColor,
    this.patternOpacity = 0.0,
  });

  AmbianceScrimSpec lerp(AmbianceScrimSpec other, double t) {
    return AmbianceScrimSpec(
      pattern: t >= 0.5 ? other.pattern : pattern,
      baseColor: Color.lerp(baseColor, other.baseColor, t)!,
      opacity: lerpDouble(opacity, other.opacity, t)!,
      patternColor: Color.lerp(patternColor, other.patternColor, t),
      patternOpacity: lerpDouble(patternOpacity, other.patternOpacity, t)!,
    );
  }
}

/// Unified control silhouette styles per theme.
@immutable
class AmbianceControlStyle {
  final AmbianceSwitchStyle switchStyle;
  final AmbianceSliderStyle sliderStyle;
  final AmbianceNavIndicatorStyle navIndicatorStyle;
  final AmbianceTabStyle tabStyle;
  final AmbianceProgressBarStyle progressBarStyle;
  final AmbianceButtonPressStyle buttonPressStyle;

  const AmbianceControlStyle({
    required this.switchStyle,
    required this.sliderStyle,
    required this.navIndicatorStyle,
    required this.tabStyle,
    required this.progressBarStyle,
    required this.buttonPressStyle,
  });
}

/// Book cover framing, direct-paint `ColorFilter`, placeholder, and shimmer tokens.
@immutable
class AmbianceCoverSpec {
  final ColorFilter? coverColorFilter;
  final Color frameBorderColor;
  final double frameBorderWidth;
  final bool showBookSpineCrease;
  final bool showTopFrostEdge;
  final AmbiancePlaceholderStyle placeholderStyle;
  final Color shimmerBaseColor;
  final Color shimmerSecondaryColor;
  final Color shimmerHighlightColor;

  const AmbianceCoverSpec({
    this.coverColorFilter,
    required this.frameBorderColor,
    required this.frameBorderWidth,
    this.showBookSpineCrease = false,
    this.showTopFrostEdge = false,
    required this.placeholderStyle,
    required this.shimmerBaseColor,
    required this.shimmerSecondaryColor,
    required this.shimmerHighlightColor,
  });

  AmbianceCoverSpec lerp(AmbianceCoverSpec other, double t) {
    final snapOther = t >= 0.5;
    return AmbianceCoverSpec(
      coverColorFilter: snapOther ? other.coverColorFilter : coverColorFilter,
      frameBorderColor:
          Color.lerp(frameBorderColor, other.frameBorderColor, t)!,
      frameBorderWidth:
          lerpDouble(frameBorderWidth, other.frameBorderWidth, t)!,
      showBookSpineCrease:
          snapOther ? other.showBookSpineCrease : showBookSpineCrease,
      showTopFrostEdge: snapOther ? other.showTopFrostEdge : showTopFrostEdge,
      placeholderStyle: snapOther ? other.placeholderStyle : placeholderStyle,
      shimmerBaseColor:
          Color.lerp(shimmerBaseColor, other.shimmerBaseColor, t)!,
      shimmerSecondaryColor:
          Color.lerp(shimmerSecondaryColor, other.shimmerSecondaryColor, t)!,
      shimmerHighlightColor:
          Color.lerp(shimmerHighlightColor, other.shimmerHighlightColor, t)!,
    );
  }
}

/// Curated 5-swatch highlight palette, TTS/Search highlight tokens, and table colors.
@immutable
class AmbianceHighlightSpec {
  final List<int> annotationSwatches;
  final double highlightFillAlpha;
  final Color activeSearchBg;
  final Color activeSearchFg;
  final Color passiveSearchBg;
  final Color? passiveSearchFg;
  final Color ttsSoftPillBg;
  final Color ttsFg;
  final Color tableHeaderBg;
  final Color tableBorderColor;
  final Color? tableZebraBg;
  final double tableBorderRadius;

  const AmbianceHighlightSpec({
    required this.annotationSwatches,
    required this.highlightFillAlpha,
    required this.activeSearchBg,
    required this.activeSearchFg,
    required this.passiveSearchBg,
    this.passiveSearchFg,
    required this.ttsSoftPillBg,
    required this.ttsFg,
    required this.tableHeaderBg,
    required this.tableBorderColor,
    this.tableZebraBg,
    required this.tableBorderRadius,
  });

  AmbianceHighlightSpec lerp(AmbianceHighlightSpec other, double t) {
    final snapOther = t >= 0.5;
    return AmbianceHighlightSpec(
      annotationSwatches:
          snapOther ? other.annotationSwatches : annotationSwatches,
      highlightFillAlpha:
          lerpDouble(highlightFillAlpha, other.highlightFillAlpha, t)!,
      activeSearchBg: Color.lerp(activeSearchBg, other.activeSearchBg, t)!,
      activeSearchFg: Color.lerp(activeSearchFg, other.activeSearchFg, t)!,
      passiveSearchBg: Color.lerp(passiveSearchBg, other.passiveSearchBg, t)!,
      passiveSearchFg: Color.lerp(passiveSearchFg, other.passiveSearchFg, t),
      ttsSoftPillBg: Color.lerp(ttsSoftPillBg, other.ttsSoftPillBg, t)!,
      ttsFg: Color.lerp(ttsFg, other.ttsFg, t)!,
      tableHeaderBg: Color.lerp(tableHeaderBg, other.tableHeaderBg, t)!,
      tableBorderColor:
          Color.lerp(tableBorderColor, other.tableBorderColor, t)!,
      tableZebraBg: Color.lerp(tableZebraBg, other.tableZebraBg, t),
      tableBorderRadius:
          lerpDouble(tableBorderRadius, other.tableBorderRadius, t)!,
    );
  }
}

/// Signature motion language per theme (asymmetric enter > exit, reduced-motion safe).
@immutable
class AmbianceMotionSpec {
  final bool isInstant;
  final Duration enterDuration;
  final Duration exitDuration;
  final Duration microDuration;
  final Duration themeSwitchDuration;
  final Curve enterCurve;
  final Curve exitCurve;
  final SpringDescription? spring;
  final double cardPressScale;
  final bool invertOnPress;

  const AmbianceMotionSpec({
    required this.isInstant,
    required this.enterDuration,
    required this.exitDuration,
    required this.microDuration,
    required this.themeSwitchDuration,
    required this.enterCurve,
    required this.exitCurve,
    this.spring,
    required this.cardPressScale,
    required this.invertOnPress,
  });

  /// Returns `Duration.zero` whenever E-Ink instant refresh or system
  /// "Remove animations" accessibility mode is active.
  Duration effectiveDuration(BuildContext context, Duration base) {
    if (isInstant || MediaQuery.disableAnimationsOf(context)) {
      return Duration.zero;
    }
    return base;
  }

  /// True when animations should be bypassed immediately.
  bool shouldDisableMotion(BuildContext context) {
    return isInstant || MediaQuery.disableAnimationsOf(context);
  }

  /// Asymmetric enter/exit [AnimationStyle] for modal bottom sheets.
  AnimationStyle sheetAnimationStyle(BuildContext context) {
    if (shouldDisableMotion(context)) {
      return AnimationStyle.noAnimation;
    }
    return AnimationStyle(
      duration: enterDuration,
      reverseDuration: exitDuration,
      curve: enterCurve,
      reverseCurve: exitCurve,
    );
  }
}

/// Single source of truth for each [AppTheme]'s physical craft, procedural
/// ambiance, controls, book cover framing, highlight palette, and signature motion.
@immutable
class AppAmbianceTheme extends ThemeExtension<AppAmbianceTheme> {
  final AppTheme appTheme;
  final String craftTagline;
  final String nativeCornerStyle;
  final AmbianceSurfaceStyle surface;
  final AmbianceRadiusSpec radius;
  final AmbianceShadowSpec shadows;
  final AmbianceScrimSpec scrim;
  final AmbianceControlStyle controls;
  final AmbianceCoverSpec cover;
  final AmbianceHighlightSpec highlights;
  final AmbianceMotionSpec motion;
  final String recommendedPaperTexture;
  final bool isMonochrome;
  final bool preserveTrueBlackOled;

  const AppAmbianceTheme({
    required this.appTheme,
    required this.craftTagline,
    required this.nativeCornerStyle,
    required this.surface,
    required this.radius,
    required this.shadows,
    required this.scrim,
    required this.controls,
    required this.cover,
    required this.highlights,
    required this.motion,
    required this.recommendedPaperTexture,
    this.isMonochrome = false,
    this.preserveTrueBlackOled = false,
  });

  bool get isEInk => appTheme == AppTheme.eInk;

  // ---------------------------------------------------------------------------
  // Direct-paint BookCover color matrices (zero saveLayer via DecorationImage)
  // ---------------------------------------------------------------------------

  // Console: subtle phosphor terminal contrast & slight green tint while keeping art legible
  static const ColorFilter _consoleCoverFilter = ColorFilter.matrix(<double>[
    0.86, 0.04, 0.00, 0, -4,
    0.04, 1.02, 0.02, 0, 2,
    0.00, 0.04, 0.86, 0, -4,
    0,    0,    0,    1, 0,
  ]);

  // Sepia: ~9% warm archival rag-paper harmony
  static const ColorFilter _sepiaCoverFilter = ColorFilter.matrix(<double>[
    1.00, 0.04, 0.00, 0, 4,
    0.02, 0.97, 0.01, 0, 2,
    0.00, 0.01, 0.90, 0, -4,
    0,    0,    0,    1, 0,
  ]);

  // OLED Midnight: ~92% luminance dampening so bright covers don't glare in bed
  static const ColorFilter _oledCoverFilter = ColorFilter.matrix(<double>[
    0.92, 0,    0,    0, -4,
    0,    0.92, 0,    0, -4,
    0,    0,    0.94, 0, -2,
    0,    0,    0,    1, 0,
  ]);

  // Matcha: ~6% warm-botanical sage harmony
  static const ColorFilter _matchaCoverFilter = ColorFilter.matrix(<double>[
    0.96, 0.03, 0.00, 0, 2,
    0.01, 0.99, 0.01, 0, 3,
    0.00, 0.02, 0.94, 0, 0,
    0,    0,    0,    1, 0,
  ]);

  // Nord: ~5% cool-slate Arctic normalization
  static const ColorFilter _nordCoverFilter = ColorFilter.matrix(<double>[
    0.95, 0.01, 0.02, 0, -2,
    0.01, 0.97, 0.02, 0, 0,
    0.02, 0.02, 1.00, 0, 3,
    0,    0,    0,    1, 0,
  ]);

  // ---------------------------------------------------------------------------
  // 1. FERROUS — Forged Foundry (Warm Cast Iron & Molten Copper)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme ferrous = AppAmbianceTheme(
    appTheme: AppTheme.ferrous,
    craftTagline: 'Forged Cast Iron & Copper',
    nativeCornerStyle: 'machined',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.brushedIron,
      accentSurfacePattern: AmbianceSurfacePattern.brushedIron,
      surfaceOverlayOpacity: 0.025,
      accentSurfaceOverlayOpacity: 0.035,
      surfacePatternTint: Color(0xFFECE6E2),
      primarySurface: Color(0xFF1E1C19),
      secondarySurface: Color(0xFF191715),
      elevatedSurface: Color(0xFF262420),
      dividerColor: Color(0xFF2F2C28),
      borderColor: Color(0xFF3A3530),
      activeBorderColor: Color(0xFFE0623A),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      cornerDecorator: AmbianceCornerDecorator.none,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 12.0,
      control: 10.0,
      pill: 20.0,
      sheet: 20.0,
      dialog: 16.0,
      badge: 6.0,
      minCardRadius: 4.0,
      maxCardRadius: 18.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x4D080706),
          offset: Offset(0, 4),
          blurRadius: 10,
        ),
      ],
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x73060504),
          offset: Offset(0, 8),
          blurRadius: 18,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x88060504),
          offset: Offset(0, 10),
          blurRadius: 24,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.forgedHatch,
      baseColor: Color(0xFF0C0A09),
      opacity: 0.62,
      patternColor: Color(0xFFE0623A),
      patternOpacity: 0.07,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.rivetedIron,
      sliderStyle: AmbianceSliderStyle.etchedDiamond,
      navIndicatorStyle: AmbianceNavIndicatorStyle.copperRail,
      tabStyle: AmbianceTabStyle.forgePill,
      progressBarStyle: AmbianceProgressBarStyle.copperCapped,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: null,
      frameBorderColor: Color(0xFF3A3530),
      frameBorderWidth: 1.0,
      placeholderStyle: AmbiancePlaceholderStyle.foundryIron,
      shimmerBaseColor: Color(0xFF26221E),
      shimmerSecondaryColor: Color(0xFF191715),
      shimmerHighlightColor: Color(0x4DE0623A),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFFD98A3C, // Molten Amber
        0xFFD45B3A, // Forge Rust
        0xFF4D8F73, // Patina
        0xFF5B82AD, // Tempered Steel
        0xFF8F6296, // Oxidized Plum
      ],
      highlightFillAlpha: 0.34,
      activeSearchBg: Color(0xFFE0623A),
      activeSearchFg: Colors.white,
      passiveSearchBg: Color(0x4DD98A3C),
      ttsSoftPillBg: Color(0x38E0623A),
      ttsFg: Color(0xFFECE6E2),
      tableHeaderBg: Color(0xFF2A2622),
      tableBorderColor: Color(0xFF3A3530),
      tableZebraBg: Color(0x0DFFFFFF),
      tableBorderRadius: 10.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 280),
      exitDuration: Duration(milliseconds: 170),
      microDuration: Duration(milliseconds: 160),
      themeSwitchDuration: Duration(milliseconds: 260),
      enterCurve: Curves.easeOutQuart,
      exitCurve: Curves.easeInCubic,
      cardPressScale: 0.975,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.slate,
  );

  // ---------------------------------------------------------------------------
  // 2. CONSOLE — Phosphor CRT Terminal (#000000 & Vector Green #00FF41)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme console = AppAmbianceTheme(
    appTheme: AppTheme.console,
    craftTagline: 'Phosphor CRT Telemetry',
    nativeCornerStyle: 'sharp',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.crtScanlines,
      accentSurfacePattern: AmbianceSurfacePattern.crtScanlines,
      surfaceOverlayOpacity: 0.045,
      accentSurfaceOverlayOpacity: 0.065,
      surfacePatternTint: Color(0xFF00FF41),
      primarySurface: Color(0xFF060606),
      secondarySurface: Color(0xFF000000),
      elevatedSurface: Color(0xFF0D080D),
      dividerColor: Color(0xFF006B10),
      borderColor: Color(0xFF008F11),
      activeBorderColor: Color(0xFF00FF41),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      cornerDecorator: AmbianceCornerDecorator.terminalBrackets,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 2.0,
      control: 2.0,
      pill: 2.0,
      sheet: 2.0,
      dialog: 2.0,
      badge: 2.0,
      minCardRadius: 0.0,
      maxCardRadius: 2.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: null,
      popupShadow: null,
      dialogShadow: null,
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.terminalGrid,
      baseColor: Color(0xFF000000),
      opacity: 0.72,
      patternColor: Color(0xFF00FF41),
      patternOpacity: 0.11,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.binaryRocker,
      sliderStyle: AmbianceSliderStyle.steppedCursor,
      navIndicatorStyle: AmbianceNavIndicatorStyle.phosphorBlock,
      tabStyle: AmbianceTabStyle.terminalBracket,
      progressBarStyle: AmbianceProgressBarStyle.segmentedBlocks,
      buttonPressStyle: AmbianceButtonPressStyle.crispSnap,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: _consoleCoverFilter,
      frameBorderColor: Color(0xFF008F11),
      frameBorderWidth: 1.0,
      placeholderStyle: AmbiancePlaceholderStyle.crtDossier,
      shimmerBaseColor: Color(0xFF050F07),
      shimmerSecondaryColor: Color(0xFF000000),
      shimmerHighlightColor: Color(0x4000FF41),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFF00FF41, // Phosphor Green
        0xFFFFB000, // CRT Amber
        0xFF00E5FF, // VT100 Cyan
        0xFFFF40A0, // Hex Magenta
        0xFFB2FF59, // Signal Lime
      ],
      highlightFillAlpha: 0.24,
      activeSearchBg: Color(0xFF00FF41),
      activeSearchFg: Colors.black,
      passiveSearchBg: Color(0x4500FF41),
      passiveSearchFg: Color(0xFF00FF41),
      ttsSoftPillBg: Color(0x3300FF41),
      ttsFg: Color(0xFF00FF41),
      tableHeaderBg: Color(0xFF0B1C0E),
      tableBorderColor: Color(0xFF008F11),
      tableZebraBg: Color(0x1400FF41),
      tableBorderRadius: 2.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 160),
      exitDuration: Duration(milliseconds: 110),
      microDuration: Duration(milliseconds: 90),
      themeSwitchDuration: Duration(milliseconds: 160),
      enterCurve: Curves.easeOutExpo,
      exitCurve: Curves.easeInExpo,
      cardPressScale: 0.985,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.none,
  );

  // ---------------------------------------------------------------------------
  // 3. SEPIA — Antiquarian Bookshop (Archival Rag Paper & Letterpress Umber)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme sepia = AppAmbianceTheme(
    appTheme: AppTheme.sepia,
    craftTagline: 'Antiquarian Folio & Letterpress',
    nativeCornerStyle: 'folio',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.laidLinen,
      accentSurfacePattern: AmbianceSurfacePattern.laidLinen,
      surfaceOverlayOpacity: 0.038,
      accentSurfaceOverlayOpacity: 0.048,
      surfacePatternTint: Color(0xFF5D4037),
      primarySurface: Color(0xFFF4ECD8),
      secondarySurface: Color(0xFFE9E0C9),
      elevatedSurface: Color(0xFFFAF3E3),
      dividerColor: Color(0xFFC9B996),
      borderColor: Color(0xFFC9B996),
      activeBorderColor: Color(0xFF5D4037),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      cornerDecorator: AmbianceCornerDecorator.doubleEditorialRule,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 8.0,
      control: 6.0,
      pill: 16.0,
      sheet: 14.0,
      dialog: 8.0,
      badge: 4.0,
      minCardRadius: 3.0,
      maxCardRadius: 12.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x1C3E2723),
          offset: Offset(0, 3),
          blurRadius: 8,
        ),
      ],
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x2B3E2723),
          offset: Offset(0, 6),
          blurRadius: 14,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x333E2723),
          offset: Offset(0, 8),
          blurRadius: 20,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.parchmentVignette,
      baseColor: Color(0xFF2D1E17),
      opacity: 0.36,
      patternColor: Color(0xFFE9E0C9),
      patternOpacity: 0.08,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.vellumBrass,
      sliderStyle: AmbianceSliderStyle.fountainWax,
      navIndicatorStyle: AmbianceNavIndicatorStyle.inkNotch,
      tabStyle: AmbianceTabStyle.editorialRule,
      progressBarStyle: AmbianceProgressBarStyle.ribbonNotched,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: _sepiaCoverFilter,
      frameBorderColor: Color(0xFFC9B996),
      frameBorderWidth: 1.0,
      showBookSpineCrease: true,
      placeholderStyle: AmbiancePlaceholderStyle.sepiaClothbound,
      shimmerBaseColor: Color(0xFFE5DAC0),
      shimmerSecondaryColor: Color(0xFFD8CAA8),
      shimmerHighlightColor: Color(0x66FFF8E7),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFFE6C67A, // Warm Ochre
        0xFFD48872, // Antique Terracotta
        0xFF9BB082, // Olive Ink
        0xFF8099B0, // Slate Indigo
        0xFFAD829C, // Mulberry Wash
      ],
      highlightFillAlpha: 0.42,
      activeSearchBg: Color(0xFF5D4037),
      activeSearchFg: Color(0xFFFAF3E3),
      passiveSearchBg: Color(0x66E6C67A),
      ttsSoftPillBg: Color(0x335D4037),
      ttsFg: Color(0xFF3E2723),
      tableHeaderBg: Color(0xFFE5DAC0),
      tableBorderColor: Color(0xFFC9B996),
      tableZebraBg: Color(0x0D5D4037),
      tableBorderRadius: 6.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 340),
      exitDuration: Duration(milliseconds: 210),
      microDuration: Duration(milliseconds: 200),
      themeSwitchDuration: Duration(milliseconds: 300),
      enterCurve: Curves.easeInOutCubicEmphasized,
      exitCurve: Curves.easeInCubic,
      cardPressScale: 0.982,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.parchment,
  );

  // ---------------------------------------------------------------------------
  // 4. LIGHT — Swiss Architectural Studio (#FFFFFF & Blueprint Cobalt #2B5C8F)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme light = AppAmbianceTheme(
    appTheme: AppTheme.light,
    craftTagline: 'Swiss Architectural Studio',
    nativeCornerStyle: 'precision',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.none,
      accentSurfacePattern: AmbianceSurfacePattern.blueprintDots,
      surfaceOverlayOpacity: 0.0,
      accentSurfaceOverlayOpacity: 0.035,
      surfacePatternTint: Color(0xFF2B5C8F),
      primarySurface: Color(0xFFFFFFFF),
      secondarySurface: Color(0xFFF6F8FA),
      elevatedSurface: Color(0xFFFFFFFF),
      dividerColor: Color(0xFFDCE3EB),
      borderColor: Color(0xFFD8E0E8),
      activeBorderColor: Color(0xFF2B5C8F),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      cornerDecorator: AmbianceCornerDecorator.none,
      enableViewportBackdrop: false,
    ),
    radius: AmbianceRadiusSpec(
      card: 12.0,
      control: 10.0,
      pill: 20.0,
      sheet: 20.0,
      dialog: 14.0,
      badge: 6.0,
      minCardRadius: 4.0,
      maxCardRadius: 18.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x121B2A3B),
          offset: Offset(0, 2),
          blurRadius: 8,
        ),
      ],
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x1F1B2A3B),
          offset: Offset(0, 6),
          blurRadius: 16,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x261B2A3B),
          offset: Offset(0, 10),
          blurRadius: 24,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.blueprintDots,
      baseColor: Color(0xFF1B2A3B),
      opacity: 0.26,
      patternColor: Color(0xFFFFFFFF),
      patternOpacity: 0.14,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.swissPrecision,
      sliderStyle: AmbianceSliderStyle.swissTicked,
      navIndicatorStyle: AmbianceNavIndicatorStyle.cobaltCapsule,
      tabStyle: AmbianceTabStyle.swissUnderline,
      progressBarStyle: AmbianceProgressBarStyle.swissHairline,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: null,
      frameBorderColor: Color(0xFFDCE3EB),
      frameBorderWidth: 1.0,
      placeholderStyle: AmbiancePlaceholderStyle.swissPoster,
      shimmerBaseColor: Color(0xFFEDF1F5),
      shimmerSecondaryColor: Color(0xFFE2E7ED),
      shimmerHighlightColor: Color(0xA6FFFFFF),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFFFFE97D, // Studio Yellow
        0xFF8AC4F7, // Blueprint Sky
        0xFFFF9E94, // Coral Marker
        0xFF8AD6A6, // Mint Drafting
        0xFFC59EE8, // Lavender Ink
      ],
      highlightFillAlpha: 0.45,
      activeSearchBg: Color(0xFF2B5C8F),
      activeSearchFg: Colors.white,
      passiveSearchBg: Color(0x73FFE97D),
      ttsSoftPillBg: Color(0x2B2B5C8F),
      ttsFg: Color(0xFF212529),
      tableHeaderBg: Color(0xFFEDF1F5),
      tableBorderColor: Color(0xFFD8E0E8),
      tableZebraBg: Color(0x081B2A3B),
      tableBorderRadius: 8.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 260),
      exitDuration: Duration(milliseconds: 160),
      microDuration: Duration(milliseconds: 160),
      themeSwitchDuration: Duration(milliseconds: 240),
      enterCurve: Curves.easeOutCubic,
      exitCurve: Curves.easeInCubic,
      spring: SpringDescription(mass: 0.7, stiffness: 320, damping: 24),
      cardPressScale: 0.978,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.linen,
  );

  // ---------------------------------------------------------------------------
  // 5. OLED MIDNIGHT — Nocturnal Observatory (True 0-nit #000000 & Starlight)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme oledMidnight = AppAmbianceTheme(
    appTheme: AppTheme.oledMidnight,
    craftTagline: '0-Nit Nocturnal Observatory',
    nativeCornerStyle: 'capsule',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.none,
      accentSurfacePattern: AmbianceSurfacePattern.constellationSpecks,
      surfaceOverlayOpacity: 0.0,
      accentSurfaceOverlayOpacity: 0.35,
      surfacePatternTint: Color(0xFFD8DCE3),
      primarySurface: Color(0xFF000000),
      secondarySurface: Color(0xFF08080A),
      elevatedSurface: Color(0xFF0E0E12),
      dividerColor: Color(0xFF222530),
      borderColor: Color(0xFF2A2D38),
      activeBorderColor: Color(0x8C4C9AFF),
      hairlineBorderWidth: 0.85,
      structuralBorderWidth: 1.0,
      cornerDecorator: AmbianceCornerDecorator.none,
      enableViewportBackdrop: false,
    ),
    radius: AmbianceRadiusSpec(
      card: 18.0,
      control: 14.0,
      pill: 24.0,
      sheet: 24.0,
      dialog: 20.0,
      badge: 10.0,
      minCardRadius: 4.0,
      maxCardRadius: 24.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: null,
      popupShadow: null,
      dialogShadow: null,
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.constellationEclipse,
      baseColor: Color(0xFF000000),
      opacity: 0.80,
      patternColor: Color(0xFFD8DCE3),
      patternOpacity: 0.24,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.obsidianOrbital,
      sliderStyle: AmbianceSliderStyle.eclipseRing,
      navIndicatorStyle: AmbianceNavIndicatorStyle.orbitalDot,
      tabStyle: AmbianceTabStyle.starlightPill,
      progressBarStyle: AmbianceProgressBarStyle.celestialFilament,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: _oledCoverFilter,
      frameBorderColor: Color(0xFF2A2D38),
      frameBorderWidth: 0.85,
      placeholderStyle: AmbiancePlaceholderStyle.oledObsidian,
      shimmerBaseColor: Color(0xFF0A0A0D),
      shimmerSecondaryColor: Color(0xFF000000),
      shimmerHighlightColor: Color(0x384C9AFF),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFF4C9AFF, // Celestial Blue
        0xFFC9A857, // Starlight Gold
        0xFFC96D86, // Nebula Rose
        0xFF4FA37C, // Deep Emerald
        0xFF8E75D6, // Twilight Violet
      ],
      highlightFillAlpha: 0.28,
      activeSearchBg: Color(0xFF4C9AFF),
      activeSearchFg: Color(0xFF001429),
      passiveSearchBg: Color(0x454C9AFF),
      ttsSoftPillBg: Color(0x334C9AFF),
      ttsFg: Color(0xFFE6EBF2),
      tableHeaderBg: Color(0xFF0E0E12),
      tableBorderColor: Color(0xFF2A2D38),
      tableZebraBg: Color(0x0AFFFFFF),
      tableBorderRadius: 14.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 360),
      exitDuration: Duration(milliseconds: 220),
      microDuration: Duration(milliseconds: 220),
      themeSwitchDuration: Duration(milliseconds: 320),
      enterCurve: Curves.easeOutQuint,
      exitCurve: Curves.easeInCubic,
      cardPressScale: 0.980,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.obsidian,
    preserveTrueBlackOled: true,
  );

  // ---------------------------------------------------------------------------
  // 6. MATCHA — Kyoto Tea House (Handmade Sage Washi & Forest Moss #2D5A43)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme matcha = AppAmbianceTheme(
    appTheme: AppTheme.matcha,
    craftTagline: 'Kyoto Washi & Forest Moss',
    nativeCornerStyle: 'organic',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.kozoWashi,
      accentSurfacePattern: AmbianceSurfacePattern.kozoWashi,
      surfaceOverlayOpacity: 0.032,
      accentSurfaceOverlayOpacity: 0.045,
      surfacePatternTint: Color(0xFF2D5A43),
      primarySurface: Color(0xFFEEF2EB),
      secondarySurface: Color(0xFFE5ECE1),
      elevatedSurface: Color(0xFFF4F7F2),
      dividerColor: Color(0xFFC4D3BD),
      borderColor: Color(0xFFC4D3BD),
      activeBorderColor: Color(0xFF2D5A43),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      cornerDecorator: AmbianceCornerDecorator.none,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 18.0,
      control: 14.0,
      pill: 24.0,
      sheet: 24.0,
      dialog: 20.0,
      badge: 10.0,
      minCardRadius: 4.0,
      maxCardRadius: 24.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x141A2E22),
          offset: Offset(0, 4),
          blurRadius: 12,
        ),
      ],
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x1F1A2E22),
          offset: Offset(0, 6),
          blurRadius: 18,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x261A2E22),
          offset: Offset(0, 10),
          blurRadius: 24,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.teaMist,
      baseColor: Color(0xFF1A2E22),
      opacity: 0.22,
      patternColor: Color(0xFFEEF2EB),
      patternOpacity: 0.10,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.bambooPebble,
      sliderStyle: AmbianceSliderStyle.reedPebble,
      navIndicatorStyle: AmbianceNavIndicatorStyle.mossTeardrop,
      tabStyle: AmbianceTabStyle.botanicalWash,
      progressBarStyle: AmbianceProgressBarStyle.organicRounded,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: _matchaCoverFilter,
      frameBorderColor: Color(0xFFC4D3BD),
      frameBorderWidth: 1.0,
      placeholderStyle: AmbiancePlaceholderStyle.matchaWashi,
      shimmerBaseColor: Color(0xFFE1EAD9),
      shimmerSecondaryColor: Color(0xFFD4E0CB),
      shimmerHighlightColor: Color(0x80F4F7F2),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFFA8C99B, // Matcha Sprout
        0xFFDFA07B, // Persimmon Clay
        0xFFE5D283, // Yuzu Tea
        0xFF8FB8C4, // River Mist
        0xFFC49BB0, // Plum Blossom
      ],
      highlightFillAlpha: 0.42,
      activeSearchBg: Color(0xFF2D5A43),
      activeSearchFg: Colors.white,
      passiveSearchBg: Color(0x66A8C99B),
      ttsSoftPillBg: Color(0x332D5A43),
      ttsFg: Color(0xFF1A2E22),
      tableHeaderBg: Color(0xFFDDE6D8),
      tableBorderColor: Color(0xFFC4D3BD),
      tableZebraBg: Color(0x0D2D5A43),
      tableBorderRadius: 12.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 380),
      exitDuration: Duration(milliseconds: 220),
      microDuration: Duration(milliseconds: 240),
      themeSwitchDuration: Duration(milliseconds: 340),
      enterCurve: Curves.easeOutCubic,
      exitCurve: Curves.easeInCubic,
      spring: SpringDescription(mass: 1.0, stiffness: 180, damping: 20),
      cardPressScale: 0.982,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.washi,
  );

  // ---------------------------------------------------------------------------
  // 7. NORD — Nordic Fjord (Polar Night Slate #242933 & Frostbite Cyan #88C0D0)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme nord = AppAmbianceTheme(
    appTheme: AppTheme.nord,
    craftTagline: 'Polar Slate & Glacial Frost',
    nativeCornerStyle: 'faceted',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.frostStipple,
      accentSurfacePattern: AmbianceSurfacePattern.frostStipple,
      surfaceOverlayOpacity: 0.028,
      accentSurfaceOverlayOpacity: 0.045,
      surfacePatternTint: Color(0xFFECEFF4),
      primarySurface: Color(0xFF2E3440),
      secondarySurface: Color(0xFF282E39),
      elevatedSurface: Color(0xFF3B4252),
      dividerColor: Color(0xFF3B4252),
      borderColor: Color(0xFF434C5E),
      activeBorderColor: Color(0xFF88C0D0),
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.25,
      topSpecularHighlightColor: Color(0x1AECEFF4), // 10% Snow Storm frost edge
      cornerDecorator: AmbianceCornerDecorator.topFrostEdge,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 12.0,
      control: 8.0,
      pill: 18.0,
      sheet: 18.0,
      dialog: 12.0,
      badge: 6.0,
      minCardRadius: 3.0,
      maxCardRadius: 18.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x38151921),
          offset: Offset(0, 4),
          blurRadius: 10,
        ),
      ],
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x52151921),
          offset: Offset(0, 8),
          blurRadius: 18,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: Color(0x66151921),
          offset: Offset(0, 10),
          blurRadius: 22,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.fjordSlate,
      baseColor: Color(0xFF161A22),
      opacity: 0.55,
      patternColor: Color(0xFF88C0D0),
      patternOpacity: 0.14,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.nordicFacet,
      sliderStyle: AmbianceSliderStyle.frostCrystal,
      navIndicatorStyle: AmbianceNavIndicatorStyle.crystalBar,
      tabStyle: AmbianceTabStyle.frostBlock,
      progressBarStyle: AmbianceProgressBarStyle.glacierGradient,
      buttonPressStyle: AmbianceButtonPressStyle.scale,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: _nordCoverFilter,
      frameBorderColor: Color(0xFF4C566A),
      frameBorderWidth: 1.0,
      showTopFrostEdge: true,
      placeholderStyle: AmbiancePlaceholderStyle.nordHorizon,
      shimmerBaseColor: Color(0xFF353C4A),
      shimmerSecondaryColor: Color(0xFF282E39),
      shimmerHighlightColor: Color(0x4588C0D0),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: <int>[
        0xFF88C0D0, // Frost Cyan
        0xFFEBCB8B, // Aurora Yellow
        0xFFA3BE8C, // Aurora Green
        0xFFBF616A, // Aurora Red
        0xFFB48EAD, // Aurora Purple
      ],
      highlightFillAlpha: 0.32,
      activeSearchBg: Color(0xFF88C0D0),
      activeSearchFg: Color(0xFF1A2B35),
      passiveSearchBg: Color(0x4DEBCB8B),
      ttsSoftPillBg: Color(0x3888C0D0),
      ttsFg: Color(0xFFECEFF4),
      tableHeaderBg: Color(0xFF3B4252),
      tableBorderColor: Color(0xFF4C566A),
      tableZebraBg: Color(0x0FECEFF4),
      tableBorderRadius: 8.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: false,
      enterDuration: Duration(milliseconds: 240),
      exitDuration: Duration(milliseconds: 150),
      microDuration: Duration(milliseconds: 150),
      themeSwitchDuration: Duration(milliseconds: 220),
      enterCurve: Curves.easeOutCubic,
      exitCurve: Curves.easeInCubic,
      cardPressScale: 0.980,
      invertOnPress: false,
    ),
    recommendedPaperTexture: BookTextures.none,
  );

  // ---------------------------------------------------------------------------
  // 8. E-INK — Kindle Carta 1300 (Preserved 0ms Monochrome Physical Paper)
  // ---------------------------------------------------------------------------
  static const AppAmbianceTheme eInk = AppAmbianceTheme(
    appTheme: AppTheme.eInk,
    craftTagline: 'Kindle Carta 1300 E-Paper',
    nativeCornerStyle: 'eink',
    surface: AmbianceSurfaceStyle(
      surfacePattern: AmbianceSurfacePattern.cartaNoise,
      accentSurfacePattern: AmbianceSurfacePattern.cartaNoise,
      surfaceOverlayOpacity: 0.045,
      accentSurfaceOverlayOpacity: 0.045,
      surfacePatternTint: Colors.black,
      primarySurface: EInkTokens.paperSurface,
      secondarySurface: EInkTokens.paperSecondary,
      elevatedSurface: EInkTokens.paperSurface,
      dividerColor: EInkTokens.hairlineInk,
      borderColor: EInkTokens.hairlineInk,
      activeBorderColor: EInkTokens.carbonInk,
      hairlineBorderWidth: 1.0,
      structuralBorderWidth: 1.5,
      cornerDecorator: AmbianceCornerDecorator.hardPrintShadow,
      enableViewportBackdrop: true,
    ),
    radius: AmbianceRadiusSpec(
      card: 2.0,
      control: 2.0,
      pill: 2.0,
      sheet: 2.0,
      dialog: 2.0,
      badge: 2.0,
      minCardRadius: 0.0,
      maxCardRadius: 2.0,
    ),
    shadows: AmbianceShadowSpec(
      cardShadow: null,
      popupShadow: <BoxShadow>[
        BoxShadow(
          color: EInkTokens.carbonInk,
          offset: Offset(3, 3),
          blurRadius: 0,
        ),
      ],
      dialogShadow: <BoxShadow>[
        BoxShadow(
          color: EInkTokens.carbonInk,
          offset: Offset(4, 4),
          blurRadius: 0,
        ),
      ],
    ),
    scrim: AmbianceScrimSpec(
      pattern: AmbianceScrimPattern.halftone,
      baseColor: EInkTokens.carbonInk,
      opacity: 0.12,
      patternColor: EInkTokens.carbonInk,
      patternOpacity: 0.18,
    ),
    controls: AmbianceControlStyle(
      switchStyle: AmbianceSwitchStyle.kindleMechanical,
      sliderStyle: AmbianceSliderStyle.kindleHardware,
      navIndicatorStyle: AmbianceNavIndicatorStyle.carbonBar,
      tabStyle: AmbianceTabStyle.kindleRule,
      progressBarStyle: AmbianceProgressBarStyle.kindleSolid,
      buttonPressStyle: AmbianceButtonPressStyle.invert,
    ),
    cover: AmbianceCoverSpec(
      coverColorFilter: EInkTokens.coverFilter,
      frameBorderColor: EInkTokens.carbonInk,
      frameBorderWidth: 1.0,
      placeholderStyle: AmbiancePlaceholderStyle.eInkCarta,
      shimmerBaseColor: EInkTokens.paperSecondary,
      shimmerSecondaryColor: EInkTokens.halftoneHighlight,
      shimmerHighlightColor: Color(0x80EAE6DF),
    ),
    highlights: AmbianceHighlightSpec(
      annotationSwatches: AnnotationColorPalette.eInkColors,
      highlightFillAlpha: 1.0,
      activeSearchBg: EInkTokens.carbonInk,
      activeSearchFg: EInkTokens.paperSurface,
      passiveSearchBg: EInkTokens.halftoneHighlight,
      passiveSearchFg: EInkTokens.carbonInk,
      ttsSoftPillBg: EInkTokens.halftoneHighlight,
      ttsFg: EInkTokens.carbonInk,
      tableHeaderBg: EInkTokens.paperSecondary,
      tableBorderColor: EInkTokens.carbonInk,
      tableZebraBg: Color(0x66D5D0C5),
      tableBorderRadius: 2.0,
    ),
    motion: AmbianceMotionSpec(
      isInstant: true,
      enterDuration: Duration.zero,
      exitDuration: Duration.zero,
      microDuration: Duration.zero,
      themeSwitchDuration: Duration.zero,
      enterCurve: Curves.linear,
      exitCurve: Curves.linear,
      cardPressScale: 1.0,
      invertOnPress: true,
    ),
    recommendedPaperTexture: BookTextures.none,
    isMonochrome: true,
  );

  /// Lookup table mapping every [AppTheme] to its canonical [AppAmbianceTheme].
  static AppAmbianceTheme forTheme(AppTheme theme) {
    switch (theme) {
      case AppTheme.ferrous:
        return ferrous;
      case AppTheme.console:
        return console;
      case AppTheme.sepia:
        return sepia;
      case AppTheme.light:
        return light;
      case AppTheme.oledMidnight:
        return oledMidnight;
      case AppTheme.matcha:
        return matcha;
      case AppTheme.nord:
        return nord;
      case AppTheme.eInk:
        return eInk;
    }
  }

  /// Safe fallback when a widget or test pumps stock [ThemeData] without
  /// registering [AppAmbianceTheme].
  static AppAmbianceTheme fallbackForBrightness(Brightness brightness) {
    return brightness == Brightness.light ? light : ferrous;
  }

  @override
  AppAmbianceTheme copyWith({
    AppTheme? appTheme,
    String? craftTagline,
    String? nativeCornerStyle,
    AmbianceSurfaceStyle? surface,
    AmbianceRadiusSpec? radius,
    AmbianceShadowSpec? shadows,
    AmbianceScrimSpec? scrim,
    AmbianceControlStyle? controls,
    AmbianceCoverSpec? cover,
    AmbianceHighlightSpec? highlights,
    AmbianceMotionSpec? motion,
    String? recommendedPaperTexture,
    bool? isMonochrome,
    bool? preserveTrueBlackOled,
  }) {
    return AppAmbianceTheme(
      appTheme: appTheme ?? this.appTheme,
      craftTagline: craftTagline ?? this.craftTagline,
      nativeCornerStyle: nativeCornerStyle ?? this.nativeCornerStyle,
      surface: surface ?? this.surface,
      radius: radius ?? this.radius,
      shadows: shadows ?? this.shadows,
      scrim: scrim ?? this.scrim,
      controls: controls ?? this.controls,
      cover: cover ?? this.cover,
      highlights: highlights ?? this.highlights,
      motion: motion ?? this.motion,
      recommendedPaperTexture:
          recommendedPaperTexture ?? this.recommendedPaperTexture,
      isMonochrome: isMonochrome ?? this.isMonochrome,
      preserveTrueBlackOled:
          preserveTrueBlackOled ?? this.preserveTrueBlackOled,
    );
  }

  @override
  AppAmbianceTheme lerp(ThemeExtension<AppAmbianceTheme>? other, double t) {
    if (other is! AppAmbianceTheme) return this;
    // E-Ink Paper enforces 0ms instant refresh: never intermediate-blend into/out of it.
    if (appTheme == AppTheme.eInk || other.appTheme == AppTheme.eInk) {
      return t >= 0.5 ? other : this;
    }
    final snapOther = t >= 0.5;
    return AppAmbianceTheme(
      appTheme: snapOther ? other.appTheme : appTheme,
      craftTagline: snapOther ? other.craftTagline : craftTagline,
      nativeCornerStyle:
          snapOther ? other.nativeCornerStyle : nativeCornerStyle,
      surface: surface.lerp(other.surface, t),
      radius: radius.lerp(other.radius, t),
      shadows: shadows.lerp(other.shadows, t),
      scrim: scrim.lerp(other.scrim, t),
      controls: snapOther ? other.controls : controls,
      cover: cover.lerp(other.cover, t),
      highlights: highlights.lerp(other.highlights, t),
      motion: snapOther ? other.motion : motion,
      recommendedPaperTexture: snapOther
          ? other.recommendedPaperTexture
          : recommendedPaperTexture,
      isMonochrome: snapOther ? other.isMonochrome : isMonochrome,
      preserveTrueBlackOled:
          snapOther ? other.preserveTrueBlackOled : preserveTrueBlackOled,
    );
  }
}

/// Safe [BuildContext] extension resolving the active [AppAmbianceTheme].
extension AppAmbianceContext on BuildContext {
  AppAmbianceTheme get ambiance {
    final theme = Theme.of(this);
    return theme.extension<AppAmbianceTheme>() ??
        AppAmbianceTheme.fallbackForBrightness(theme.brightness);
  }
}
