import 'package:flutter/material.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/reader/controllers/reader_chrome_controller.dart';

/// A shared shell widget that wraps reader content with chrome (UI overlays).
class ReaderShell extends StatelessWidget {
  /// The main reader content.
  final Widget body;

  /// The top bar widget (title, back button, actions).
  final Widget topBar;

  /// Optional bottom controls (page slider, TTS controls, etc.).
  final Widget? bottomControls;

  /// Controller for chrome visibility and lock mode.
  final ReaderChromeController chromeController;

  /// Optional callback for center tap (defaults to toggling chrome).
  final VoidCallback? onCenterTap;

  /// Optional callback for double tap (e.g., lock mode toggle).
  final VoidCallback? onDoubleTap;

  /// Optional gesture handler for horizontal drag end (page navigation).
  final GestureDragEndCallback? onHorizontalDragEnd;

  /// Optional gesture handler for vertical drag end (page navigation).
  final GestureDragEndCallback? onVerticalDragEnd;

  /// Animation duration for chrome show/hide.
  final Duration animationDuration;

  const ReaderShell({
    super.key,
    required this.body,
    required this.topBar,
    required this.chromeController,
    this.bottomControls,
    this.onCenterTap,
    this.onDoubleTap,
    this.onHorizontalDragEnd,
    this.onVerticalDragEnd,
    this.animationDuration = const Duration(milliseconds: 200),
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    return ListenableBuilder(
      listenable: chromeController,
      builder: (context, _) {
        final show = chromeController.showChrome;
        final effectiveDuration = ambiance.motion.effectiveDuration(
          context,
          show ? ambiance.motion.enterDuration : ambiance.motion.exitDuration,
        );
        final effectiveCurve =
            show ? ambiance.motion.enterCurve : ambiance.motion.exitCurve;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (details) => _handleTapUp(context, details),
          onDoubleTap: _handleDoubleTap,
          onHorizontalDragEnd: onHorizontalDragEnd,
          onVerticalDragEnd: onVerticalDragEnd,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Main content
              body,

              // Top bar
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnimatedSlide(
                  offset: show ? Offset.zero : const Offset(0, -1),
                  duration: effectiveDuration,
                  curve: effectiveCurve,
                  child: AnimatedOpacity(
                    opacity: show ? 1.0 : 0.0,
                    duration: effectiveDuration,
                    curve: effectiveCurve,
                    child: IgnorePointer(
                      ignoring: !show,
                      child: topBar,
                    ),
                  ),
                ),
              ),

              // Bottom controls
              if (bottomControls != null)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedSlide(
                    offset: show ? Offset.zero : const Offset(0, 1),
                    duration: effectiveDuration,
                    curve: effectiveCurve,
                    child: AnimatedOpacity(
                      opacity: show ? 1.0 : 0.0,
                      duration: effectiveDuration,
                      curve: effectiveCurve,
                      child: IgnorePointer(
                        ignoring: !show,
                        child: bottomControls,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _handleTapUp(BuildContext context, TapUpDetails details) {
    final box = context.findRenderObject() as RenderBox?;
    final viewportSize =
        (box != null && box.hasSize) ? box.size : MediaQuery.sizeOf(context);
    if (chromeController.isCenterTapLocal(details.localPosition, viewportSize)) {
      if (onCenterTap != null) {
        onCenterTap!();
      } else {
        chromeController.toggleChrome();
      }
    }
  }

  void _handleDoubleTap() {
    if (onDoubleTap != null) {
      onDoubleTap!();
    }
  }
}
