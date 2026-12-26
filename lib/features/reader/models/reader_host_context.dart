import 'package:flutter/widgets.dart';

/// How a reader screen is currently hosted in the widget tree.
enum ReaderDisplayMode {
  /// Standard full-screen reader inside MainActivity.
  fullScreen,

  /// Side-by-side pane inside SplitReaderScreen.
  split,

  /// Expanded floating reading card inside BubbleCanvasActivity.
  bubble,
}

/// Immutable configuration passed from a reader host to any mounted reader.
@immutable
class ReaderHostData {
  final ReaderDisplayMode mode;
  final bool manageSystemUi;
  final VoidCallback? onCollapseToBubble;
  final VoidCallback? onPromoteToFullApp;
  final VoidCallback? onMinimizeToBubble;

  /// Optional per-host memory and render budget overrides.
  final int? pdfMaxResidentPages;
  final int? pdfMaxTextureDimension;
  final double? pdfMaxDpr;
  final int? pdfMaxGpuBytes;
  final int? pdfPrefetchAhead;
  final int? pdfPrefetchBehind;
  final int? cbzMaxCacheSize;
  final int? cbzPrefetchRadius;
  final bool forceInstantPageTurn;

  const ReaderHostData({
    this.mode = ReaderDisplayMode.fullScreen,
    bool? manageSystemUi,
    this.onCollapseToBubble,
    this.onPromoteToFullApp,
    this.onMinimizeToBubble,
    this.pdfMaxResidentPages,
    this.pdfMaxTextureDimension,
    this.pdfMaxDpr,
    this.pdfMaxGpuBytes,
    this.pdfPrefetchAhead,
    this.pdfPrefetchBehind,
    this.cbzMaxCacheSize,
    this.cbzPrefetchRadius,
    this.forceInstantPageTurn = false,
  }) : manageSystemUi = manageSystemUi ?? (mode == ReaderDisplayMode.fullScreen);

  const ReaderHostData.fullScreen({
    this.onMinimizeToBubble,
    this.forceInstantPageTurn = false,
  })  : mode = ReaderDisplayMode.fullScreen,
        manageSystemUi = true,
        onCollapseToBubble = null,
        onPromoteToFullApp = null,
        pdfMaxResidentPages = null,
        pdfMaxTextureDimension = null,
        pdfMaxDpr = null,
        pdfMaxGpuBytes = null,
        pdfPrefetchAhead = null,
        pdfPrefetchBehind = null,
        cbzMaxCacheSize = null,
        cbzPrefetchRadius = null;

  const ReaderHostData.split({
    this.forceInstantPageTurn = false,
  })  : mode = ReaderDisplayMode.split,
        manageSystemUi = false,
        onCollapseToBubble = null,
        onPromoteToFullApp = null,
        onMinimizeToBubble = null,
        pdfMaxResidentPages = 4,
        pdfMaxTextureDimension = 1600,
        pdfMaxDpr = 2.0,
        pdfMaxGpuBytes = 24 << 20,
        pdfPrefetchAhead = 1,
        pdfPrefetchBehind = 1,
        cbzMaxCacheSize = 8,
        cbzPrefetchRadius = 1;

  const ReaderHostData.bubble({
    this.onCollapseToBubble,
    this.onPromoteToFullApp,
    this.pdfMaxResidentPages = 4,
    this.pdfMaxTextureDimension = 1600,
    this.pdfMaxDpr = 2.25,
    this.pdfMaxGpuBytes = 24 << 20,
    this.pdfPrefetchAhead = 1,
    this.pdfPrefetchBehind = 1,
    this.cbzMaxCacheSize = 6,
    this.cbzPrefetchRadius = 1,
    this.forceInstantPageTurn = false,
  })  : mode = ReaderDisplayMode.bubble,
        manageSystemUi = false,
        onMinimizeToBubble = null;

  bool get isFullScreen => mode == ReaderDisplayMode.fullScreen;
  bool get isSplit => mode == ReaderDisplayMode.split;
  bool get isBubble => mode == ReaderDisplayMode.bubble;

  ReaderHostData copyWith({
    ReaderDisplayMode? mode,
    bool? manageSystemUi,
    VoidCallback? onCollapseToBubble,
    VoidCallback? onPromoteToFullApp,
    VoidCallback? onMinimizeToBubble,
    int? pdfMaxResidentPages,
    int? pdfMaxTextureDimension,
    double? pdfMaxDpr,
    int? pdfMaxGpuBytes,
    int? pdfPrefetchAhead,
    int? pdfPrefetchBehind,
    int? cbzMaxCacheSize,
    int? cbzPrefetchRadius,
    bool? forceInstantPageTurn,
  }) {
    return ReaderHostData(
      mode: mode ?? this.mode,
      manageSystemUi: manageSystemUi ?? this.manageSystemUi,
      onCollapseToBubble: onCollapseToBubble ?? this.onCollapseToBubble,
      onPromoteToFullApp: onPromoteToFullApp ?? this.onPromoteToFullApp,
      onMinimizeToBubble: onMinimizeToBubble ?? this.onMinimizeToBubble,
      pdfMaxResidentPages: pdfMaxResidentPages ?? this.pdfMaxResidentPages,
      pdfMaxTextureDimension: pdfMaxTextureDimension ?? this.pdfMaxTextureDimension,
      pdfMaxDpr: pdfMaxDpr ?? this.pdfMaxDpr,
      pdfMaxGpuBytes: pdfMaxGpuBytes ?? this.pdfMaxGpuBytes,
      pdfPrefetchAhead: pdfPrefetchAhead ?? this.pdfPrefetchAhead,
      pdfPrefetchBehind: pdfPrefetchBehind ?? this.pdfPrefetchBehind,
      cbzMaxCacheSize: cbzMaxCacheSize ?? this.cbzMaxCacheSize,
      cbzPrefetchRadius: cbzPrefetchRadius ?? this.cbzPrefetchRadius,
      forceInstantPageTurn: forceInstantPageTurn ?? this.forceInstantPageTurn,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ReaderHostData &&
        other.mode == mode &&
        other.manageSystemUi == manageSystemUi &&
        (other.onCollapseToBubble != null) == (onCollapseToBubble != null) &&
        (other.onPromoteToFullApp != null) == (onPromoteToFullApp != null) &&
        (other.onMinimizeToBubble != null) == (onMinimizeToBubble != null) &&
        other.pdfMaxResidentPages == pdfMaxResidentPages &&
        other.pdfMaxTextureDimension == pdfMaxTextureDimension &&
        other.pdfMaxDpr == pdfMaxDpr &&
        other.pdfMaxGpuBytes == pdfMaxGpuBytes &&
        other.pdfPrefetchAhead == pdfPrefetchAhead &&
        other.pdfPrefetchBehind == pdfPrefetchBehind &&
        other.cbzMaxCacheSize == cbzMaxCacheSize &&
        other.cbzPrefetchRadius == cbzPrefetchRadius &&
        other.forceInstantPageTurn == forceInstantPageTurn;
  }

  @override
  int get hashCode => Object.hash(
        mode,
        manageSystemUi,
        onCollapseToBubble != null,
        onPromoteToFullApp != null,
        onMinimizeToBubble != null,
        pdfMaxResidentPages,
        pdfMaxTextureDimension,
        pdfMaxDpr,
        pdfMaxGpuBytes,
        pdfPrefetchAhead,
        pdfPrefetchBehind,
        cbzMaxCacheSize,
        cbzPrefetchRadius,
        forceInstantPageTurn,
      );
}

/// InheritedWidget communicating hosting mode, system UI ownership, bubble
/// callbacks, and cache/render caps to all 6 Ferrous reader screens.
class ReaderHostContext extends InheritedWidget {
  final ReaderHostData data;

  const ReaderHostContext({
    super.key,
    required this.data,
    required super.child,
  });

  /// Returns the nearest [ReaderHostData] and registers a dependency,
  /// defaulting to [ReaderHostData.fullScreen] when no host ancestor exists.
  static ReaderHostData of(BuildContext context) {
    final widget =
        context.dependOnInheritedWidgetOfExactType<ReaderHostContext>();
    return widget?.data ?? const ReaderHostData.fullScreen();
  }

  /// Reads the nearest [ReaderHostData] without registering a rebuild dependency.
  static ReaderHostData read(BuildContext context) {
    final widget = context.getInheritedWidgetOfExactType<ReaderHostContext>();
    return widget?.data ?? const ReaderHostData.fullScreen();
  }

  static ReaderHostContext? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ReaderHostContext>();
  }

  @override
  bool updateShouldNotify(covariant ReaderHostContext oldWidget) {
    return data != oldWidget.data;
  }
}
