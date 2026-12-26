import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

// =============================================================================
// 1. AMBIANCE SWITCH — 8 Theme Silhouettes & Spring / Instant Physics
// =============================================================================

/// Theme-driven toggle switch replacing stock Material [Switch] and hardcoded
/// `if (isEInk) KindleSwitch` checks across the app.
///
/// Uses [AnimationController.unbounded] + [SpringSimulation] for spring-driven
/// themes (`light`, `matcha`), crisp curves for `ferrous`/`console`/`sepia`/
/// `oledMidnight`/`nord`, and `Duration.zero` instant snap for `eInk` or when
/// system "Remove animations" is enabled.
class AmbianceSwitch extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final AppAmbianceTheme? ambianceOverride;
  final String? semanticsLabel;

  const AmbianceSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.ambianceOverride,
    this.semanticsLabel,
  });

  @override
  State<AmbianceSwitch> createState() => _AmbianceSwitchState();
}

class _AmbianceSwitchState extends State<AmbianceSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(
      vsync: this,
      value: widget.value ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant AmbianceSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      final ambiance = widget.ambianceOverride ?? context.ambiance;
      final target = widget.value ? 1.0 : 0.0;
      if (ambiance.motion.shouldDisableMotion(context)) {
        _controller.value = target;
      } else if (ambiance.motion.spring != null) {
        final simulation = SpringSimulation(
          ambiance.motion.spring!,
          _controller.value,
          target,
          0.0,
        );
        _controller.animateWith(simulation);
      } else {
        _controller.animateTo(
          target,
          duration: ambiance.motion.microDuration,
          curve: ambiance.motion.enterCurve,
        );
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleTap() {
    final cb = widget.onChanged;
    if (cb == null) return;
    HapticFeedback.selectionClick();
    cb(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = widget.ambianceOverride ?? context.ambiance;
    final enabled = widget.onChanged != null;

    return Semantics(
      label: widget.semanticsLabel,
      toggled: widget.value,
      enabled: enabled,
      button: true,
      child: GestureDetector(
        onTap: enabled ? _handleTap : null,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          // 26dp track + 22dp vertical padding = 48dp minimum touch target height
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
          child: RepaintBoundary(
            child: CustomPaint(
              size: const Size(46, 26),
              painter: _AmbianceSwitchPainter(
                animation: _controller,
                style: ambiance.controls.switchStyle,
                primaryColor: theme.colorScheme.primary,
                onPrimaryColor: theme.colorScheme.onPrimary,
                surfaceColor: ambiance.surface.primarySurface,
                secondarySurfaceColor: ambiance.surface.secondarySurface,
                borderColor: ambiance.surface.borderColor,
                activeBorderColor: ambiance.surface.activeBorderColor,
                onSurfaceColor: theme.colorScheme.onSurface,
                enabled: enabled,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AmbianceSwitchPainter extends CustomPainter {
  final Animation<double> animation;
  final AmbianceSwitchStyle style;
  final Color primaryColor;
  final Color onPrimaryColor;
  final Color surfaceColor;
  final Color secondarySurfaceColor;
  final Color borderColor;
  final Color activeBorderColor;
  final Color onSurfaceColor;
  final bool enabled;

  static final Paint _trackFillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _trackStrokePaint = Paint()..style = PaintingStyle.stroke;
  static final Paint _thumbFillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _thumbStrokePaint = Paint()..style = PaintingStyle.stroke;
  static final Paint _detailPaint = Paint()..style = PaintingStyle.stroke;

  _AmbianceSwitchPainter({
    required this.animation,
    required this.style,
    required this.primaryColor,
    required this.onPrimaryColor,
    required this.surfaceColor,
    required this.secondarySurfaceColor,
    required this.borderColor,
    required this.activeBorderColor,
    required this.onSurfaceColor,
    required this.enabled,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final double rawT = animation.value;
    final double clampedT = rawT.clamp(0.0, 1.0);
    // Allow subtle visual overshoot on spring themes without clipping outside track
    final double travelT = rawT.clamp(-0.08, 1.08);
    final double alphaMul = enabled ? 1.0 : 0.45;
    final Rect trackRect = Rect.fromLTWH(0, 1, size.width, size.height - 2);

    switch (style) {
      case AmbianceSwitchStyle.kindleMechanical:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(2));
        _trackFillPaint.color = (clampedT >= 0.5
                ? EInkTokens.carbonInk
                : EInkTokens.paperSurface)
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = EInkTokens.carbonInk.withValues(alpha: alphaMul)
          ..strokeWidth = 1.5;
        canvas.drawRRect(rrect.deflate(0.75), _trackStrokePaint);

        const double thumbSize = 16.0;
        final double dx = 4.0 + clampedT * (size.width - thumbSize - 8.0);
        final thumbRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(dx, (size.height - thumbSize) / 2, thumbSize, thumbSize),
          const Radius.circular(1),
        );
        _thumbFillPaint.color = (clampedT >= 0.5
                ? EInkTokens.paperSurface
                : EInkTokens.carbonInk)
            .withValues(alpha: alphaMul);
        canvas.drawRRect(thumbRect, _thumbFillPaint);
        break;

      case AmbianceSwitchStyle.binaryRocker:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(2));
        _trackFillPaint.color = Color.lerp(
          const Color(0xFF000000),
          primaryColor.withValues(alpha: 0.16),
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.25;
        canvas.drawRRect(rrect.deflate(0.6), _trackStrokePaint);

        // Terminal binary glyphs: [0] on left, [1] on right
        _detailPaint
          ..color = borderColor.withValues(alpha: 0.65 * alphaMul)
          ..strokeWidth = 1.25;
        final double midY = size.height / 2;
        if (clampedT < 0.6) {
          // Vertical bar '1' on right slot
          canvas.drawLine(
            Offset(size.width - 11, midY - 4),
            Offset(size.width - 11, midY + 4),
            _detailPaint,
          );
        }
        if (clampedT > 0.4) {
          // Tiny '0' box on left slot
          canvas.drawRect(
            Rect.fromCenter(center: Offset(11, midY), width: 5, height: 8),
            _detailPaint,
          );
        }

        const double thumbW = 16.0;
        const double thumbH = 16.0;
        final double dx =
            4.0 + travelT.clamp(0.0, 1.0) * (size.width - thumbW - 8.0);
        final thumbRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(dx, (size.height - thumbH) / 2, thumbW, thumbH),
          const Radius.circular(1),
        );
        _thumbFillPaint.color = Color.lerp(borderColor, primaryColor, clampedT)!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(thumbRect, _thumbFillPaint);
        break;

      case AmbianceSwitchStyle.rivetedIron:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(10));
        _trackFillPaint.color = Color.lerp(
          secondarySurfaceColor,
          primaryColor.withValues(alpha: 0.25),
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.25;
        canvas.drawRRect(rrect.deflate(0.6), _trackStrokePaint);

        const double r = 8.5;
        final double cx = 12.0 + travelT * (size.width - 24.0);
        final center = Offset(cx, size.height / 2);
        _thumbFillPaint.color = Color.lerp(
          const Color(0xFF7B736A),
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawCircle(center, r, _thumbFillPaint);
        // Forged center copper rivet
        _thumbFillPaint.color = surfaceColor.withValues(alpha: 0.85 * alphaMul);
        canvas.drawCircle(center, 2.4, _thumbFillPaint);
        break;

      case AmbianceSwitchStyle.vellumBrass:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(13));
        _trackFillPaint.color = Color.lerp(
          secondarySurfaceColor,
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = primaryColor.withValues(alpha: (0.6 + 0.4 * clampedT) * alphaMul)
          ..strokeWidth = 1.25;
        canvas.drawRRect(rrect.deflate(0.6), _trackStrokePaint);

        const double r = 8.5;
        final double cx = 12.5 + travelT * (size.width - 25.0);
        final center = Offset(cx, size.height / 2);
        _thumbFillPaint.color = Color.lerp(
          const Color(0xFFFAF3E3),
          const Color(0xFFF4ECD8),
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawCircle(center, r, _thumbFillPaint);
        // Embossed wax/brass inner ring
        _thumbStrokePaint
          ..color = primaryColor.withValues(alpha: 0.75 * alphaMul)
          ..strokeWidth = 1.25;
        canvas.drawCircle(center, 4.5, _thumbStrokePaint);
        break;

      case AmbianceSwitchStyle.swissPrecision:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(13));
        _trackFillPaint.color = Color.lerp(
          secondarySurfaceColor,
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.0;
        canvas.drawRRect(rrect.deflate(0.5), _trackStrokePaint);

        const double r = 8.5;
        final double cx = 12.5 + travelT * (size.width - 25.0);
        final center = Offset(cx, size.height / 2);
        _thumbFillPaint.color = Colors.white.withValues(alpha: alphaMul);
        canvas.drawCircle(center, r, _thumbFillPaint);
        _thumbStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.75;
        canvas.drawCircle(center, r - 1.5, _thumbStrokePaint);
        break;

      case AmbianceSwitchStyle.obsidianOrbital:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(13));
        // True 0-nit pitch black interior
        _trackFillPaint.color = Colors.black.withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.0;
        canvas.drawRRect(rrect.deflate(0.5), _trackStrokePaint);

        const double r = 8.0;
        final double cx = 12.5 + travelT * (size.width - 25.0);
        final center = Offset(cx, size.height / 2);
        _thumbFillPaint.color = Color.lerp(
          const Color(0xFF4A5060),
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawCircle(center, r, _thumbFillPaint);
        // Eclipse inner core
        _thumbFillPaint.color = Colors.black.withValues(alpha: alphaMul);
        canvas.drawCircle(center, 3.0, _thumbFillPaint);
        break;

      case AmbianceSwitchStyle.bambooPebble:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(14));
        _trackFillPaint.color = Color.lerp(
          secondarySurfaceColor,
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.0;
        canvas.drawRRect(rrect.deflate(0.5), _trackStrokePaint);

        // Organic pebble thumb slightly wider horizontally
        final double cx = 13.0 + travelT * (size.width - 26.0);
        final pebbleRect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, size.height / 2), width: 18, height: 15),
          const Radius.circular(8),
        );
        _thumbFillPaint.color = Color.lerp(
          const Color(0xFFF6F9F3),
          const Color(0xFFEEF2EB),
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(pebbleRect, _thumbFillPaint);
        _thumbStrokePaint
          ..color = primaryColor.withValues(alpha: 0.25 * alphaMul)
          ..strokeWidth = 0.8;
        canvas.drawRRect(pebbleRect, _thumbStrokePaint);
        break;

      case AmbianceSwitchStyle.nordicFacet:
        final rrect = RRect.fromRectAndRadius(trackRect, const Radius.circular(7));
        _trackFillPaint.color = Color.lerp(
          secondarySurfaceColor,
          primaryColor.withValues(alpha: 0.28),
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(rrect, _trackFillPaint);
        _trackStrokePaint
          ..color = Color.lerp(borderColor, primaryColor, clampedT)!
              .withValues(alpha: alphaMul)
          ..strokeWidth = 1.1;
        canvas.drawRRect(rrect.deflate(0.55), _trackStrokePaint);

        // Crisp faceted rounded-square ice thumb
        const double thumbSize = 16.0;
        final double dx = 4.5 + travelT.clamp(0.0, 1.0) * (size.width - thumbSize - 9.0);
        final thumbRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(dx, (size.height - thumbSize) / 2, thumbSize, thumbSize),
          const Radius.circular(5),
        );
        _thumbFillPaint.color = Color.lerp(
          const Color(0xFF81A1C1),
          primaryColor,
          clampedT,
        )!
            .withValues(alpha: alphaMul);
        canvas.drawRRect(thumbRect, _thumbFillPaint);
        // Subtle snow-edge top highlight
        _detailPaint
          ..color = const Color(0x4DECEFF4).withValues(alpha: 0.35 * alphaMul)
          ..strokeWidth = 1.0;
        canvas.drawLine(
          Offset(dx + 3, (size.height - thumbSize) / 2 + 1.5),
          Offset(dx + thumbSize - 3, (size.height - thumbSize) / 2 + 1.5),
          _detailPaint,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _AmbianceSwitchPainter oldDelegate) =>
      oldDelegate.style != style ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.onPrimaryColor != onPrimaryColor ||
      oldDelegate.surfaceColor != surfaceColor ||
      oldDelegate.secondarySurfaceColor != secondarySurfaceColor ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.activeBorderColor != activeBorderColor ||
      oldDelegate.onSurfaceColor != onSurfaceColor ||
      oldDelegate.enabled != enabled;
}

// =============================================================================
// 2. AMBIANCE SLIDER — 8 Bespoke Zero-Allocation Track & Thumb Shapes
// =============================================================================

/// Theme-styled [Slider] wrapping custom zero-allocation track and thumb shapes
/// for all 8 [AppTheme] identities.
class AmbianceSlider extends StatelessWidget {
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final String? label;

  const AmbianceSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.onChanged,
    this.onChangeEnd,
    this.label,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final style = ambiance.controls.sliderStyle;
    final isEInk = ambiance.isEInk;

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
        inactiveTrackColor: isEInk
            ? EInkTokens.paperSurface
            : ambiance.surface.borderColor.withValues(alpha: 0.6),
        thumbColor: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
        overlayShape: isEInk || ambiance.appTheme == AppTheme.console
            ? SliderComponentShape.noOverlay
            : const RoundSliderOverlayShape(overlayRadius: 16),
        overlayColor: theme.colorScheme.primary.withValues(alpha: 0.14),
        trackHeight: style == AmbianceSliderStyle.reedPebble ? 5.0 : 4.0,
        trackShape: _AmbianceSliderTrackShape(
          style: style,
          borderColor: ambiance.surface.borderColor,
          surfaceColor: ambiance.surface.primarySurface,
          divisions: divisions,
        ),
        thumbShape: _AmbianceSliderThumbShape(
          style: style,
          surfaceColor: ambiance.surface.primarySurface,
          onPrimaryColor: theme.colorScheme.onPrimary,
        ),
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
      child: Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: divisions,
        label: label,
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
      ),
    );
  }
}

class _AmbianceSliderTrackShape extends SliderTrackShape {
  final AmbianceSliderStyle style;
  final Color borderColor;
  final Color surfaceColor;
  final int? divisions;

  static final Paint _inactivePaint = Paint()..style = PaintingStyle.fill;
  static final Paint _activePaint = Paint()..style = PaintingStyle.fill;
  static final Paint _borderPaint = Paint()..style = PaintingStyle.stroke;

  const _AmbianceSliderTrackShape({
    required this.style,
    required this.borderColor,
    required this.surfaceColor,
    this.divisions,
  });

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double h = switch (style) {
      AmbianceSliderStyle.fountainWax ||
      AmbianceSliderStyle.eclipseRing =>
        2.0,
      AmbianceSliderStyle.swissTicked => 2.5,
      AmbianceSliderStyle.reedPebble => 5.0,
      _ => sliderTheme.trackHeight ?? 4.0,
    };
    final double trackLeft = offset.dx + 8.0;
    final double trackTop = offset.dy + (parentBox.size.height - h) / 2;
    final double trackWidth = math.max(0.0, parentBox.size.width - 16.0);
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, h);
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final canvas = context.canvas;
    final activeColor = sliderTheme.activeTrackColor ?? Colors.white;
    final inactiveColor = sliderTheme.inactiveTrackColor ?? Colors.grey;
    final clampedX = thumbCenter.dx.clamp(rect.left, rect.right);

    if (style == AmbianceSliderStyle.kindleHardware) {
      _inactivePaint.color = EInkTokens.paperSurface;
      _activePaint.color = EInkTokens.carbonInk;
      _borderPaint
        ..color = EInkTokens.carbonInk
        ..strokeWidth = 1.0;
      canvas.drawRect(rect, _inactivePaint);
      canvas.drawRect(
        Rect.fromLTRB(rect.left, rect.top, clampedX, rect.bottom),
        _activePaint,
      );
      canvas.drawRect(rect, _borderPaint);
      return;
    }

    if (style == AmbianceSliderStyle.steppedCursor) {
      // Discrete CRT blocks along the slider track
      const int segments = 16;
      const double gap = 2.0;
      final segW = (rect.width - gap * (segments - 1)) / segments;
      _activePaint.color = activeColor;
      _inactivePaint.color = borderColor.withValues(alpha: 0.45);
      for (int i = 0; i < segments; i++) {
        final left = rect.left + i * (segW + gap);
        final segRect = Rect.fromLTWH(left, rect.top, segW, rect.height);
        final isFilled = (left + segW * 0.5) <= clampedX;
        canvas.drawRect(segRect, isFilled ? _activePaint : _inactivePaint);
      }
      return;
    }

    final radius = switch (style) {
      AmbianceSliderStyle.reedPebble => const Radius.circular(3.0),
      AmbianceSliderStyle.etchedDiamond ||
      AmbianceSliderStyle.frostCrystal =>
        const Radius.circular(2.0),
      _ => const Radius.circular(1.5),
    };

    _inactivePaint.color = inactiveColor;
    _activePaint.color = activeColor;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), _inactivePaint);
    if (clampedX > rect.left) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(rect.left, rect.top, clampedX, rect.bottom),
          radius,
        ),
        _activePaint,
      );
    }

    // Architectural tick marks on Light / Ferrous
    if (style == AmbianceSliderStyle.swissTicked ||
        style == AmbianceSliderStyle.etchedDiamond) {
      final tickCount = (divisions != null && divisions! <= 12) ? divisions! : 8;
      _borderPaint
        ..color = borderColor.withValues(alpha: 0.75)
        ..strokeWidth = 1.0;
      for (int i = 0; i <= tickCount; i++) {
        final tx = rect.left + (rect.width * (i / tickCount));
        canvas.drawLine(
          Offset(tx, rect.bottom + 2.5),
          Offset(tx, rect.bottom + 5.0),
          _borderPaint,
        );
      }
    }
  }
}

class _AmbianceSliderThumbShape extends SliderComponentShape {
  final AmbianceSliderStyle style;
  final Color surfaceColor;
  final Color onPrimaryColor;

  static final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _strokePaint = Paint()..style = PaintingStyle.stroke;
  static final Path _diamondPath = Path();

  const _AmbianceSliderThumbShape({
    required this.style,
    required this.surfaceColor,
    required this.onPrimaryColor,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) {
    switch (style) {
      case AmbianceSliderStyle.kindleHardware:
        return const Size(14, 18);
      case AmbianceSliderStyle.steppedCursor:
        return const Size(8, 18);
      case AmbianceSliderStyle.reedPebble:
        return const Size(16, 14);
      default:
        return const Size(16, 16);
    }
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final thumbColor = sliderTheme.thumbColor ?? Colors.white;

    switch (style) {
      case AmbianceSliderStyle.kindleHardware:
        final rrect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: 14, height: 18),
          const Radius.circular(1),
        );
        _fillPaint.color = EInkTokens.carbonInk;
        canvas.drawRRect(rrect, _fillPaint);
        _strokePaint
          ..color = EInkTokens.paperSurface
          ..strokeWidth = 1.0;
        canvas.drawRRect(rrect, _strokePaint);
        break;

      case AmbianceSliderStyle.steppedCursor:
        final rect = Rect.fromCenter(center: center, width: 8, height: 18);
        _fillPaint.color = thumbColor;
        canvas.drawRect(rect, _fillPaint);
        break;

      case AmbianceSliderStyle.etchedDiamond:
      case AmbianceSliderStyle.frostCrystal:
        // Diamond / faceted crystal thumb (4-point rotated polygon)
        final double r = style == AmbianceSliderStyle.frostCrystal ? 8.5 : 8.0;
        _diamondPath
          ..reset()
          ..moveTo(center.dx, center.dy - r)
          ..lineTo(center.dx + r, center.dy)
          ..lineTo(center.dx, center.dy + r)
          ..lineTo(center.dx - r, center.dy)
          ..close();
        _fillPaint.color = thumbColor;
        canvas.drawPath(_diamondPath, _fillPaint);
        _strokePaint
          ..color = surfaceColor
          ..strokeWidth = 1.25;
        canvas.drawPath(_diamondPath, _strokePaint);
        break;

      case AmbianceSliderStyle.fountainWax:
        _fillPaint.color = surfaceColor;
        canvas.drawCircle(center, 8.0, _fillPaint);
        _strokePaint
          ..color = thumbColor
          ..strokeWidth = 2.0;
        canvas.drawCircle(center, 7.0, _strokePaint);
        _fillPaint.color = thumbColor;
        canvas.drawCircle(center, 2.8, _fillPaint);
        break;

      case AmbianceSliderStyle.swissTicked:
        _fillPaint.color = Colors.white;
        canvas.drawCircle(center, 8.0, _fillPaint);
        _strokePaint
          ..color = thumbColor
          ..strokeWidth = 2.25;
        canvas.drawCircle(center, 7.0, _strokePaint);
        break;

      case AmbianceSliderStyle.eclipseRing:
        _fillPaint.color = Colors.black;
        canvas.drawCircle(center, 8.0, _fillPaint);
        _strokePaint
          ..color = thumbColor
          ..strokeWidth = 2.0;
        canvas.drawCircle(center, 7.0, _strokePaint);
        break;

      case AmbianceSliderStyle.reedPebble:
        final pebble = RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: 16, height: 14),
          const Radius.circular(7),
        );
        _fillPaint.color = thumbColor;
        canvas.drawRRect(pebble, _fillPaint);
        _strokePaint
          ..color = surfaceColor
          ..strokeWidth = 1.25;
        canvas.drawRRect(pebble, _strokePaint);
        break;
    }
  }
}

// =============================================================================
// 3. AMBIANCE STEP & ACTION BUTTONS — Tactile Press Physics
// =============================================================================

/// Mechanical/tactile square step button (used in font size / layout steppers).
class AmbianceStepButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final String? tooltip;

  const AmbianceStepButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.size = 40,
    this.tooltip,
  });

  @override
  State<AmbianceStepButton> createState() => _AmbianceStepButtonState();
}

class _AmbianceStepButtonState extends State<AmbianceStepButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final enabled = widget.onPressed != null;
    final bool invert = _pressed &&
        (ambiance.motion.invertOnPress ||
            ambiance.appTheme == AppTheme.console);
    final double scale = (_pressed &&
            !ambiance.motion.invertOnPress &&
            !ambiance.motion.shouldDisableMotion(context))
        ? ambiance.motion.cardPressScale
        : 1.0;

    final Color bg = invert
        ? theme.colorScheme.primary
        : ambiance.surface.secondarySurface;
    final Color fg = invert
        ? theme.colorScheme.onPrimary
        : (ambiance.isEInk
            ? EInkTokens.carbonInk
            : theme.colorScheme.onSurface);
    final Color border = _pressed
        ? ambiance.surface.activeBorderColor
        : ambiance.surface.borderColor;

    Widget button = GestureDetector(
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: enabled
          ? (_) {
              setState(() => _pressed = false);
              HapticFeedback.selectionClick();
              widget.onPressed?.call();
            }
          : null,
      onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
      child: AnimatedScale(
        scale: scale,
        duration: ambiance.motion.effectiveDuration(
          context,
          const Duration(milliseconds: 90),
        ),
        curve: Curves.easeOut,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: bg.withValues(alpha: enabled ? 1.0 : 0.45),
            borderRadius: BorderRadius.circular(ambiance.radius.control),
            border: Border.all(
              color: (ambiance.isEInk ? EInkTokens.carbonInk : border)
                  .withValues(alpha: enabled ? 1.0 : 0.45),
              width: ambiance.surface.structuralBorderWidth,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 20,
            color: fg.withValues(alpha: enabled ? 1.0 : 0.45),
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      button = Tooltip(message: widget.tooltip!, child: button);
    }
    return button;
  }
}

/// Theme-native tactile action button for dialogs, sheets, and collections.
class AmbianceActionButton extends StatefulWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final bool isDestructive;
  final bool expand;
  final bool compact;

  const AmbianceActionButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
    this.isPrimary = false,
    this.isDestructive = false,
    this.expand = false,
    this.compact = false,
  });

  @override
  State<AmbianceActionButton> createState() => _AmbianceActionButtonState();
}

class _AmbianceActionButtonState extends State<AmbianceActionButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final enabled = widget.onPressed != null;
    final bool isEInk = ambiance.isEInk;
    final bool isConsole = ambiance.appTheme == AppTheme.console;

    // Strictly monochrome carbon ink in E-Ink even when destructive!
    final Color accentColor = isEInk
        ? EInkTokens.carbonInk
        : (widget.isDestructive
            ? theme.colorScheme.error
            : theme.colorScheme.primary);
    final Color onAccentColor = isEInk
        ? EInkTokens.paperSurface
        : (widget.isDestructive
            ? theme.colorScheme.onError
            : theme.colorScheme.onPrimary);

    final bool shouldInvert =
        _pressed && (ambiance.motion.invertOnPress || isConsole);

    late Color bg;
    late Color fg;
    late Color border;
    if (widget.isPrimary) {
      bg = shouldInvert ? ambiance.surface.primarySurface : accentColor;
      fg = shouldInvert ? accentColor : onAccentColor;
      border = accentColor;
    } else {
      bg = shouldInvert ? accentColor : ambiance.surface.secondarySurface;
      fg = shouldInvert
          ? onAccentColor
          : (widget.isDestructive && !isEInk
              ? theme.colorScheme.error
              : theme.colorScheme.onSurface);
      border = widget.isDestructive && !isEInk
          ? theme.colorScheme.error.withValues(alpha: 0.65)
          : (isEInk ? EInkTokens.carbonInk : ambiance.surface.borderColor);
    }

    final double scale = (_pressed &&
            !ambiance.motion.invertOnPress &&
            !ambiance.motion.shouldDisableMotion(context))
        ? ambiance.motion.cardPressScale
        : 1.0;

    final displayLabel = isConsole ? '[${widget.label.toUpperCase()}]' : widget.label;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled
            ? (_) {
                setState(() => _pressed = false);
                HapticFeedback.lightImpact();
                widget.onPressed?.call();
              }
            : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        child: AnimatedScale(
          scale: scale,
          duration: ambiance.motion.effectiveDuration(
            context,
            const Duration(milliseconds: 90),
          ),
          curve: Curves.easeOut,
          child: Container(
            width: widget.expand ? double.infinity : null,
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 12 : 16,
              vertical: widget.compact ? 8 : 11,
            ),
            decoration: BoxDecoration(
              color: bg.withValues(alpha: enabled ? 1.0 : 0.45),
              borderRadius: BorderRadius.circular(ambiance.radius.control),
              border: Border.all(
                color: border.withValues(alpha: enabled ? 1.0 : 0.45),
                width: ambiance.surface.structuralBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(
                    widget.icon,
                    size: widget.compact ? 16 : 18,
                    color: fg.withValues(alpha: enabled ? 1.0 : 0.45),
                  ),
                  const SizedBox(width: 7),
                ],
                Flexible(
                  child: Text(
                    displayLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (theme.textTheme.labelLarge ?? const TextStyle())
                        .copyWith(
                      color: fg.withValues(alpha: enabled ? 1.0 : 0.45),
                      fontWeight: FontWeight.w700,
                      fontSize: widget.compact ? 12.5 : 13.5,
                    ),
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

// =============================================================================
// 4. AMBIANCE PROGRESS BAR — 8 Distinct Linear Silhouettes
// =============================================================================

/// Theme-unified reading progress bar with smooth implicit value transitions
/// (`Duration.zero` on E-Ink and when reduced motion is enabled).
class AmbianceProgressBar extends StatelessWidget {
  final double progress;
  final double? height;
  final AppAmbianceTheme? ambianceOverride;

  const AmbianceProgressBar({
    super.key,
    required this.progress,
    this.height,
    this.ambianceOverride,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = ambianceOverride ?? context.ambiance;
    final style = ambiance.controls.progressBarStyle;
    final clamped = progress.clamp(0.0, 1.0);
    final double barHeight = height ??
        switch (style) {
          AmbianceProgressBarStyle.celestialFilament => 2.5,
          AmbianceProgressBarStyle.swissHairline => 3.0,
          AmbianceProgressBarStyle.segmentedBlocks => 6.0,
          AmbianceProgressBarStyle.organicRounded => 5.0,
          AmbianceProgressBarStyle.kindleSolid => 5.0,
          _ => 4.0,
        };

    final duration = ambiance.motion.effectiveDuration(
      context,
      ambiance.motion.microDuration,
    );

    if (duration == Duration.zero) {
      return SizedBox(
        height: barHeight,
        width: double.infinity,
        child: CustomPaint(
          painter: _AmbianceProgressPainter(
            progress: clamped,
            style: style,
            primaryColor: theme.colorScheme.primary,
            secondaryColor: theme.colorScheme.secondary,
            trackColor: ambiance.surface.borderColor.withValues(alpha: 0.45),
            borderColor: ambiance.surface.borderColor,
            surfaceColor: ambiance.surface.primarySurface,
          ),
        ),
      );
    }

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: clamped),
      duration: duration,
      curve: ambiance.motion.enterCurve,
      builder: (context, animatedValue, _) {
        return SizedBox(
          height: barHeight,
          width: double.infinity,
          child: CustomPaint(
            painter: _AmbianceProgressPainter(
              progress: animatedValue,
              style: style,
              primaryColor: theme.colorScheme.primary,
              secondaryColor: theme.colorScheme.secondary,
              trackColor: ambiance.surface.borderColor.withValues(alpha: 0.45),
              borderColor: ambiance.surface.borderColor,
              surfaceColor: ambiance.surface.primarySurface,
            ),
          ),
        );
      },
    );
  }
}

class _AmbianceProgressPainter extends CustomPainter {
  final double progress;
  final AmbianceProgressBarStyle style;
  final Color primaryColor;
  final Color secondaryColor;
  final Color trackColor;
  final Color borderColor;
  final Color surfaceColor;

  static final Paint _trackPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;

  const _AmbianceProgressPainter({
    required this.progress,
    required this.style,
    required this.primaryColor,
    required this.secondaryColor,
    required this.trackColor,
    required this.borderColor,
    required this.surfaceColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Offset.zero & size;
    final fillW = (size.width * progress).clamp(0.0, size.width);

    switch (style) {
      case AmbianceProgressBarStyle.kindleSolid:
        _trackPaint.color = EInkTokens.paperSurface;
        _fillPaint.color = EInkTokens.carbonInk;
        _strokePaint.color = EInkTokens.carbonInk;
        canvas.drawRect(rect, _trackPaint);
        if (fillW > 0) {
          canvas.drawRect(Rect.fromLTWH(0, 0, fillW, size.height), _fillPaint);
        }
        canvas.drawLine(Offset.zero, Offset(size.width, 0), _strokePaint);
        break;

      case AmbianceProgressBarStyle.segmentedBlocks:
        const int blocks = 14;
        const double gap = 2.0;
        final blockW = (size.width - gap * (blocks - 1)) / blocks;
        final activeBlocks = (progress * blocks).round();
        _fillPaint.color = primaryColor;
        _trackPaint.color = borderColor.withValues(alpha: 0.35);
        for (int i = 0; i < blocks; i++) {
          final x = i * (blockW + gap);
          canvas.drawRect(
            Rect.fromLTWH(x, 0, blockW, size.height),
            i < activeBlocks ? _fillPaint : _trackPaint,
          );
        }
        break;

      case AmbianceProgressBarStyle.copperCapped:
        final radius = Radius.circular(size.height / 2);
        _trackPaint.color = trackColor;
        canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), _trackPaint);
        if (fillW > 0) {
          _fillPaint.color = primaryColor;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(0, 0, fillW, size.height),
              radius,
            ),
            _fillPaint,
          );
          // Bright copper forge end-cap
          _fillPaint.color = const Color(0xFFFFB088);
          canvas.drawCircle(
            Offset(math.max(size.height / 2, fillW - 1.5), size.height / 2),
            size.height * 0.42,
            _fillPaint,
          );
        }
        break;

      case AmbianceProgressBarStyle.ribbonNotched:
        _trackPaint.color = trackColor;
        canvas.drawRect(
          Rect.fromLTWH(0, size.height * 0.35, size.width, size.height * 0.35),
          _trackPaint,
        );
        if (fillW > 0) {
          _fillPaint.color = primaryColor;
          canvas.drawRect(
            Rect.fromLTWH(0, size.height * 0.2, fillW, size.height * 0.6),
            _fillPaint,
          );
          // Small diamond bookmark notch at tip (zero-allocation scratch path)
          final cx = fillW.clamp(2.0, size.width - 2.0);
          final cy = size.height / 2;
          final r = size.height * 0.52;
          _notchPath
            ..reset()
            ..moveTo(cx, cy - r)
            ..lineTo(cx + r, cy)
            ..lineTo(cx, cy + r)
            ..lineTo(cx - r, cy)
            ..close();
          canvas.drawPath(_notchPath, _fillPaint);
        }
        break;

      case AmbianceProgressBarStyle.swissHairline:
        _trackPaint.color = trackColor;
        canvas.drawRect(rect, _trackPaint);
        if (fillW > 0) {
          _fillPaint.color = primaryColor;
          canvas.drawRect(Rect.fromLTWH(0, 0, fillW, size.height), _fillPaint);
        }
        break;

      case AmbianceProgressBarStyle.celestialFilament:
        _trackPaint.color = const Color(0xFF1A1D26);
        canvas.drawRect(rect, _trackPaint);
        if (fillW > 0) {
          _fillPaint.color = primaryColor;
          canvas.drawRect(Rect.fromLTWH(0, 0, fillW, size.height), _fillPaint);
          _fillPaint.color = const Color(0xFFD8DCE3);
          canvas.drawCircle(
            Offset(fillW.clamp(1.5, size.width - 1.5), size.height / 2),
            size.height * 0.55,
            _fillPaint,
          );
        }
        break;

      case AmbianceProgressBarStyle.organicRounded:
        final radius = Radius.circular(size.height / 2);
        _trackPaint.color = trackColor;
        canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), _trackPaint);
        if (fillW > 0) {
          _fillPaint.color = primaryColor;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(0, 0, fillW, size.height),
              radius,
            ),
            _fillPaint,
          );
        }
        break;

      case AmbianceProgressBarStyle.glacierGradient:
        final radius = Radius.circular(size.height * 0.45);
        _trackPaint.color = trackColor;
        canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), _trackPaint);
        if (fillW > 0) {
          final fillRect = Rect.fromLTWH(0, 0, fillW, size.height);
          // Key shader on full bar bounds so sibling books with different
          // progress share one cached shader and progressively reveal 0% -> 100%.
          _fillPaint.shader = _getGlacierShader(
            size.width,
            size.height,
            secondaryColor,
            primaryColor,
          );
          canvas.drawRRect(RRect.fromRectAndRadius(fillRect, radius), _fillPaint);
          _fillPaint.shader = null;
        }
        break;
    }
  }

  static final Path _notchPath = Path();
  static const int _maxGlacierShaders = 16;
  static final Map<String, Shader> _glacierShaderCache = <String, Shader>{};

  static Shader _getGlacierShader(
    double fullWidth,
    double height,
    Color startColor,
    Color endColor,
  ) {
    final int wKey = fullWidth.round();
    final int hKey = height.round();
    final int startArgb = startColor.toARGB32();
    final int endArgb = endColor.toARGB32();
    final String key = '${wKey}_${hKey}_${startArgb}_$endArgb';

    final existing = _glacierShaderCache[key];
    if (existing != null) return existing;

    if (_glacierShaderCache.length >= _maxGlacierShaders) {
      _glacierShaderCache.remove(_glacierShaderCache.keys.first);
    }
    final shader = LinearGradient(
      colors: <Color>[startColor, endColor],
    ).createShader(Rect.fromLTWH(0, 0, fullWidth, height));
    _glacierShaderCache[key] = shader;
    return shader;
  }

  @override
  bool shouldRepaint(covariant _AmbianceProgressPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.style != style ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.secondaryColor != secondaryColor ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.surfaceColor != surfaceColor;
}

// =============================================================================
// 5. AMBIANCE BADGE & SELECTION CHECKBOX
// =============================================================================

/// Theme-crafted format / metadata chip (`[EPUB]` on Console, sharp ink frame
/// on E-Ink, frost-rimmed badge on Nord, etc.).
class AmbianceBadge extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool isHighlighted;
  final bool compact;
  final AppAmbianceTheme? ambianceOverride;

  const AmbianceBadge({
    super.key,
    required this.label,
    this.icon,
    this.isHighlighted = false,
    this.compact = false,
    this.ambianceOverride,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = ambianceOverride ?? context.ambiance;
    final bool isEInk = ambiance.isEInk;
    final bool isConsole = ambiance.appTheme == AppTheme.console;

    final String text = isConsole ? '[${label.toUpperCase()}]' : label;
    final Color primary = theme.colorScheme.primary;
    final Color bg = isEInk
        ? (isHighlighted ? EInkTokens.carbonInk : Colors.transparent)
        : (isConsole
            ? (isHighlighted ? primary.withValues(alpha: 0.2) : Colors.black)
            : (isHighlighted
                ? primary.withValues(alpha: 0.16)
                : ambiance.surface.secondarySurface));
    final Color fg = isEInk
        ? (isHighlighted ? EInkTokens.paperSurface : EInkTokens.carbonInk)
        : (isHighlighted
            ? primary
            : theme.colorScheme.onSurface.withValues(alpha: 0.85));
    final Color border = isEInk
        ? EInkTokens.carbonInk
        : (isHighlighted
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1.5 : 3,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(ambiance.radius.badge),
        border: Border.all(
          color: border,
          width: ambiance.surface.hairlineBorderWidth,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 10 : 12, color: fg),
            const SizedBox(width: 3),
          ],
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontSize: compact ? 9.0 : 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: isConsole || isEInk ? 0.5 : 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Theme-unified selection checkbox badge for covers and list rows.
class AmbianceSelectionCheckbox extends StatelessWidget {
  final bool isSelected;
  final bool isMini;
  final AppAmbianceTheme? ambianceOverride;

  const AmbianceSelectionCheckbox({
    super.key,
    required this.isSelected,
    this.isMini = false,
    this.ambianceOverride,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = ambianceOverride ?? context.ambiance;
    final double size = isMini ? 16.0 : 22.0;
    final double iconSize = isMini ? 11.0 : 15.0;
    final bool sharp =
        ambiance.isEInk || ambiance.appTheme == AppTheme.console;

    if (ambiance.isEInk) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1.5),
        ),
        child: isSelected
            ? Icon(Icons.check, size: iconSize, color: EInkTokens.paperSurface)
            : null,
      );
    }

    return AnimatedContainer(
      duration: ambiance.motion.effectiveDuration(
        context,
        const Duration(milliseconds: 120),
      ),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isSelected
            ? theme.colorScheme.primary
            : ambiance.surface.primarySurface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(sharp ? 2.0 : size / 2.0),
        border: Border.all(
          color: isSelected
              ? theme.colorScheme.primary
              : ambiance.surface.activeBorderColor.withValues(alpha: 0.75),
          width: 1.5,
        ),
      ),
      child: isSelected
          ? Icon(Icons.check, size: iconSize, color: theme.colorScheme.onPrimary)
          : null,
    );
  }
}
