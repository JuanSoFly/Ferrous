import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/theme/ambiance_texture_cache.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/features/settings/theme_controller.dart';

class AppearanceScreen extends StatelessWidget {
  const AppearanceScreen({super.key});

  void _syncPaperTextureForTheme(BuildContext context, AppTheme currentTheme) {
    if (currentTheme == AppTheme.eInk) return;
    try {
      final readerRepo = context.read<ReaderThemeRepository>();
      final recommended =
          AppAmbianceTheme.forTheme(currentTheme).recommendedPaperTexture;
      if (readerRepo.config.paperTexture != recommended) {
        readerRepo.updateConfig(
          readerRepo.config.copyWith(paperTexture: recommended),
        );
      }
    } catch (_) {
      // Isolated widget tests may omit ReaderThemeRepository.
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentTheme = context.watch<AppTheme>();
    final themeController = context.read<ThemeController>();
    final dimensionState = context.watch<DimensionState>();
    final dimensionController = context.read<DimensionController>();
    final theme = Theme.of(context);
    final ambiance = context.ambiance;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Appearance & Style'),
      ),
      body: AmbianceViewportBackdrop(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          children: [
            // ==========================================
            // 1. APP DIMENSIONS SECTION
            // ==========================================
            const AmbianceSectionHeader(
              icon: Icons.layers_outlined,
              title: 'Layout Dimensions',
              subtitle:
                  'Change the spatial structure, navigation placement, icon pack, and card geometry.',
            ),

            // Auto-Sync Switch Card
            AmbianceSurfaceCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              backgroundColor: ambiance.isEInk
                  ? EInkTokens.paperSurface
                  : ambiance.surface.primarySurface,
              borderColor: ambiance.isEInk
                  ? EInkTokens.carbonInk
                  : ambiance.surface.borderColor,
              borderWidth: ambiance.isEInk
                  ? 1.5
                  : ambiance.surface.hairlineBorderWidth,
              onTap: () {
                final next = !dimensionState.autoSyncWithTheme;
                HapticFeedback.lightImpact();
                dimensionController.setAutoSync(next);
                if (next) {
                  dimensionController.onThemeChanged(
                    currentTheme,
                    isUserInitiated: true,
                  );
                  _syncPaperTextureForTheme(context, currentTheme);
                }
              },
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Auto-Sync Dimension with Theme',
                          style: (theme.textTheme.titleSmall ??
                                  const TextStyle())
                              .copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: ambiance.isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          dimensionState.autoSyncWithTheme
                              ? 'Themes automatically pair their matching layout style & paper feel.'
                              : 'Independent: mix and match any color theme with any layout style.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: ambiance.isEInk
                                ? EInkTokens.secondaryInk
                                : theme.colorScheme.onSurface
                                    .withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  AmbianceSwitch(
                    value: dimensionState.autoSyncWithTheme,
                    semanticsLabel: 'Auto-Sync Dimension with Theme',
                    onChanged: (enabled) {
                      dimensionController.setAutoSync(enabled);
                      if (enabled) {
                        dimensionController.onThemeChanged(
                          currentTheme,
                          isUserInitiated: true,
                        );
                        _syncPaperTextureForTheme(context, currentTheme);
                      }
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Dimension Options
            ...AppDimension.values.map((dim) {
              final config = DimensionConfig.forDimension(dim);
              return _DimensionOption(
                dimension: dim,
                config: config,
                currentDimension: dimensionState.dimension,
                onTap: () {
                  HapticFeedback.selectionClick();
                  dimensionController.setDimension(dim);
                },
              );
            }),

            const SizedBox(height: 16),
            const AmbianceDivider(),
            const SizedBox(height: 20),

            // ==========================================
            // 2. COLOR PALETTE & AMBIANCE SECTION
            // ==========================================
            const AmbianceSectionHeader(
              icon: Icons.palette_outlined,
              title: 'Color Palette & Ambiance',
              subtitle:
                  'Each palette carries its own tactile surface craft, controls, highlight swatches, and motion language.',
            ),

            _ThemeOption(
              title: 'Ferrous (Default)',
              description: 'Forged cast iron with molten copper accents.',
              theme: AppTheme.ferrous,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.ferrous),
            ),
            _ThemeOption(
              title: 'Console',
              description: 'Phosphor CRT terminal. Vector green & monospace.',
              theme: AppTheme.console,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.console),
            ),
            _ThemeOption(
              title: 'Sepia',
              description: 'Antiquarian rag paper & letterpress umber.',
              theme: AppTheme.sepia,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.sepia),
            ),
            _ThemeOption(
              title: 'Light',
              description: 'Swiss architectural studio with blueprint cobalt.',
              theme: AppTheme.light,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.light),
            ),
            _ThemeOption(
              title: 'OLED Midnight',
              description: 'True 0-nit pitch black & starlight celestial blue.',
              theme: AppTheme.oledMidnight,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.oledMidnight),
            ),
            _ThemeOption(
              title: 'Matcha',
              description: 'Kyoto sage washi paper with deep forest moss ink.',
              theme: AppTheme.matcha,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.matcha),
            ),
            _ThemeOption(
              title: 'Nord Arctic',
              description: 'Polar Night slates with frostbite cyan & snow edge.',
              theme: AppTheme.nord,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.nord),
            ),
            _ThemeOption(
              title: 'E-Ink Paper',
              description: 'Distraction-free Kindle Carta 1300 monochrome.',
              theme: AppTheme.eInk,
              currentTheme: currentTheme,
              onTap: () => themeController.setTheme(AppTheme.eInk),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// DIMENSION OPTION WIDGET
// =============================================================================
class _DimensionOption extends StatelessWidget {
  final AppDimension dimension;
  final DimensionConfig config;
  final AppDimension currentDimension;
  final VoidCallback onTap;

  const _DimensionOption({
    required this.dimension,
    required this.config,
    required this.currentDimension,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isSelected = dimension == currentDimension;
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

    return AmbianceSurfaceCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      isSelected: isSelected,
      onTap: onTap,
      child: Row(
        children: [
          _buildSpatialPreview(theme, ambiance, config, isSelected),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      config.name,
                      style: (theme.textTheme.titleSmall ?? const TextStyle())
                          .copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        fontFamily: ambiance.isEInk
                            ? null
                            : (config.isMonospace
                                ? 'monospace'
                                : (config.isSerif ? 'serif' : null)),
                        color: ambiance.isEInk
                            ? EInkTokens.carbonInk
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                    AmbianceBadge(
                      label: config.badge,
                      isHighlighted: isSelected,
                      compact: true,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  config.subtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: ambiance.isEInk
                        ? EInkTokens.secondaryInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isSelected)
            AmbianceSelectionCheckbox(
              isSelected: true,
              ambianceOverride: ambiance,
            )
          else
            Icon(
              Icons.chevron_right,
              size: 18,
              color: primary.withValues(alpha: 0.35),
            ),
        ],
      ),
    );
  }

  Widget _buildSpatialPreview(
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
    bool isSelected,
  ) {
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final onSurface =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final previewRadius = ambiance.radius.resolveWithDimension(6.0);

    return Container(
      width: 44,
      height: 58,
      decoration: BoxDecoration(
        color: ambiance.surface.secondarySurface,
        borderRadius: BorderRadius.circular(previewRadius),
        border: Border.all(
          color: isSelected ? primary : ambiance.surface.borderColor,
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      padding: const EdgeInsets.all(3),
      child: Column(
        children: [
          if (config.navStyle == DimensionNavStyle.topTerminalHud)
            Container(
              height: 6,
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 3),
              color: primary,
            )
          else
            Container(
              height: 4,
              width: 18,
              margin: const EdgeInsets.only(bottom: 3),
              decoration: BoxDecoration(
                color: onSurface.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: isSelected
                          ? primary.withValues(alpha: 0.25)
                          : onSurface.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(
                        config.cardRadius <= 0 ? 0 : 3,
                      ),
                      border: config.cardBorderWidth > 1
                          ? Border.all(
                              color: primary.withValues(alpha: 0.4),
                              width: 0.8,
                            )
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: isSelected
                          ? primary.withValues(alpha: 0.25)
                          : onSurface.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(
                        config.cardRadius <= 0 ? 0 : 3,
                      ),
                      border: config.cardBorderWidth > 1
                          ? Border.all(
                              color: primary.withValues(alpha: 0.4),
                              width: 0.8,
                            )
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (config.navStyle == DimensionNavStyle.floatingIslandDock)
            Container(
              height: 6,
              width: 32,
              margin: const EdgeInsets.only(top: 3, bottom: 1),
              decoration: BoxDecoration(
                color: primary,
                borderRadius: BorderRadius.circular(4),
              ),
            )
          else if (config.navStyle == DimensionNavStyle.bottomStandard)
            Container(
              height: 5,
              width: double.infinity,
              margin: const EdgeInsets.only(top: 3),
              color: primary,
            )
          else if (config.navStyle == DimensionNavStyle.compactRibbon)
            Container(
              height: 3,
              width: double.infinity,
              margin: const EdgeInsets.only(top: 3),
              decoration: BoxDecoration(
                color: primary,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
        ],
      ),
    );
  }
}

// =============================================================================
// INTERACTIVE THEME SHOWCASE CARD (Own Ambiance Craft + One-Shot Reveal)
// =============================================================================
class _ThemeOption extends StatefulWidget {
  final String title;
  final String description;
  final AppTheme theme;
  final AppTheme currentTheme;
  final VoidCallback onTap;

  const _ThemeOption({
    required this.title,
    required this.description,
    required this.theme,
    required this.currentTheme,
    required this.onTap,
  });

  @override
  State<_ThemeOption> createState() => _ThemeOptionState();
}

class _ThemeOptionState extends State<_ThemeOption>
    with SingleTickerProviderStateMixin {
  late final AnimationController _revealController;

  @override
  void initState() {
    super.initState();
    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    );
  }

  @override
  void dispose() {
    _revealController.dispose();
    super.dispose();
  }

  void _handleTap() {
    final targetAmbiance = AppAmbianceTheme.forTheme(widget.theme);
    final disableMotion = targetAmbiance.motion.shouldDisableMotion(context) ||
        MediaQuery.disableAnimationsOf(context);
    if (!disableMotion) {
      _revealController.forward(from: 0.0);
    }
    HapticFeedback.selectionClick();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final bool isSelected = widget.theme == widget.currentTheme;
    final ThemeData cardThemeData = AppThemes.themeData[widget.theme]!;
    final AppAmbianceTheme cardAmbiance = AppAmbianceTheme.forTheme(widget.theme);
    final Color primary = cardThemeData.colorScheme.primary;
    final Color onSurface = cardThemeData.colorScheme.onSurface;
    final double cardRadius = cardAmbiance.radius.card;
    final BorderRadius borderRadius = BorderRadius.circular(cardRadius);

    final Color bg = cardAmbiance.preserveTrueBlackOled
        ? Colors.black
        : (isSelected
            ? Color.alphaBlend(
                primary.withValues(alpha: cardAmbiance.isEInk ? 0.0 : 0.07),
                cardAmbiance.isEInk
                    ? EInkTokens.paperSecondary
                    : cardAmbiance.surface.primarySurface,
              )
            : cardAmbiance.surface.primarySurface);

    final Color borderColor = isSelected
        ? cardAmbiance.surface.activeBorderColor
        : cardAmbiance.surface.borderColor;
    final double borderWidth = isSelected
        ? (cardAmbiance.isEInk ? 2.0 : 1.75)
        : cardAmbiance.surface.hairlineBorderWidth;

    final cardContent = Padding(
      padding: const EdgeInsets.all(14.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _buildCraftSwatch(cardThemeData, cardAmbiance),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.title,
                            style: (cardThemeData.textTheme.titleMedium ??
                                    const TextStyle())
                                .copyWith(
                              fontWeight: FontWeight.bold,
                              fontSize: 15.5,
                              color: onSurface,
                            ),
                          ),
                        ),
                        if (isSelected)
                          AmbianceSelectionCheckbox(
                            isSelected: true,
                            ambianceOverride: cardAmbiance,
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      widget.description,
                      style: (cardThemeData.textTheme.bodyMedium ??
                              const TextStyle())
                          .copyWith(
                        fontSize: 12,
                        color: onSurface.withValues(alpha: 0.74),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Signature craft strip: 5 curated highlight swatches + mini progress + mini switch
          Row(
            children: [
              // 5 curated highlight swatch dots
              for (final swatchArgb in cardAmbiance.highlights.annotationSwatches)
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(right: 4),
                  decoration: BoxDecoration(
                    color: Color(swatchArgb),
                    shape: cardAmbiance.isEInk ||
                            widget.theme == AppTheme.console
                        ? BoxShape.rectangle
                        : BoxShape.circle,
                    borderRadius: cardAmbiance.isEInk ||
                            widget.theme == AppTheme.console
                        ? BorderRadius.circular(1.5)
                        : null,
                    border: Border.all(
                      color: onSurface.withValues(alpha: 0.25),
                      width: 0.6,
                    ),
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: AmbianceProgressBar(
                  progress: isSelected ? 0.78 : 0.52,
                  ambianceOverride: cardAmbiance,
                ),
              ),
              const SizedBox(width: 10),
              ExcludeSemantics(
                child: IgnorePointer(
                  child: Transform.scale(
                    scale: 0.72,
                    alignment: Alignment.centerRight,
                    child: AmbianceSwitch(
                      value: isSelected,
                      onChanged: (_) {},
                      ambianceOverride: cardAmbiance,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return Theme(
      data: cardThemeData,
      child: AnimatedBuilder(
        animation: _revealController,
        child: cardContent,
        builder: (context, child) {
          final double t = _revealController.value;
          // Subtle one-shot pulse on selection (returns cleanly to 1.0)
          final double scale = t == 0.0 || t == 1.0
              ? 1.0
              : 1.0 + (0.018 * (1.0 - (2.0 * t - 1.0).abs()));
          final double sweepAlpha =
              t == 0.0 || t == 1.0 ? 0.0 : (1.0 - t) * 0.22;

          return Transform.scale(
            scale: scale,
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: borderRadius,
                border: Border.all(color: borderColor, width: borderWidth),
                boxShadow: cardAmbiance.isEInk && isSelected
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: EInkTokens.carbonInk,
                          offset: Offset(3, 3),
                          blurRadius: 0,
                        ),
                      ]
                    : cardAmbiance.shadows.cardShadow,
              ),
              child: ClipRRect(
                borderRadius: borderRadius,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _handleTap,
                    borderRadius: borderRadius,
                    splashColor: cardAmbiance.isEInk
                        ? Colors.transparent
                        : primary.withValues(alpha: 0.12),
                    highlightColor: cardAmbiance.isEInk
                        ? EInkTokens.carbonInk.withValues(alpha: 0.08)
                        : primary.withValues(alpha: 0.06),
                    child: Stack(
                      fit: StackFit.passthrough,
                      children: [
                        // Procedural material texture preview (uses accent pattern so Light shows blueprint dots & OLED shows constellation specks!)
                        if (cardAmbiance.surface.accentSurfacePattern !=
                                AmbianceSurfacePattern.none &&
                            cardAmbiance.surface.accentSurfaceOverlayOpacity >
                                0)
                          Positioned.fill(
                            child: AmbianceSurfaceOverlay(
                              pattern: cardAmbiance.surface.accentSurfacePattern,
                              opacity:
                                  cardAmbiance.surface.accentSurfaceOverlayOpacity,
                              tintColor: cardAmbiance.surface.surfacePatternTint,
                            ),
                          ),
                        // One-shot selection sweep highlight (zero idle ticks)
                        if (sweepAlpha > 0)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: <Color>[
                                      Colors.transparent,
                                      primary.withValues(alpha: sweepAlpha),
                                      Colors.transparent,
                                    ],
                                    stops: const <double>[0.0, 0.5, 1.0],
                                    begin: Alignment(-1.6 + t * 3.2, -0.3),
                                    end: Alignment(-0.4 + t * 3.2, 0.3),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        child!,
                        // Theme's signature corner/edge decorator
                        if (cardAmbiance.surface.cornerDecorator !=
                                AmbianceCornerDecorator.none &&
                            cardAmbiance.surface.cornerDecorator !=
                                AmbianceCornerDecorator.hardPrintShadow)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: AmbianceCornerDecoratorPainter(
                                  decorator:
                                      cardAmbiance.surface.cornerDecorator,
                                  accentColor: isSelected
                                      ? cardAmbiance.surface.activeBorderColor
                                      : cardAmbiance.surface.borderColor,
                                  secondaryColor: cardAmbiance
                                          .surface.topSpecularHighlightColor ??
                                      cardAmbiance.surface.borderColor,
                                  radius: cardRadius,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCraftSwatch(
    ThemeData themeData,
    AppAmbianceTheme cardAmbiance,
  ) {
    final bg = themeData.scaffoldBackgroundColor;
    final primary = themeData.colorScheme.primary;
    final midColor = cardAmbiance.surface.secondarySurface;
    final bool sharp =
        cardAmbiance.isEInk || cardAmbiance.appTheme == AppTheme.console;

    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        shape: sharp ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: sharp ? BorderRadius.circular(2) : null,
        color: bg,
        border: Border.all(
          color: cardAmbiance.surface.activeBorderColor.withValues(alpha: 0.7),
          width: cardAmbiance.surface.structuralBorderWidth,
        ),
      ),
      child: Center(
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: sharp ? BoxShape.rectangle : BoxShape.circle,
            borderRadius: sharp ? BorderRadius.circular(2) : null,
            color: midColor,
            border: Border.all(
              color: cardAmbiance.surface.borderColor,
              width: 0.8,
            ),
          ),
          child: Center(
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                shape: sharp ? BoxShape.rectangle : BoxShape.circle,
                borderRadius: sharp ? BorderRadius.circular(1) : null,
                color: primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
