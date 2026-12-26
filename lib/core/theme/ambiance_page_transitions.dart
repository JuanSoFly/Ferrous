import 'package:flutter/material.dart';

/// Custom reduced-motion-safe [PageTransitionsBuilder] suite giving every
/// [AppTheme] its own unmistakable navigation motion language.
///
/// All builders short-circuit directly to [child] when
/// [MediaQuery.disableAnimationsOf] is true (OS "Remove animations" setting),
/// and own/dispose their [CurvedAnimation]s via [_DisposedCurvedTransition]
/// so repeated builds never leak status listeners on the route controller.

class _DisposedCurvedTransition extends StatefulWidget {
  final Animation<double> animation;
  final Animation<double>? secondaryAnimation;
  final Curve curve;
  final Curve reverseCurve;
  final Curve? secondaryCurve;
  final Curve? secondaryReverseCurve;
  final Widget Function(
    Animation<double> primary,
    Animation<double>? secondary,
    Widget child,
  ) builder;
  final Widget child;

  const _DisposedCurvedTransition({
    required this.animation,
    this.secondaryAnimation,
    required this.curve,
    required this.reverseCurve,
    this.secondaryCurve,
    this.secondaryReverseCurve,
    required this.builder,
    required this.child,
  });

  @override
  State<_DisposedCurvedTransition> createState() =>
      _DisposedCurvedTransitionState();
}

class _DisposedCurvedTransitionState extends State<_DisposedCurvedTransition> {
  late CurvedAnimation _primary;
  CurvedAnimation? _secondary;

  @override
  void initState() {
    super.initState();
    _primary = CurvedAnimation(
      parent: widget.animation,
      curve: widget.curve,
      reverseCurve: widget.reverseCurve,
    );
    if (widget.secondaryAnimation != null) {
      _secondary = CurvedAnimation(
        parent: widget.secondaryAnimation!,
        curve: widget.secondaryCurve ?? Curves.easeOutCubic,
        reverseCurve: widget.secondaryReverseCurve ?? Curves.easeInCubic,
      );
    }
  }

  @override
  void didUpdateWidget(covariant _DisposedCurvedTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _primary.dispose();
      _primary = CurvedAnimation(
        parent: widget.animation,
        curve: widget.curve,
        reverseCurve: widget.reverseCurve,
      );
    } else {
      _primary.curve = widget.curve;
      _primary.reverseCurve = widget.reverseCurve;
    }

    if (oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _secondary?.dispose();
      _secondary = widget.secondaryAnimation != null
          ? CurvedAnimation(
              parent: widget.secondaryAnimation!,
              curve: widget.secondaryCurve ?? Curves.easeOutCubic,
              reverseCurve: widget.secondaryReverseCurve ?? Curves.easeInCubic,
            )
          : null;
    } else if (_secondary != null) {
      _secondary!.curve = widget.secondaryCurve ?? Curves.easeOutCubic;
      _secondary!.reverseCurve =
          widget.secondaryReverseCurve ?? Curves.easeInCubic;
    }
  }

  @override
  void dispose() {
    _primary.dispose();
    _secondary?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(_primary, _secondary, widget.child);
  }
}

/// 1. Ferrous — Weighted Mechanical Inertia:
/// Forge lateral slide with a subtle 0.97 -> 1.0 depth settle and faster exit.
class FerrousForgePageTransitionsBuilder extends PageTransitionsBuilder {
  const FerrousForgePageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.08, 0.0),
    end: Offset.zero,
  );
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.97,
    end: 1.0,
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      curve: Curves.easeOutQuart,
      reverseCurve: const Interval(0.0, 0.65, curve: Curves.easeInCubic),
      child: child,
      builder: (primary, _, content) => FadeTransition(
        opacity: _fadeTween.animate(primary),
        child: SlideTransition(
          position: _slideTween.animate(primary),
          child: ScaleTransition(
            scale: _scaleTween.animate(primary),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 2. Console — Snappy Stepped Telemetry:
/// Fast CRT vertical reveal + crisp exponential fade (asymmetric faster exit).
class ConsoleTerminalPageTransitionsBuilder extends PageTransitionsBuilder {
  const ConsoleTerminalPageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.0, -0.025),
    end: Offset.zero,
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      curve: const Interval(0.0, 0.62, curve: Curves.easeOutExpo),
      reverseCurve: const Interval(0.0, 0.42, curve: Curves.easeInExpo),
      child: child,
      builder: (primary, _, content) => FadeTransition(
        opacity: _fadeTween.animate(primary),
        child: SlideTransition(
          position: _slideTween.animate(primary),
          child: content,
        ),
      ),
    );
  }
}

/// 3. Sepia — Graceful Folio Flow:
/// Gentle book-leaf horizontal slide-and-fade with editorial deceleration.
class SepiaFolioPageTransitionsBuilder extends PageTransitionsBuilder {
  const SepiaFolioPageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.14, 0.0),
    end: Offset.zero,
  );
  static final Animatable<Offset> _secondarySlideTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.04, 0.0),
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      curve: Curves.easeInOutCubicEmphasized,
      reverseCurve: const Interval(0.0, 0.68, curve: Curves.easeInCubic),
      secondaryCurve: Curves.easeOutCubic,
      secondaryReverseCurve: Curves.easeInCubic,
      child: child,
      builder: (primary, secondary, content) => SlideTransition(
        position: _secondarySlideTween.animate(secondary!),
        child: FadeTransition(
          opacity: _fadeTween.animate(primary),
          child: SlideTransition(
            position: _slideTween.animate(primary),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 4. Light — Crisp Architectural Spring:
/// Shared-axis horizontal slide and clean gallery fade.
class LightSwissPageTransitionsBuilder extends PageTransitionsBuilder {
  const LightSwissPageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.10, 0.0),
    end: Offset.zero,
  );
  static final Animatable<Offset> _secondarySlideTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.03, 0.0),
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      curve: const Interval(0.0, 0.88, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.0, 0.58, curve: Curves.easeInCubic),
      secondaryCurve: Curves.easeOutCubic,
      secondaryReverseCurve: Curves.easeInCubic,
      child: child,
      builder: (primary, secondary, content) => SlideTransition(
        position: _secondarySlideTween.animate(secondary!),
        child: FadeTransition(
          opacity: _fadeTween.animate(primary),
          child: SlideTransition(
            position: _slideTween.animate(primary),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 5. OLED Midnight — Silky Weightless Drift:
/// Pure dark-fade + subtle 0.985 -> 1.0 zoom with zero white flash in bed.
class OledDriftPageTransitionsBuilder extends PageTransitionsBuilder {
  const OledDriftPageTransitionsBuilder();

  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.985,
    end: 1.0,
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      curve: Curves.easeOutQuint,
      reverseCurve: const Interval(0.0, 0.65, curve: Curves.easeInCubic),
      child: child,
      builder: (primary, _, content) => FadeTransition(
        opacity: _fadeTween.animate(primary),
        child: ScaleTransition(
          scale: _scaleTween.animate(primary),
          child: content,
        ),
      ),
    );
  }
}

/// 6. Matcha — Organic Calm Bloom:
/// Gentle vertical rise (dy: 0.03 -> 0) and restorative fade.
class MatchaBloomPageTransitionsBuilder extends PageTransitionsBuilder {
  const MatchaBloomPageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.0, 0.03),
    end: Offset.zero,
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: const Interval(0.0, 0.62, curve: Curves.easeInCubic),
      child: child,
      builder: (primary, _, content) => FadeTransition(
        opacity: _fadeTween.animate(primary),
        child: SlideTransition(
          position: _slideTween.animate(primary),
          child: content,
        ),
      ),
    );
  }
}

/// 7. Nord Arctic — Glacial Crisp Glide:
/// Low-friction lateral slide with zero overshoot or wobble.
class NordGlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const NordGlidePageTransitionsBuilder();

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.11, 0.0),
    end: Offset.zero,
  );
  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    return _DisposedCurvedTransition(
      animation: animation,
      curve: const Interval(0.0, 0.82, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.0, 0.55, curve: Curves.easeInCubic),
      child: child,
      builder: (primary, _, content) => FadeTransition(
        opacity: _fadeTween.animate(primary),
        child: SlideTransition(
          position: _slideTween.animate(primary),
          child: content,
        ),
      ),
    );
  }
}

/// 8. E-Ink Paper — 0ms Hardware E-Ink Refresh:
/// Instant cut with zero animation frames.
class InstantEInkPageTransitionsBuilder extends PageTransitionsBuilder {
  const InstantEInkPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

/// Maps [builder] across all [TargetPlatform] entries in a [PageTransitionsTheme].
PageTransitionsTheme buildPlatformPageTransitionsTheme(
  PageTransitionsBuilder builder,
) {
  return PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      for (final platform in TargetPlatform.values) platform: builder,
    },
  );
}
