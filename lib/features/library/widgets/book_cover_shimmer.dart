import 'package:flutter/material.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Animated shimmer skeleton placeholder for book covers, styled from the
/// active [AppAmbianceTheme] and respecting `MediaQuery.disableAnimationsOf`.
class BookCoverShimmer extends StatefulWidget {
  final String title;
  final String format;
  final double? height;
  final double? width;

  const BookCoverShimmer({
    super.key,
    required this.title,
    this.format = '',
    this.height,
    this.width,
  });

  @override
  State<BookCoverShimmer> createState() => _BookCoverShimmerState();
}

class _BookCoverShimmerState extends State<BookCoverShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ambiance = context.ambiance;
    final disableMotion = ambiance.motion.shouldDisableMotion(context);
    if (disableMotion) {
      if (_controller.isAnimating) _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;
    final disableMotion = ambiance.motion.shouldDisableMotion(context);
    final displayHeight = widget.height ?? 200;
    final isCompact = displayHeight < 100;

    final baseColor = ambiance.cover.shimmerBaseColor;
    final secondaryColor = ambiance.cover.shimmerSecondaryColor;
    final highlightColor = ambiance.cover.shimmerHighlightColor;
    final barColor = ambiance.isEInk
        ? const Color(0xFF1A1A18).withValues(alpha: 0.14)
        : (Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.black.withValues(alpha: 0.08));

    final staticSkeleton = isCompact
        ? _buildCompactSkeleton(displayHeight, barColor, ambiance.radius.badge)
        : _buildFullSkeleton(barColor, ambiance.radius.badge);

    if (disableMotion) {
      return Container(
        height: widget.height,
        width: widget.width,
        decoration: BoxDecoration(
          border: Border.all(
            color: ambiance.cover.frameBorderColor,
            width: ambiance.cover.frameBorderWidth,
          ),
          gradient: LinearGradient(
            colors: <Color>[baseColor, secondaryColor],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: staticSkeleton,
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      child: staticSkeleton,
      builder: (context, child) {
        final rawValue = _controller.value;
        // Stepped phosphor sweep on Console; smooth curved sweep elsewhere
        final double value = isConsole
            ? ((rawValue * 10).floor() / 10.0)
            : ambiance.motion.enterCurve.transform(rawValue);
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            border: isEInk || isConsole
                ? Border.all(
                    color: ambiance.cover.frameBorderColor,
                    width: ambiance.cover.frameBorderWidth,
                  )
                : null,
            gradient: LinearGradient(
              colors: <Color>[baseColor, secondaryColor],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: <Color>[
                  Colors.transparent,
                  highlightColor,
                  Colors.transparent,
                ],
                stops: const <double>[0.0, 0.5, 1.0],
                begin: Alignment(-2.0 + value * 4.0, 0),
                end: Alignment(-1.0 + value * 4.0, 0),
              ),
            ),
            child: child,
          ),
        );
      },
    );
  }

  Widget _buildCompactSkeleton(
    double displayHeight,
    Color barColor,
    double radius,
  ) {
    return Center(
      child: Container(
        width: displayHeight * 0.35,
        height: displayHeight * 0.35,
        decoration: BoxDecoration(
          color: barColor,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }

  Widget _buildFullSkeleton(Color barColor, double radius) {
    final barRadius = BorderRadius.circular(radius.clamp(2.0, 6.0));
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.topRight,
            child: Container(
              width: 32,
              height: 14,
              decoration: BoxDecoration(color: barColor, borderRadius: barRadius),
            ),
          ),
          const Spacer(),
          Container(
            width: double.infinity,
            height: 12,
            decoration: BoxDecoration(color: barColor, borderRadius: barRadius),
          ),
          const SizedBox(height: 6),
          Container(
            width: 80,
            height: 12,
            decoration: BoxDecoration(color: barColor, borderRadius: barRadius),
          ),
          const SizedBox(height: 8),
          Container(
            width: 60,
            height: 10,
            decoration: BoxDecoration(color: barColor, borderRadius: barRadius),
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
