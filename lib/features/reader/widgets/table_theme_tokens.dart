import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';

/// Unified visual tokens for tables, callout boxes, `HtmlTableViewer`, and
/// `TableFullScreenViewer` across E-Ink Paper, Paper Textures, and App Themes.
class TableThemeTokens {
  final Color cardBackground;
  final Color headerBackground;
  final Color? zebraBackground;
  final Color cellBorderColor;
  final Color outerBorderColor;
  final double cellBorderWidth;
  final double outerBorderWidth;
  final Color textColor;
  final Color secondaryTextColor;
  final Color accentColor;
  final double borderRadius;
  final double elevation;
  final Duration motionDuration;
  final bool isEInk;
  final bool isDarkSurface;

  const TableThemeTokens({
    required this.cardBackground,
    required this.headerBackground,
    required this.zebraBackground,
    required this.cellBorderColor,
    required this.outerBorderColor,
    required this.cellBorderWidth,
    required this.outerBorderWidth,
    required this.textColor,
    required this.secondaryTextColor,
    required this.accentColor,
    required this.borderRadius,
    required this.elevation,
    required this.motionDuration,
    required this.isEInk,
    required this.isDarkSurface,
  });

  /// Resolves table theme tokens from the active reader surface mode.
  static TableThemeTokens resolve(
    BuildContext context,
    ReaderThemeConfig themeConfig, {
    required bool isEInk,
  }) {
    if (isEInk) {
      return const TableThemeTokens(
        cardBackground: EInkTokens.paperSurface,
        headerBackground: EInkTokens.paperSecondary,
        zebraBackground: null,
        cellBorderColor: EInkTokens.hairlineInk,
        outerBorderColor: EInkTokens.carbonInk,
        cellBorderWidth: 0.75,
        outerBorderWidth: 1.0,
        textColor: EInkTokens.carbonInk,
        secondaryTextColor: EInkTokens.secondaryInk,
        accentColor: EInkTokens.carbonInk,
        borderRadius: 2.0,
        elevation: 0.0,
        motionDuration: Duration.zero,
        isEInk: true,
        isDarkSurface: false,
      );
    }

    if (themeConfig.paperTexture != BookTextures.none) {
      final texture = BookTextures.getById(themeConfig.paperTexture);
      return TableThemeTokens(
        cardBackground: texture.baseColor,
        headerBackground: texture.textColor.withValues(alpha: 0.07),
        zebraBackground: texture.textColor.withValues(alpha: 0.03),
        cellBorderColor: texture.textColor.withValues(alpha: 0.20),
        outerBorderColor: texture.textColor.withValues(alpha: 0.28),
        cellBorderWidth: 0.75,
        outerBorderWidth: 1.0,
        textColor: texture.textColor,
        secondaryTextColor: texture.secondaryTextColor,
        accentColor: texture.textColor,
        borderRadius: 8.0,
        elevation: 0.0,
        motionDuration: const Duration(milliseconds: 200),
        isEInk: false,
        isDarkSurface: texture.isDark,
      );
    }

    final colorScheme = Theme.of(context).colorScheme;
    return TableThemeTokens(
      cardBackground: colorScheme.surface,
      headerBackground: colorScheme.surfaceContainerHigh,
      zebraBackground: colorScheme.surfaceContainerLowest,
      cellBorderColor: colorScheme.outlineVariant,
      outerBorderColor: colorScheme.outlineVariant,
      cellBorderWidth: 0.75,
      outerBorderWidth: 1.0,
      textColor: colorScheme.onSurface,
      secondaryTextColor: colorScheme.onSurfaceVariant,
      accentColor: colorScheme.primary,
      borderRadius: 8.0,
      elevation: 0.0,
      motionDuration: const Duration(milliseconds: 200),
      isEInk: false,
      isDarkSurface: colorScheme.brightness == Brightness.dark,
    );
  }
}
