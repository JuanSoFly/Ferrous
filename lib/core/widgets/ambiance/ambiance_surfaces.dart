import 'dart:ui' show ClipOp;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/ambiance_texture_cache.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/features/library/widgets/kindle_book_action_sheet.dart';
import 'package:ferrous/features/settings/app_themes.dart';

// =============================================================================
// 1. ZERO-ALLOCATION CORNER & EDGE DECORATOR PAINTER
// =============================================================================

/// Paints theme-signature edge and corner craftsmanship on cards, sheets, and
/// dialogs (`console` terminal brackets, `sepia` double editorial rule, `nord`
/// top snow-frost specular hairline) with zero per-frame allocations.
class AmbianceCornerDecoratorPainter extends CustomPainter {
  final AmbianceCornerDecorator decorator;
  final Color accentColor;
  final Color secondaryColor;
  final double radius;
  final double bracketLength;

  static final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.square;

  const AmbianceCornerDecoratorPainter({
    required this.decorator,
    required this.accentColor,
    required this.secondaryColor,
    required this.radius,
    this.bracketLength = 8.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;

    switch (decorator) {
      case AmbianceCornerDecorator.terminalBrackets:
        final double l = bracketLength.clamp(4.0, size.shortestSide * 0.25);
        _strokePaint
          ..color = accentColor
          ..strokeWidth = 1.5;
        // Top-left ┌
        canvas.drawLine(const Offset(0.75, 0.75), Offset(l, 0.75), _strokePaint);
        canvas.drawLine(const Offset(0.75, 0.75), Offset(0.75, l), _strokePaint);
        // Top-right ┐
        canvas.drawLine(
          Offset(size.width - l, 0.75),
          Offset(size.width - 0.75, 0.75),
          _strokePaint,
        );
        canvas.drawLine(
          Offset(size.width - 0.75, 0.75),
          Offset(size.width - 0.75, l),
          _strokePaint,
        );
        // Bottom-left └
        canvas.drawLine(
          Offset(0.75, size.height - l),
          Offset(0.75, size.height - 0.75),
          _strokePaint,
        );
        canvas.drawLine(
          Offset(0.75, size.height - 0.75),
          Offset(l, size.height - 0.75),
          _strokePaint,
        );
        // Bottom-right ┘
        canvas.drawLine(
          Offset(size.width - l, size.height - 0.75),
          Offset(size.width - 0.75, size.height - 0.75),
          _strokePaint,
        );
        canvas.drawLine(
          Offset(size.width - 0.75, size.height - l),
          Offset(size.width - 0.75, size.height - 0.75),
          _strokePaint,
        );
        break;

      case AmbianceCornerDecorator.doubleEditorialRule:
        // Classic letterpress inset double-hairline rule
        _strokePaint
          ..color = secondaryColor.withValues(alpha: 0.75)
          ..strokeWidth = 0.75;
        final insetRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(3.5, 3.5, size.width - 7.0, size.height - 7.0),
          Radius.circular((radius - 3.0).clamp(0.0, 24.0)),
        );
        canvas.drawRRect(insetRect, _strokePaint);
        break;

      case AmbianceCornerDecorator.topFrostEdge:
        // 1px Snow Storm specular frost edge along the top rim (zero blur cost)
        _strokePaint
          ..color = secondaryColor
          ..strokeWidth = 1.0;
        final double inset = radius.clamp(2.0, size.width * 0.25);
        canvas.drawLine(
          Offset(inset, 1.0),
          Offset(size.width - inset, 1.0),
          _strokePaint,
        );
        break;

      case AmbianceCornerDecorator.none:
      case AmbianceCornerDecorator.hardPrintShadow:
        break;
    }
  }

  @override
  bool shouldRepaint(covariant AmbianceCornerDecoratorPainter oldDelegate) =>
      oldDelegate.decorator != decorator ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.secondaryColor != secondaryColor ||
      oldDelegate.radius != radius ||
      oldDelegate.bracketLength != bracketLength;
}

// =============================================================================
// 2. TACTILE PRESS FEEDBACK & SURFACE CARD
// =============================================================================

/// Event-driven press feedback wrapper: applies subtle weighted scale press
/// (`ambiance.motion.cardPressScale`) on animated themes and instant `0ms`
/// static behavior on E-Ink or when reduced motion is enabled. Zero idle tickers.
class AmbianceTapFeedback extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius? borderRadius;
  final AppAmbianceTheme? ambianceOverride;

  const AmbianceTapFeedback({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
    this.ambianceOverride,
  });

  @override
  State<AmbianceTapFeedback> createState() => _AmbianceTapFeedbackState();
}

class _AmbianceTapFeedbackState extends State<AmbianceTapFeedback> {
  bool _pressed = false;

  void _handleHighlightChanged(bool highlighted) {
    if (_pressed != highlighted) {
      setState(() => _pressed = highlighted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ambiance = widget.ambianceOverride ?? context.ambiance;
    final interactive = widget.onTap != null || widget.onLongPress != null;
    if (!interactive) return widget.child;

    final bool disableMotion = ambiance.motion.shouldDisableMotion(context);
    final double targetScale =
        (_pressed && !disableMotion) ? ambiance.motion.cardPressScale : 1.0;

    return AnimatedScale(
      scale: targetScale,
      duration: ambiance.motion.effectiveDuration(
        context,
        const Duration(milliseconds: 95),
      ),
      curve: Curves.easeOut,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onHighlightChanged: _handleHighlightChanged,
          borderRadius: widget.borderRadius ??
              BorderRadius.circular(ambiance.radius.card),
          splashColor: ambiance.isEInk
              ? Colors.transparent
              : Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
          highlightColor: ambiance.isEInk
              ? EInkTokens.carbonInk.withValues(alpha: 0.08)
              : Theme.of(context).colorScheme.primary.withValues(alpha: 0.05),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Outer press-scale wrapper used by [AmbianceSurfaceCard] so the entire card
/// box (background, border, shadow, corner decorator, and content) depresses
/// together, driven by the inner [InkWell.onHighlightChanged] so scrolling or
/// dragging off a card automatically releases the press via the gesture arena.
class _AmbianceCardPressScale extends StatefulWidget {
  final Widget Function(ValueChanged<bool> onHighlightChanged) builder;
  final bool disableMotion;
  final double pressScale;
  final Duration duration;

  const _AmbianceCardPressScale({
    required this.builder,
    required this.disableMotion,
    required this.pressScale,
    required this.duration,
  });

  @override
  State<_AmbianceCardPressScale> createState() => _AmbianceCardPressScaleState();
}

class _AmbianceCardPressScaleState extends State<_AmbianceCardPressScale> {
  bool _pressed = false;

  void _handleHighlightChanged(bool highlighted) {
    if (_pressed != highlighted) {
      setState(() => _pressed = highlighted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final double targetScale =
        (_pressed && !widget.disableMotion) ? widget.pressScale : 1.0;
    return AnimatedScale(
      scale: targetScale,
      duration: widget.duration,
      curve: Curves.easeOut,
      child: widget.builder(_handleHighlightChanged),
    );
  }
}

/// Unified theme-crafted surface card absorbing repetitive per-screen `isEInk`
/// decorations, borders, corner decorators, and tap micro-physics.
class AmbianceSurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool isSelected;
  final double? dimensionRadius;
  final bool showCornerDecorator;
  final bool showShadow;
  final bool enableAccentTexture;
  final Color? backgroundColor;
  final Color? borderColor;
  final double? borderWidth;
  final AppAmbianceTheme? ambianceOverride;

  const AmbianceSurfaceCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.onTap,
    this.onLongPress,
    this.isSelected = false,
    this.dimensionRadius,
    this.showCornerDecorator = true,
    this.showShadow = false,
    this.enableAccentTexture = false,
    this.backgroundColor,
    this.borderColor,
    this.borderWidth,
    this.ambianceOverride,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = ambianceOverride ?? context.ambiance;
    final double resolvedRadius = dimensionRadius != null
        ? ambiance.radius.resolveWithDimension(dimensionRadius!)
        : ambiance.radius.card;
    final BorderRadius borderRadius = BorderRadius.circular(resolvedRadius);

    final Color effectiveBg = backgroundColor ??
        (isSelected
            ? Color.alphaBlend(
                theme.colorScheme.primary.withValues(
                  alpha: ambiance.isEInk ? 0.0 : 0.09,
                ),
                ambiance.isEInk
                    ? EInkTokens.paperSecondary
                    : ambiance.surface.primarySurface,
              )
            : ambiance.surface.primarySurface);

    final Color effectiveBorder = borderColor ??
        (isSelected
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);
    final double effectiveBorderWidth = borderWidth ??
        (isSelected
            ? ambiance.surface.structuralBorderWidth + 0.5
            : ambiance.surface.hairlineBorderWidth);

    final bool interactive = onTap != null || onLongPress != null;
    final Widget paddedChild = padding != null
        ? Padding(padding: padding!, child: child)
        : child;

    final bool shouldPaintDecorator = showCornerDecorator &&
        (ambiance.surface.cornerDecorator ==
                AmbianceCornerDecorator.terminalBrackets ||
            ambiance.surface.cornerDecorator ==
                AmbianceCornerDecorator.topFrostEdge ||
            (ambiance.surface.cornerDecorator ==
                    AmbianceCornerDecorator.doubleEditorialRule &&
                isSelected));

    final Color decoratorSecondary =
        ambiance.surface.topSpecularHighlightColor ??
            ambiance.surface.borderColor;

    Widget buildCardBox(ValueChanged<bool>? onHighlightChanged) {
      final Widget content = interactive
          ? InkWell(
              onTap: onTap,
              onLongPress: onLongPress,
              onHighlightChanged: onHighlightChanged,
              borderRadius: borderRadius,
              splashColor: ambiance.isEInk
                  ? Colors.transparent
                  : theme.colorScheme.primary.withValues(alpha: 0.10),
              highlightColor: ambiance.isEInk
                  ? EInkTokens.carbonInk.withValues(alpha: 0.08)
                  : theme.colorScheme.primary.withValues(alpha: 0.05),
              child: paddedChild,
            )
          : paddedChild;

      return Container(
        decoration: BoxDecoration(
          color: effectiveBg,
          borderRadius: borderRadius,
          border: Border.all(
            color: effectiveBorder,
            width: effectiveBorderWidth,
          ),
          boxShadow: showShadow ? ambiance.shadows.cardShadow : null,
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              if (enableAccentTexture &&
                  ambiance.surface.accentSurfacePattern !=
                      AmbianceSurfacePattern.none &&
                  ambiance.surface.accentSurfaceOverlayOpacity > 0)
                Positioned.fill(
                  child: AmbianceSurfaceOverlay(
                    pattern: ambiance.surface.accentSurfacePattern,
                    opacity: ambiance.surface.accentSurfaceOverlayOpacity,
                    tintColor: ambiance.surface.surfacePatternTint,
                  ),
                ),
              Material(
                type: MaterialType.transparency,
                child: content,
              ),
              if (shouldPaintDecorator)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: AmbianceCornerDecoratorPainter(
                        decorator: ambiance.surface.cornerDecorator,
                        accentColor: isSelected
                            ? ambiance.surface.activeBorderColor
                            : ambiance.surface.borderColor,
                        secondaryColor: decoratorSecondary,
                        radius: resolvedRadius,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    Widget card = interactive
        ? _AmbianceCardPressScale(
            disableMotion: ambiance.motion.shouldDisableMotion(context),
            pressScale: ambiance.motion.cardPressScale,
            duration: ambiance.motion.effectiveDuration(
              context,
              const Duration(milliseconds: 95),
            ),
            builder: buildCardBox,
          )
        : buildCardBox(null);

    if (margin != null) {
      card = Padding(padding: margin!, child: card);
    }

    return card;
  }
}

// =============================================================================
// 3. SETTINGS INSET GROUP, SECTION HEADER, DIVIDER & VIEWPORT BACKDROP
// =============================================================================

/// Shared grouped settings container with theme-native border, corner craft,
/// and crisp hairline separators between children.
class AmbianceInsetGroup extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsetsGeometry? margin;
  final bool showCornerDecorator;

  const AmbianceInsetGroup({
    super.key,
    required this.children,
    this.margin,
    this.showCornerDecorator = true,
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    final separated = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      separated.add(children[i]);
      if (i < children.length - 1) {
        separated.add(
          Divider(
            height: 1,
            thickness: ambiance.surface.hairlineBorderWidth,
            indent: ambiance.isEInk ? 0 : 16,
            endIndent: ambiance.isEInk ? 0 : 16,
            color: ambiance.surface.dividerColor,
          ),
        );
      }
    }

    return AmbianceSurfaceCard(
      margin: margin,
      showCornerDecorator: showCornerDecorator,
      backgroundColor: ambiance.isEInk
          ? EInkTokens.paperSurface
          : ambiance.surface.primarySurface,
      borderColor: ambiance.isEInk
          ? EInkTokens.carbonInk
          : ambiance.surface.borderColor,
      borderWidth: ambiance.isEInk
          ? 1.5
          : ambiance.surface.hairlineBorderWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: separated,
      ),
    );
  }
}

/// Shared section header used across Settings, Backup, Locations, and Reminders.
class AmbianceSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData? icon;
  final EdgeInsetsGeometry padding;

  const AmbianceSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.padding = const EdgeInsets.only(bottom: 10),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool isConsole = ambiance.appTheme == AppTheme.console;
    final String displayTitle =
        isConsole ? '// ${title.toUpperCase()}' : title;

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 18,
                  color: ambiance.isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  displayTitle,
                  style: (theme.textTheme.titleMedium ?? const TextStyle())
                      .copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: isConsole ? 14 : 16,
                    letterSpacing: isConsole ? 0.6 : -0.1,
                    color: ambiance.isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              subtitle!,
              style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                fontSize: 12,
                color: ambiance.isEInk
                    ? EInkTokens.secondaryInk
                    : theme.colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Theme-native hairline divider.
class AmbianceDivider extends StatelessWidget {
  final double height;
  final double indent;
  final double endIndent;

  const AmbianceDivider({
    super.key,
    this.height = 1,
    this.indent = 0,
    this.endIndent = 0,
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    return Divider(
      height: height,
      thickness: ambiance.surface.hairlineBorderWidth,
      indent: indent,
      endIndent: endIndent,
      color: ambiance.surface.dividerColor,
    );
  }
}

/// Lightweight backdrop placing the active theme's O(1) GPU-tiled surface
/// grain behind non-image screens (`AppShell`, Settings sub-screens, etc.).
///
/// Automatically short-circuits directly to [child] on `oledMidnight` (true
/// 0-nit `#000000` preservation) and `light` scrolling lists.
class AmbianceViewportBackdrop extends StatelessWidget {
  final Widget child;
  final bool useAccentPattern;

  const AmbianceViewportBackdrop({
    super.key,
    required this.child,
    this.useAccentPattern = false,
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    final pattern = useAccentPattern
        ? ambiance.surface.accentSurfacePattern
        : ambiance.surface.surfacePattern;
    final opacity = useAccentPattern
        ? ambiance.surface.accentSurfaceOverlayOpacity
        : ambiance.surface.surfaceOverlayOpacity;

    if (!useAccentPattern && !ambiance.surface.enableViewportBackdrop) {
      return child;
    }
    if (pattern == AmbianceSurfacePattern.none || opacity <= 0.0) {
      return child;
    }

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: AmbianceSurfaceOverlay(
            pattern: pattern,
            opacity: opacity,
            tintColor: ambiance.surface.surfacePatternTint,
          ),
        ),
        child,
      ],
    );
  }
}

// =============================================================================
// 4. MODAL SHEETS & DIALOGS — Custom Scrims & Asymmetric Motion
// =============================================================================

/// Shared sheet container applying each theme's top corner radius, border,
/// drag handle, and edge decorator.
class AmbianceSheetFrame extends StatelessWidget {
  final Widget child;
  final bool showDragHandle;
  final EdgeInsetsGeometry? padding;

  const AmbianceSheetFrame({
    super.key,
    required this.child,
    this.showDragHandle = true,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    final double r = ambiance.radius.sheet;
    final BorderRadius topRadius = BorderRadius.vertical(top: Radius.circular(r));
    final bool isEInk = ambiance.isEInk;
    final Color bg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.surface.primarySurface;
    final Color borderColor = isEInk
        ? EInkTokens.carbonInk
        : ambiance.surface.borderColor;

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: topRadius,
        border: Border(
          top: BorderSide(
            color: borderColor,
            width: isEInk ? 2.0 : ambiance.surface.structuralBorderWidth,
          ),
          left: BorderSide(
            color: borderColor,
            width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          ),
          right: BorderSide(
            color: borderColor,
            width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          ),
        ),
        boxShadow: ambiance.shadows.dialogShadow,
      ),
      child: ClipRRect(
        borderRadius: topRadius,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            if (ambiance.surface.enableViewportBackdrop &&
                ambiance.surface.surfaceOverlayOpacity > 0)
              Positioned.fill(
                child: AmbianceSurfaceOverlay(
                  pattern: ambiance.surface.surfacePattern,
                  opacity: ambiance.surface.surfaceOverlayOpacity,
                  tintColor: ambiance.surface.surfacePatternTint,
                ),
              ),
            Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showDragHandle && !isEInk) ...[
                    const SizedBox(height: 10),
                    Center(
                      child: Container(
                        width: ambiance.appTheme == AppTheme.console ? 44 : 36,
                        height: ambiance.appTheme == AppTheme.console ? 2 : 4,
                        decoration: BoxDecoration(
                          color: ambiance.surface.borderColor,
                          borderRadius: BorderRadius.circular(
                            ambiance.appTheme == AppTheme.console ? 0 : 2,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  Flexible(
                    child: padding != null
                        ? Padding(padding: padding!, child: child)
                        : child,
                  ),
                ],
              ),
            ),
            if (ambiance.surface.cornerDecorator ==
                    AmbianceCornerDecorator.topFrostEdge ||
                ambiance.surface.cornerDecorator ==
                    AmbianceCornerDecorator.terminalBrackets)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: AmbianceCornerDecoratorPainter(
                      decorator: ambiance.surface.cornerDecorator,
                      accentColor: ambiance.surface.activeBorderColor,
                      secondaryColor:
                          ambiance.surface.topSpecularHighlightColor ??
                              ambiance.surface.borderColor,
                      radius: r,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shows a themed modal bottom sheet with each theme's asymmetric enter/exit
/// [AnimationStyle] (instant `AnimationStyle.noAnimation` on E-Ink or when
/// reduced motion is active) and theme-matched barrier scrim.
Future<T?> showAmbianceModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool showDragHandle = true,
  bool wrapInFrame = true,
  BoxConstraints? constraints,
}) {
  final ambiance = context.ambiance;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: ambiance.scrim.baseColor.withValues(
      alpha: ambiance.scrim.opacity,
    ),
    sheetAnimationStyle: ambiance.motion.sheetAnimationStyle(context),
    constraints: constraints,
    builder: (ctx) {
      final content = builder(ctx);
      if (!wrapInFrame) return content;
      return AmbianceSheetFrame(
        showDragHandle: showDragHandle,
        child: content,
      );
    },
  );
}

/// Unified dialog frame supporting every theme's craft (terminal corner
/// brackets, antiquarian double hairline rule, Nordic top frost edge, OLED
/// starlight hairline rim, E-Ink hard offset print shadow).
class AmbianceDialogFrame extends StatelessWidget {
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final Widget? child;
  final double maxWidth;
  final EdgeInsetsGeometry contentPadding;

  const AmbianceDialogFrame({
    super.key,
    this.title,
    this.content,
    this.actions,
    this.child,
    this.maxWidth = 420,
    this.contentPadding = const EdgeInsets.fromLTRB(20, 16, 20, 16),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final double r = ambiance.radius.dialog;
    final BorderRadius borderRadius = BorderRadius.circular(r);
    final bool isEInk = ambiance.isEInk;

    final Color bg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.surface.primarySurface;
    final Color borderColor = isEInk
        ? EInkTokens.carbonInk
        : (ambiance.appTheme == AppTheme.console
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);

    final Widget inner = child ??
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Container(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                decoration: BoxDecoration(
                  color: isEInk ? EInkTokens.paperSecondary : null,
                  border: Border(
                    bottom: BorderSide(
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : ambiance.surface.dividerColor,
                      width: isEInk
                          ? 1.5
                          : ambiance.surface.hairlineBorderWidth,
                    ),
                  ),
                ),
                child: DefaultTextStyle(
                  style: (theme.textTheme.titleMedium ?? const TextStyle())
                      .copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.onSurface,
                  ),
                  child: title!,
                ),
              ),
            if (content != null)
              Flexible(
                child: Padding(
                  padding: contentPadding,
                  child: DefaultTextStyle(
                    style: (theme.textTheme.bodyMedium ?? const TextStyle())
                        .copyWith(
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.onSurface,
                    ),
                    child: content!,
                  ),
                ),
              ),
            if (actions != null && actions!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: actions!,
                ),
              ),
          ],
        );

    return AnimatedPadding(
      padding: MediaQuery.viewInsetsOf(context),
      duration: ambiance.motion.effectiveDuration(
        context,
        const Duration(milliseconds: 100),
      ),
      curve: Curves.decelerate,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: borderRadius,
                    border: Border.all(
                      color: borderColor,
                      width:
                          isEInk ? 2.0 : ambiance.surface.structuralBorderWidth,
                    ),
                    boxShadow: ambiance.shadows.dialogShadow,
                  ),
                  child: ClipRRect(
                    borderRadius: borderRadius,
                    child: Stack(
                      fit: StackFit.passthrough,
                      children: [
                        if (ambiance.surface.enableViewportBackdrop &&
                            ambiance.surface.surfaceOverlayOpacity > 0)
                          Positioned.fill(
                            child: AmbianceSurfaceOverlay(
                              pattern: ambiance.surface.surfacePattern,
                              opacity: ambiance.surface.surfaceOverlayOpacity,
                              tintColor: ambiance.surface.surfacePatternTint,
                            ),
                          ),
                        Material(
                          type: MaterialType.transparency,
                          child: inner,
                        ),
                        if (ambiance.surface.cornerDecorator ==
                                AmbianceCornerDecorator.terminalBrackets ||
                            ambiance.surface.cornerDecorator ==
                                AmbianceCornerDecorator.doubleEditorialRule ||
                            ambiance.surface.cornerDecorator ==
                                AmbianceCornerDecorator.topFrostEdge)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: AmbianceCornerDecoratorPainter(
                                  decorator: ambiance.surface.cornerDecorator,
                                  accentColor:
                                      ambiance.surface.activeBorderColor,
                                  secondaryColor: ambiance
                                          .surface.topSpecularHighlightColor ??
                                      ambiance.surface.borderColor,
                                  radius: r,
                                  bracketLength: 11.0,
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
          ),
        ),
      ),
    );
  }
}

enum _AmbianceOverlayTransitionKind { dialogScale, sheetSlide }

/// Dedicated [PopupRoute] supporting true asymmetric enter (`enterDuration`)
/// and faster exit (`exitDuration`), edge-to-edge scrim fading (never scaling
/// or sliding away from screen edges), and properly disposed [CurvedAnimation]s.
class _AmbianceOverlayRoute<T> extends PopupRoute<T> {
  final WidgetBuilder pageBuilder;
  final AppAmbianceTheme ambiance;
  final bool disableMotion;
  final bool _barrierDismissible;
  final String _barrierLabel;
  final _AmbianceOverlayTransitionKind transitionKind;

  Animation<double>? _trackedParent;
  CurvedAnimation? _scrimFade;
  CurvedAnimation? _modalCurve;

  static final Animatable<double> _dialogScaleTween = Tween<double>(
    begin: 0.94,
    end: 1.0,
  );
  static final Animatable<Offset> _sheetSlideTween = Tween<Offset>(
    begin: const Offset(0, 0.08),
    end: Offset.zero,
  );

  _AmbianceOverlayRoute({
    required this.pageBuilder,
    required this.ambiance,
    required this.disableMotion,
    required bool barrierDismissible,
    required String barrierLabel,
    required this.transitionKind,
  })  : _barrierDismissible = barrierDismissible,
        _barrierLabel = barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => _barrierDismissible;

  @override
  String? get barrierLabel => _barrierLabel;

  @override
  Duration get transitionDuration =>
      disableMotion ? Duration.zero : ambiance.motion.enterDuration;

  @override
  Duration get reverseTransitionDuration =>
      disableMotion ? Duration.zero : ambiance.motion.exitDuration;

  void _ensureCurves(Animation<double> animation) {
    if (identical(_trackedParent, animation) &&
        _scrimFade != null &&
        _modalCurve != null) {
      return;
    }
    _scrimFade?.dispose();
    _modalCurve?.dispose();
    _trackedParent = animation;
    _scrimFade = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    _modalCurve = CurvedAnimation(
      parent: animation,
      curve: ambiance.motion.enterCurve,
      reverseCurve: ambiance.motion.exitCurve,
    );
  }

  @override
  void dispose() {
    _scrimFade?.dispose();
    _modalCurve?.dispose();
    _scrimFade = null;
    _modalCurve = null;
    _trackedParent = null;
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return pageBuilder(context);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final scrim = AmbianceScrimOverlay(
      pattern: ambiance.scrim.pattern,
      baseColor: ambiance.scrim.baseColor,
      baseOpacity: ambiance.scrim.opacity,
      patternColor: ambiance.scrim.patternColor,
      patternOpacity: ambiance.scrim.patternOpacity,
    );

    if (disableMotion) {
      return Stack(
        children: [
          Positioned.fill(child: scrim),
          child,
        ],
      );
    }

    _ensureCurves(animation);
    final modalCurve = _modalCurve!;
    final Widget animatedChild =
        transitionKind == _AmbianceOverlayTransitionKind.dialogScale
            ? FadeTransition(
                opacity: modalCurve,
                child: ScaleTransition(
                  scale: _dialogScaleTween.animate(modalCurve),
                  child: child,
                ),
              )
            : FadeTransition(
                opacity: modalCurve,
                child: SlideTransition(
                  position: _sheetSlideTween.animate(modalCurve),
                  child: child,
                ),
              );

    return Stack(
      children: [
        // Scrim stays glued edge-to-edge; only fades cleanly in/out.
        Positioned.fill(
          child: FadeTransition(
            opacity: _scrimFade!,
            child: scrim,
          ),
        ),
        animatedChild,
      ],
    );
  }
}

/// Shows a themed dialog over the theme's procedural [AmbianceScrimOverlay]
/// with true asymmetric enter/exit timing (`Duration.zero` on E-Ink & reduced
/// motion) and edge-to-edge scrim fade.
Future<T?> showAmbianceDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  String barrierLabel = 'Dismiss',
  bool useRootNavigator = true,
}) {
  final ambiance = context.ambiance;
  final disableMotion = ambiance.motion.shouldDisableMotion(context);

  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _AmbianceOverlayRoute<T>(
      pageBuilder: builder,
      ambiance: ambiance,
      disableMotion: disableMotion,
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierLabel,
      transitionKind: _AmbianceOverlayTransitionKind.dialogScale,
    ),
  );
}

// =============================================================================
// 5. POPUP MENU PRIMITIVES — Generalized to All 8 Themes
// =============================================================================

/// Popup menu shape applying each theme's physical outline & edge craft
/// (preserving [KindlePopupShape]'s exact offset shadow for E-Ink).
class AmbiancePopupShape extends ShapeBorder {
  final double borderWidth;
  final Color borderColor;
  final Color? shadowColor;
  final Offset shadowOffset;
  final double radius;
  final AmbianceCornerDecorator decorator;
  final Color? accentColor;
  final Color? topHighlightColor;

  const AmbiancePopupShape({
    this.borderWidth = 1.25,
    required this.borderColor,
    this.shadowColor,
    this.shadowOffset = Offset.zero,
    this.radius = 12.0,
    this.decorator = AmbianceCornerDecorator.none,
    this.accentColor,
    this.topHighlightColor,
  });

  factory AmbiancePopupShape.fromAmbiance(AppAmbianceTheme ambiance) {
    if (ambiance.isEInk) {
      return const AmbiancePopupShape(
        borderWidth: 1.5,
        borderColor: EInkTokens.carbonInk,
        shadowColor: EInkTokens.carbonInk,
        shadowOffset: Offset(3, 3),
        radius: 2.0,
        decorator: AmbianceCornerDecorator.hardPrintShadow,
      );
    }
    return AmbiancePopupShape(
      borderWidth: ambiance.surface.structuralBorderWidth,
      borderColor: ambiance.appTheme == AppTheme.console
          ? ambiance.surface.activeBorderColor
          : ambiance.surface.borderColor,
      radius: ambiance.radius.control,
      decorator: ambiance.surface.cornerDecorator,
      accentColor: ambiance.surface.activeBorderColor,
      topHighlightColor: ambiance.surface.topSpecularHighlightColor,
    );
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(borderWidth);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) {
    return Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          rect.deflate(borderWidth),
          Radius.circular(radius),
        ),
      );
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    return Path()
      ..addRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
      );
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (shadowColor != null && shadowOffset != Offset.zero) {
      canvas.save();
      canvas.clipRect(rect, clipOp: ClipOp.difference);
      final shadowRRect = RRect.fromRectAndRadius(
        rect.shift(shadowOffset),
        Radius.circular(radius),
      );
      canvas.drawRRect(shadowRRect, Paint()..color = shadowColor!);
      canvas.restore();
    }

    final borderPaint = Paint()
      ..color = borderColor
      ..strokeWidth = borderWidth
      ..style = PaintingStyle.stroke;
    final strokeRRect = RRect.fromRectAndRadius(
      rect.deflate(borderWidth / 2),
      Radius.circular(radius),
    );
    canvas.drawRRect(strokeRRect, borderPaint);

    if (decorator == AmbianceCornerDecorator.topFrostEdge &&
        topHighlightColor != null) {
      final frostPaint = Paint()
        ..color = topHighlightColor!
        ..strokeWidth = 1.0;
      final inset = radius.clamp(2.0, rect.width * 0.25);
      canvas.drawLine(
        Offset(rect.left + inset, rect.top + 1.0),
        Offset(rect.right - inset, rect.top + 1.0),
        frostPaint,
      );
    } else if (decorator == AmbianceCornerDecorator.doubleEditorialRule) {
      final innerPaint = Paint()
        ..color = borderColor.withValues(alpha: 0.65)
        ..strokeWidth = 0.75
        ..style = PaintingStyle.stroke;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.deflate(3.5),
          Radius.circular((radius - 3.0).clamp(0.0, 24.0)),
        ),
        innerPaint,
      );
    }
  }

  @override
  ShapeBorder scale(double t) => this;
}

/// Theme-styled popup menu row (0ms carbon inversion on E-Ink, phosphor invert
/// on Console, crisp themed highlight on sibling themes).
class AmbiancePopupItem extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool isDestructive;
  final bool isHighlighted;

  const AmbiancePopupItem({
    super.key,
    required this.icon,
    required this.label,
    this.isDestructive = false,
    this.isHighlighted = false,
  });

  @override
  State<AmbiancePopupItem> createState() => _AmbiancePopupItemState();
}

class _AmbiancePopupItemState extends State<AmbiancePopupItem> {
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool isEInk = ambiance.isEInk;
    final bool isConsole = ambiance.appTheme == AppTheme.console;
    final bool invert = _isPressed && (isEInk || isConsole);

    final Color baseFg = isEInk
        ? EInkTokens.carbonInk
        : (widget.isDestructive
            ? theme.colorScheme.error
            : (widget.isHighlighted
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurface));
    final Color fg = invert
        ? (isEInk ? EInkTokens.paperSurface : theme.colorScheme.onPrimary)
        : baseFg;
    final Color bg = invert
        ? (isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary)
        : Colors.transparent;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => setState(() => _isPressed = true),
      onPointerUp: (_) => setState(() => _isPressed = false),
      onPointerCancel: (_) => setState(() => _isPressed = false),
      child: Container(
        height: 42,
        color: bg,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(widget.icon, size: 20, color: fg),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                isConsole ? widget.label.toUpperCase() : widget.label,
                style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                  color: fg,
                  fontWeight:
                      widget.isHighlighted ? FontWeight.w700 : FontWeight.w600,
                  fontSize: isConsole ? 12.5 : 13.5,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Theme-styled popup menu divider.
class AmbiancePopupDivider extends PopupMenuEntry<Never> {
  const AmbiancePopupDivider({super.key});

  @override
  final double height = 1;

  @override
  bool represents(void value) => false;

  @override
  State<AmbiancePopupDivider> createState() => _AmbiancePopupDividerState();
}

class _AmbiancePopupDividerState extends State<AmbiancePopupDivider> {
  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    return Divider(
      height: 1,
      thickness: ambiance.surface.hairlineBorderWidth,
      color: ambiance.surface.dividerColor,
    );
  }
}

// =============================================================================
// 6. AMBIANCE BOOK ACTION SHEET — Bespoke Per-Theme Book Options Menu
// =============================================================================

/// Shows the book options menu in the active theme's full material craft over
/// its procedural [AmbianceScrimOverlay] with true asymmetric enter/exit timing
/// and edge-to-edge scrim fade.
Future<void> showAmbianceBookActionSheet({
  required BuildContext context,
  required Book book,
  VoidCallback? onOpenInBubble,
  required VoidCallback onSplitView,
  required VoidCallback onAddToCollection,
  required VoidCallback onDeleteBook,
  bool useRootNavigator = true,
}) {
  final ambiance = context.ambiance;
  final disableMotion = ambiance.motion.shouldDisableMotion(context);

  return Navigator.of(context, rootNavigator: useRootNavigator).push<void>(
    _AmbianceOverlayRoute<void>(
      ambiance: ambiance,
      disableMotion: disableMotion,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      transitionKind: _AmbianceOverlayTransitionKind.sheetSlide,
      pageBuilder: (ctx) {
        if (ambiance.isEInk) {
          return Material(
            type: MaterialType.transparency,
            child: KindleBookActionSheet(
              book: book,
              onOpenInBubble: onOpenInBubble != null
                  ? () {
                      Navigator.of(ctx).pop();
                      onOpenInBubble();
                    }
                  : null,
              onSplitView: () {
                Navigator.of(ctx).pop();
                onSplitView();
              },
              onAddToCollection: () {
                Navigator.of(ctx).pop();
                onAddToCollection();
              },
              onDeleteBook: () {
                Navigator.of(ctx).pop();
                onDeleteBook();
              },
              onCancel: () => Navigator.of(ctx).pop(),
            ),
          );
        }

        return Align(
          alignment: Alignment.bottomCenter,
          child: Material(
            type: MaterialType.transparency,
            child: AmbianceBookActionSheet(
              book: book,
              onOpenInBubble: onOpenInBubble != null
                  ? () {
                      Navigator.of(ctx).pop();
                      onOpenInBubble();
                    }
                  : null,
              onSplitView: () {
                Navigator.of(ctx).pop();
                onSplitView();
              },
              onAddToCollection: () {
                Navigator.of(ctx).pop();
                onAddToCollection();
              },
              onDeleteBook: () {
                Navigator.of(ctx).pop();
                onDeleteBook();
              },
              onCancel: () => Navigator.of(ctx).pop(),
            ),
          ),
        );
      },
    ),
  );
}

/// Theme-native book action sheet rendered inside [showAmbianceBookActionSheet]
/// for all 7 non-E-Ink themes (E-Ink uses [KindleBookActionSheet]).
class AmbianceBookActionSheet extends StatelessWidget {
  final Book book;
  final VoidCallback? onOpenInBubble;
  final VoidCallback onSplitView;
  final VoidCallback onAddToCollection;
  final VoidCallback onDeleteBook;
  final VoidCallback onCancel;

  const AmbianceBookActionSheet({
    super.key,
    required this.book,
    this.onOpenInBubble,
    required this.onSplitView,
    required this.onAddToCollection,
    required this.onDeleteBook,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool isConsole = ambiance.appTheme == AppTheme.console;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: AmbianceSurfaceCard(
            showShadow: true,
            showCornerDecorator: true,
            backgroundColor: ambiance.surface.primarySurface,
            borderColor: isConsole
                ? ambiance.surface.activeBorderColor
                : ambiance.surface.borderColor,
            borderWidth: ambiance.surface.structuralBorderWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Recessed header showing book title, author, and format badge
                Container(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                  decoration: BoxDecoration(
                    color: ambiance.surface.secondarySurface,
                    border: Border(
                      bottom: BorderSide(
                        color: ambiance.surface.dividerColor,
                        width: ambiance.surface.hairlineBorderWidth,
                      ),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              book.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: (theme.textTheme.titleMedium ??
                                      const TextStyle())
                                  .copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              book.author.isNotEmpty
                                  ? book.author
                                  : 'Unknown Author',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: (theme.textTheme.bodySmall ??
                                      const TextStyle())
                                  .copyWith(
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.7),
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      AmbianceBadge(
                        label: book.format.toUpperCase(),
                        isHighlighted: true,
                        compact: true,
                      ),
                    ],
                  ),
                ),

                if (onOpenInBubble != null) ...[
                  _AmbianceSheetActionRow(
                    icon: Icons.picture_in_picture_alt_outlined,
                    label: 'Open in Bubble',
                    onTap: onOpenInBubble!,
                  ),
                  const AmbianceDivider(indent: 16, endIndent: 16),
                ],
                _AmbianceSheetActionRow(
                  icon: Icons.vertical_split_outlined,
                  label: 'Open in Split View',
                  onTap: onSplitView,
                ),
                const AmbianceDivider(indent: 16, endIndent: 16),
                _AmbianceSheetActionRow(
                  icon: Icons.bookmark_add_outlined,
                  label: 'Add to Collection',
                  onTap: onAddToCollection,
                ),
                const AmbianceDivider(indent: 16, endIndent: 16),
                _AmbianceSheetActionRow(
                  icon: Icons.delete_outline,
                  label: 'Delete Book',
                  isDestructive: true,
                  onTap: onDeleteBook,
                ),
                const AmbianceDivider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  child: AmbianceActionButton(
                    label: 'Cancel',
                    expand: true,
                    onPressed: onCancel,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AmbianceSheetActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDestructive;
  final VoidCallback onTap;

  const _AmbianceSheetActionRow({
    required this.icon,
    required this.label,
    this.isDestructive = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool isConsole = ambiance.appTheme == AppTheme.console;
    final Color fg = isDestructive
        ? theme.colorScheme.error
        : theme.colorScheme.onSurface;
    final Color iconColor = isDestructive
        ? theme.colorScheme.error
        : theme.colorScheme.primary;

    return InkWell(
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: iconColor),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                isConsole ? '> ${label.toUpperCase()}' : label,
                style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                  fontSize: isConsole ? 13.5 : 14.5,
                  fontWeight: isDestructive ? FontWeight.w700 : FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: 18,
              color: fg.withValues(alpha: 0.4),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bounded-height chapter/TOC list for modal bottom sheets that owns and
/// disposes its [ScrollController] strictly in [State.dispose] (after the
/// sheet's reverse exit transition completes).
class AmbianceChapterSheetList extends StatefulWidget {
  final double initialScrollOffset;
  final double height;
  final int itemCount;
  final double dividerThickness;
  final Color dividerColor;
  final IndexedWidgetBuilder itemBuilder;

  const AmbianceChapterSheetList({
    super.key,
    required this.initialScrollOffset,
    required this.height,
    required this.itemCount,
    required this.dividerThickness,
    required this.dividerColor,
    required this.itemBuilder,
  });

  @override
  State<AmbianceChapterSheetList> createState() =>
      _AmbianceChapterSheetListState();
}

class _AmbianceChapterSheetListState extends State<AmbianceChapterSheetList> {
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(
      initialScrollOffset: widget.initialScrollOffset,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: SafeArea(
        top: false,
        child: ListView.separated(
          controller: _scrollController,
          itemCount: widget.itemCount,
          separatorBuilder: (_, __) => Divider(
            height: 1,
            thickness: widget.dividerThickness,
            color: widget.dividerColor,
          ),
          itemBuilder: widget.itemBuilder,
        ),
      ),
    );
  }
}
