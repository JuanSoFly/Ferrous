import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Bottom magnetic circular `X` dismiss target displayed inside
/// `BubbleCanvasRoot` while dragging an individual bubble head downward.
///
/// Labeled `"Remove this book"` so users clearly distinguish single-book
/// removal inside the expanded strip from collapsed `"Close all (N)"`.
/// Enlarges, highlights, and triggers [HapticFeedback.mediumImpact] upon
/// entering the magnetic snap zone, and switches to instant, non-bouncy
/// transitions in E-Ink mode.
class BubbleDismissTarget extends StatefulWidget {
  static const double circleDiameter = 56.0;
  static const double circleSlotHeight = 68.0;
  static const double labelGap = 6.0;
  static const double labelHeight = 28.0;
  static const double bottomMargin = 24.0;
  static const double magneticRadius = 74.0;

  static const Color _snappedBg = Color(0xFFE03E3E);

  final bool visible;
  final bool isSnapped;
  final bool isEInk;
  final String label;

  const BubbleDismissTarget({
    super.key,
    required this.visible,
    required this.isSnapped,
    required this.isEInk,
    this.label = 'Remove this book',
  });

  /// Exact center coordinates of the circular `X` target within a root `Stack`
  /// of [canvasSize], given the bottom safe-area inset [bottomSafeInset].
  static Offset targetCenterForCanvas(
    Size canvasSize, {
    required double bottomSafeInset,
  }) {
    const double centerFromWidgetBottom =
        labelHeight + labelGap + (circleSlotHeight / 2.0);
    return Offset(
      canvasSize.width / 2.0,
      canvasSize.height - bottomSafeInset - bottomMargin - centerFromWidgetBottom,
    );
  }

  @override
  State<BubbleDismissTarget> createState() => _BubbleDismissTargetState();
}

class _BubbleDismissTargetState extends State<BubbleDismissTarget>
    with TickerProviderStateMixin {
  late final AnimationController _visibilityController;
  late final AnimationController _snapController;
  late final CurvedAnimation _slideCurve;
  late final CurvedAnimation _snapCurve;

  @override
  void initState() {
    super.initState();
    _visibilityController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 120),
      value: widget.visible ? 1.0 : 0.0,
    );
    _slideCurve = CurvedAnimation(
      parent: _visibilityController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    _snapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      reverseDuration: const Duration(milliseconds: 120),
      value: widget.isSnapped ? 1.0 : 0.0,
    );
    _snapCurve = CurvedAnimation(
      parent: _snapController,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeOut,
    );
  }

  @override
  void didUpdateWidget(covariant BubbleDismissTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final disableMotion =
        widget.isEInk || context.ambiance.motion.shouldDisableMotion(context);

    if (widget.visible != oldWidget.visible) {
      if (disableMotion) {
        _visibilityController.value = widget.visible ? 1.0 : 0.0;
      } else if (widget.visible) {
        _visibilityController.forward();
      } else {
        _visibilityController.reverse();
      }
    }

    if (widget.isSnapped != oldWidget.isSnapped) {
      if (widget.isSnapped) {
        HapticFeedback.mediumImpact();
      }
      if (disableMotion) {
        _snapController.value = widget.isSnapped ? 1.0 : 0.0;
      } else if (widget.isSnapped) {
        _snapController.forward();
      } else {
        _snapController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _slideCurve.dispose();
    _snapCurve.dispose();
    _visibilityController.dispose();
    _snapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = widget.isEInk ? AppAmbianceTheme.eInk : context.ambiance;
    final isEInk = widget.isEInk || ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;
    final isSnapped = widget.isSnapped;

    final Color circleFill = isEInk
        ? (isSnapped ? EInkTokens.carbonInk : EInkTokens.paperSurface)
        : (isSnapped
            ? BubbleDismissTarget._snappedBg
            : ambiance.surface.primarySurface.withValues(alpha: 0.94));

    final Color circleBorder = isEInk
        ? EInkTokens.carbonInk
        : (isSnapped ? Colors.white : ambiance.surface.activeBorderColor);

    final Color iconColor = isEInk
        ? (isSnapped ? EInkTokens.paperSurface : EInkTokens.carbonInk)
        : (isSnapped ? Colors.white : theme.colorScheme.onSurface);

    final Color labelFill = isEInk
        ? (isSnapped ? EInkTokens.carbonInk : EInkTokens.paperSurface)
        : (isSnapped
            ? BubbleDismissTarget._snappedBg
            : ambiance.surface.primarySurface.withValues(alpha: 0.94));

    final Color labelTextColor = isEInk
        ? (isSnapped ? EInkTokens.paperSurface : EInkTokens.carbonInk)
        : (isSnapped ? Colors.white : theme.colorScheme.onSurface);

    final circleVisual = DecoratedBox(
      decoration: BoxDecoration(
        color: circleFill,
        shape: isConsole ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: isConsole ? BorderRadius.circular(2) : null,
        border: Border.all(
          color: circleBorder,
          width: isEInk ? 1.75 : (isSnapped ? 2.0 : 1.5),
        ),
        boxShadow: (isEInk || isConsole)
            ? null
            : ambiance.shadows.popupShadow,
      ),
      child: SizedBox(
        width: BubbleDismissTarget.circleDiameter,
        height: BubbleDismissTarget.circleDiameter,
        child: Center(
          child: Icon(
            Icons.close_rounded,
            size: 26,
            color: iconColor,
          ),
        ),
      ),
    );

    final labelPill = SizedBox(
      height: BubbleDismissTarget.labelHeight,
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: labelFill,
            borderRadius: BorderRadius.circular(ambiance.radius.pill),
            border: Border.all(
              color: isEInk ? EInkTokens.carbonInk : circleBorder,
              width: 1.25,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              isConsole ? '[${widget.label.toUpperCase()}]' : widget.label,
              maxLines: 1,
              style: TextStyle(
                color: labelTextColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: isConsole ? 0.5 : 0.1,
              ),
            ),
          ),
        ),
      ),
    );

    return IgnorePointer(
      child: FadeTransition(
        opacity: _visibilityController,
        child: AnimatedBuilder(
          animation: _visibilityController,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: BubbleDismissTarget.circleSlotHeight,
                height: BubbleDismissTarget.circleSlotHeight,
                child: Center(
                  child: AnimatedBuilder(
                    animation: _snapController,
                    child: circleVisual,
                    builder: (_, child) {
                      final double t = isEInk
                          ? (isSnapped ? 1.0 : 0.0)
                          : _snapCurve.value;
                      final double scale = 1.0 + (0.18 * t);
                      return Transform.scale(
                        scale: scale,
                        child: child,
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: BubbleDismissTarget.labelGap),
              labelPill,
            ],
          ),
          builder: (_, child) {
            final v = _visibilityController.value;
            if (v <= 0.001) return const SizedBox.shrink();
            final double slideY = isEInk ? 0.0 : (1.0 - _slideCurve.value) * 24.0;
            return Transform.translate(
              offset: Offset(0, slideY),
              child: child,
            );
          },
        ),
      ),
    );
  }
}
