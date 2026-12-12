import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Layer 2 runtime safety net for paged reader views.
/// Inspects the real rendered `child.size.height` during Flutter's normal
/// layout pass (zero extra layout passes, zero overhead on clean pages).
/// If `child.size.height > maxAllowedHeight + 1.0`, notifies [onOverflow] via
/// a deduplicated post-frame callback so the paged viewer can re-paginate in place.
class PageOverflowGuard extends SingleChildRenderObjectWidget {
  final double maxAllowedHeight;
  final String sliceKey;
  final void Function(double actualHeight, double overflowPx)? onOverflow;

  const PageOverflowGuard({
    super.key,
    required this.maxAllowedHeight,
    required this.sliceKey,
    this.onOverflow,
    required Widget child,
  }) : super(child: child);

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPageOverflowGuard(
      maxAllowedHeight: maxAllowedHeight,
      sliceKey: sliceKey,
      onOverflow: onOverflow,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    if (renderObject is _RenderPageOverflowGuard) {
      renderObject
        ..maxAllowedHeight = maxAllowedHeight
        ..sliceKey = sliceKey
        ..onOverflow = onOverflow;
    }
  }
}

class _RenderPageOverflowGuard extends RenderProxyBox {
  double _maxAllowedHeight;
  String _sliceKey;
  void Function(double actualHeight, double overflowPx)? onOverflow;
  String? _lastReportedSliceKey;

  _RenderPageOverflowGuard({
    required double maxAllowedHeight,
    required String sliceKey,
    this.onOverflow,
  })  : _maxAllowedHeight = maxAllowedHeight,
        _sliceKey = sliceKey;

  double get maxAllowedHeight => _maxAllowedHeight;
  set maxAllowedHeight(double value) {
    if (_maxAllowedHeight == value) return;
    _maxAllowedHeight = value;
    _lastReportedSliceKey = null;
    markNeedsLayout();
  }

  String get sliceKey => _sliceKey;
  set sliceKey(String value) {
    if (_sliceKey == value) return;
    _sliceKey = value;
    _lastReportedSliceKey = null;
    markNeedsLayout();
  }


  @override
  void performLayout() {
    super.performLayout();
    final callback = onOverflow;
    final currentChild = child;
    if (currentChild == null || callback == null) return;

    final actualHeight = currentChild.size.height;
    final overflowPx = actualHeight - maxAllowedHeight;
    if (overflowPx > 1.0 && _lastReportedSliceKey != sliceKey) {
      _lastReportedSliceKey = sliceKey;
      final reportedKey = sliceKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_lastReportedSliceKey == reportedKey) {
          callback(actualHeight, overflowPx);
        }
      });
    }
  }
}
