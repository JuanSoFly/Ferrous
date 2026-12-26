import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:ferrous/features/reader/widgets/table_gesture_coordinator.dart';
import 'package:ferrous/features/reader/widgets/table_theme_tokens.dart';

/// A responsive, theme-aware interactive wrapper for wide scrollable HTML tables.
///
/// Features:
/// - Native `SingleChildScrollView` horizontal scrolling with fling momentum.
/// - Cooperative directional gesture handoff with `RealisticPageTurn` / `PageView`
///   via [TableGestureCoordinatorScope] (edge drags turn pages naturally).
/// - Responsive header bar adapting cleanly down to narrow Split View panes and
///   Floating Bubbles with zero `RenderFlex` overflow.
/// - Tap-absorbing header/chevrons so edge taps never accidentally turn pages.
/// - Subtle left/right scroll edge-fade cues (disabled in E-Ink mode).
/// - Safe `TableFullScreenViewer` rebuilt from [fullViewBuilder] so live reader
///   `GlobalKey`s (such as `ttsHighlightKey`) are never mounted twice.
class HtmlTableViewer extends StatefulWidget {
  final Widget child;
  final TableThemeTokens? tokens;
  final String? title;
  final String? dimensionsLabel;
  final double? naturalTableWidth;
  final WidgetBuilder? fullViewBuilder;

  const HtmlTableViewer({
    super.key,
    required this.child,
    this.tokens,
    this.title,
    this.dimensionsLabel,
    this.naturalTableWidth,
    this.fullViewBuilder,
  });

  @override
  State<HtmlTableViewer> createState() => _HtmlTableViewerState();
}

class _HtmlTableViewerState extends State<HtmlTableViewer> {
  final ScrollController _scrollController = ScrollController();
  TableGestureCoordinator? _coordinator;
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  bool _pointerActive = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateScrollMetrics);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScrollMetrics();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _coordinator = TableGestureCoordinatorScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(HtmlTableViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScrollMetrics();
    });
  }

  void _updateScrollMetrics() {
    if (!mounted || !_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    final currentOffset = _scrollController.offset;
    final canLeft = currentOffset > 2.0;
    final canRight = currentOffset < (maxExtent - 2.0);

    if (_pointerActive) {
      _coordinator?.updateScrollState(
        canScrollLeft: canLeft,
        canScrollRight: canRight,
      );
    }

    if (canLeft != _canScrollLeft || canRight != _canScrollRight) {
      setState(() {
        _canScrollLeft = canLeft;
        _canScrollRight = canRight;
      });
    }
  }

  @override
  void dispose() {
    if (_pointerActive) {
      _coordinator?.clearActiveTable();
    }
    _scrollController.removeListener(_updateScrollMetrics);
    _scrollController.dispose();
    super.dispose();
  }

  TableThemeTokens _resolveFallbackTokens(BuildContext context) {
    if (widget.tokens != null) return widget.tokens!;
    final scheme = Theme.of(context).colorScheme;
    return TableThemeTokens(
      cardBackground: scheme.surface,
      headerBackground: scheme.surfaceContainerHigh,
      zebraBackground: scheme.surfaceContainerLowest,
      cellBorderColor: scheme.outlineVariant,
      outerBorderColor: scheme.outlineVariant,
      cellBorderWidth: 0.75,
      outerBorderWidth: 1.0,
      textColor: scheme.onSurface,
      secondaryTextColor: scheme.onSurfaceVariant,
      accentColor: scheme.primary,
      borderRadius: 8.0,
      elevation: 0.0,
      motionDuration: const Duration(milliseconds: 200),
      isEInk: false,
      isDarkSurface: scheme.brightness == Brightness.dark,
    );
  }

  void _scrollBy(double delta, TableThemeTokens tokens) {
    if (!_scrollController.hasClients) return;
    final target = (_scrollController.offset + delta).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    if (tokens.isEInk || tokens.motionDuration == Duration.zero) {
      _scrollController.jumpTo(target);
    } else {
      _scrollController.animateTo(
        target,
        duration: tokens.motionDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _handlePointerDown(PointerDownEvent _) {
    _pointerActive = true;
    final hasClients = _scrollController.hasClients;
    final maxExtent = hasClients ? _scrollController.position.maxScrollExtent : 0.0;
    final offset = hasClients ? _scrollController.offset : 0.0;
    final canLeft = hasClients && offset > 2.0;
    final canRight = hasClients && offset < (maxExtent - 2.0);
    _coordinator?.registerActiveTable(
      canScrollLeft: canLeft,
      canScrollRight: canRight,
    );
  }

  void _handlePointerEnd() {
    if (!_pointerActive) return;
    _pointerActive = false;
    _coordinator?.clearActiveTable();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = _resolveFallbackTokens(context);
    final hasOverflow = _canScrollLeft || _canScrollRight;
    final headerTitle = (widget.title != null && widget.title!.trim().isNotEmpty)
        ? widget.title!.trim()
        : 'Table';

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12.0),
      decoration: BoxDecoration(
        color: tokens.cardBackground,
        border: Border.all(
          color: tokens.outerBorderColor,
          width: tokens.outerBorderWidth,
        ),
        borderRadius: BorderRadius.circular(tokens.borderRadius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Tap-absorbing responsive header bar (never triggers reader edge tap zones)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 5.0),
              decoration: BoxDecoration(
                color: tokens.headerBackground,
                border: Border(
                  bottom: BorderSide(
                    color: tokens.cellBorderColor,
                    width: tokens.cellBorderWidth,
                  ),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final isWide = width >= 260.0;
                  final isMedium = width >= 160.0 && width < 260.0;

                  return Row(
                    children: [
                      if (isWide || isMedium) ...[
                        Icon(
                          Icons.table_chart_outlined,
                          size: 14,
                          color: tokens.accentColor,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Expanded(
                        child: Text(
                          headerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textColor,
                          ),
                        ),
                      ),
                      if (isWide &&
                          widget.dimensionsLabel != null &&
                          hasOverflow) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: tokens.cellBorderColor,
                              width: 0.75,
                            ),
                            borderRadius: BorderRadius.circular(
                              tokens.isEInk ? 2.0 : 4.0,
                            ),
                          ),
                          child: Text(
                            widget.dimensionsLabel!,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: tokens.secondaryTextColor,
                            ),
                          ),
                        ),
                      ],
                      if (hasOverflow && (isWide || isMedium)) ...[
                        const SizedBox(width: 2),
                        _HeaderIconButton(
                          icon: Icons.chevron_left_rounded,
                          tooltip: 'Scroll left',
                          enabled: _canScrollLeft,
                          tokens: tokens,
                          onTap: () => _scrollBy(-160.0, tokens),
                        ),
                        _HeaderIconButton(
                          icon: Icons.chevron_right_rounded,
                          tooltip: 'Scroll right',
                          enabled: _canScrollRight,
                          tokens: tokens,
                          onTap: () => _scrollBy(160.0, tokens),
                        ),
                      ],
                      const SizedBox(width: 2),
                      _ExpandButton(
                        showLabel: isWide,
                        tokens: tokens,
                        onTap: () => openTableFullScreenViewer(
                          context: context,
                          tokens: tokens,
                          title: headerTitle,
                          naturalTableWidth: widget.naturalTableWidth,
                          fullViewBuilder:
                              widget.fullViewBuilder ?? (_) => widget.child,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          // Native horizontal scrolling table body with cooperative pointer tracking
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _handlePointerDown,
            onPointerUp: (_) => _handlePointerEnd(),
            onPointerCancel: (_) => _handlePointerEnd(),
            child: Stack(
              children: [
                Scrollbar(
                  controller: _scrollController,
                  thumbVisibility: hasOverflow,
                  interactive: true,
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    child: widget.child,
                  ),
                ),
                if (!tokens.isEInk && _canScrollLeft)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 18,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              tokens.cardBackground.withValues(alpha: 0.85),
                              tokens.cardBackground.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!tokens.isEInk && _canScrollRight)
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    width: 18,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerRight,
                            end: Alignment.centerLeft,
                            colors: [
                              tokens.cardBackground.withValues(alpha: 0.85),
                              tokens.cardBackground.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

final Animatable<double> _tableFadeCurve = CurveTween(curve: Curves.easeOut);
final Animatable<double> _tableScaleCurve = Tween<double>(
  begin: 0.96,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

/// Opens [TableFullScreenViewer] respecting E-Ink instant motion, OS reduced
/// motion, and surface tokens without allocating undisposed [CurvedAnimation]s.
Future<void> openTableFullScreenViewer({
  required BuildContext context,
  required TableThemeTokens tokens,
  required WidgetBuilder fullViewBuilder,
  String? title,
  double? naturalTableWidth,
}) {
  final disableMotion =
      tokens.isEInk || MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Table Viewer',
    barrierColor: tokens.isEInk
        ? tokens.cardBackground.withValues(alpha: 0.96)
        : Colors.black.withValues(alpha: 0.72),
    transitionDuration: disableMotion ? Duration.zero : tokens.motionDuration,
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      return TableFullScreenViewer(
        tokens: tokens,
        title: title,
        naturalTableWidth: naturalTableWidth,
        tableBuilder: fullViewBuilder,
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      if (disableMotion) return child;
      return FadeTransition(
        opacity: animation.drive(_tableFadeCurve),
        child: ScaleTransition(
          scale: animation.drive(_tableScaleCurve),
          child: child,
        ),
      );
    },
  );
}

class _HeaderIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool enabled;
  final TableThemeTokens tokens;
  final VoidCallback onTap;

  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(3.0),
          child: Icon(
            icon,
            size: 18,
            color: enabled
                ? tokens.accentColor
                : tokens.secondaryTextColor.withValues(alpha: 0.35),
          ),
        ),
      ),
    );
  }
}

class _ExpandButton extends StatelessWidget {
  final bool showLabel;
  final TableThemeTokens tokens;
  final VoidCallback onTap;

  const _ExpandButton({
    required this.showLabel,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Full View',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: showLabel ? 7.0 : 4.0,
            vertical: 3.0,
          ),
          decoration: BoxDecoration(
            border: Border.all(
              color: tokens.cellBorderColor,
              width: tokens.cellBorderWidth,
            ),
            borderRadius: BorderRadius.circular(tokens.isEInk ? 2.0 : 5.0),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.open_in_full_rounded,
                size: 12,
                color: tokens.accentColor,
              ),
              if (showLabel) ...[
                const SizedBox(width: 4),
                Text(
                  'Full View',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.accentColor,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A dedicated full-screen interactive viewer for HTML tables.
///
/// Always rebuilds a fresh table subtree via [tableBuilder] (or falls back to
/// [tableWidget] for legacy callers) so live reader `GlobalKey`s are never
/// duplicated across the overlay and background reader.
class TableFullScreenViewer extends StatefulWidget {
  final Widget? tableWidget;
  final WidgetBuilder? tableBuilder;
  final TableThemeTokens? tokens;
  final String? title;
  final double? naturalTableWidth;

  const TableFullScreenViewer({
    super.key,
    this.tableWidget,
    this.tableBuilder,
    this.tokens,
    this.title,
    this.naturalTableWidth,
  }) : assert(
          tableWidget != null || tableBuilder != null,
          'Either tableWidget or tableBuilder must be provided.',
        );

  @override
  State<TableFullScreenViewer> createState() => _TableFullScreenViewerState();
}

class _TableFullScreenViewerState extends State<TableFullScreenViewer> {
  final TransformationController _transformController = TransformationController();
  final GlobalKey _contentKey = GlobalKey();
  Size _viewportSize = Size.zero;

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  double _measureContentWidth() {
    final renderObj = _contentKey.currentContext?.findRenderObject();
    if (renderObj is RenderBox && renderObj.hasSize && renderObj.size.width > 0) {
      return renderObj.size.width;
    }
    return widget.naturalTableWidth ?? math.max(1.0, _viewportSize.width - 32.0);
  }

  void _fitToWidth() {
    if (_viewportSize.width <= 0) return;
    final contentWidth = _measureContentWidth();
    final fitScale = ((_viewportSize.width - 24.0) / math.max(1.0, contentWidth))
        .clamp(0.2, 1.0);
    final tx = math.max(0.0, (_viewportSize.width - contentWidth * fitScale) / 2.0);
    _transformController.value = Matrix4.identity()
      ..translateByDouble(tx, 12.0, 0.0, 1.0)
      ..scaleByDouble(fitScale, fitScale, 1.0, 1.0);
  }

  void _zoomBy(double factor) {
    final currentScale = _transformController.value.getMaxScaleOnAxis();
    final newScale = (currentScale * factor).clamp(0.2, 4.5);
    if ((newScale - currentScale).abs() < 0.001) return;

    if (_viewportSize.width <= 0 || _viewportSize.height <= 0) {
      _transformController.value = Matrix4.identity()
        ..scaleByDouble(newScale, newScale, 1.0, 1.0);
      return;
    }

    final center = Offset(_viewportSize.width / 2.0, _viewportSize.height / 2.0);
    final sceneCenter = _transformController.toScene(center);
    _transformController.value = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0.0, 1.0)
      ..scaleByDouble(newScale, newScale, 1.0, 1.0)
      ..translateByDouble(-sceneCenter.dx, -sceneCenter.dy, 0.0, 1.0);
  }

  void _zoomIn() => _zoomBy(1.25);
  void _zoomOut() => _zoomBy(1 / 1.25);

  TableThemeTokens _resolveTokens(BuildContext context) {
    if (widget.tokens != null) return widget.tokens!;
    final scheme = Theme.of(context).colorScheme;
    return TableThemeTokens(
      cardBackground: scheme.surface,
      headerBackground: scheme.surfaceContainerHigh,
      zebraBackground: scheme.surfaceContainerLowest,
      cellBorderColor: scheme.outlineVariant,
      outerBorderColor: scheme.outlineVariant,
      cellBorderWidth: 0.75,
      outerBorderWidth: 1.0,
      textColor: scheme.onSurface,
      secondaryTextColor: scheme.onSurfaceVariant,
      accentColor: scheme.primary,
      borderRadius: 8.0,
      elevation: 0.0,
      motionDuration: const Duration(milliseconds: 200),
      isEInk: false,
      isDarkSurface: scheme.brightness == Brightness.dark,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = _resolveTokens(context);
    final displayTitle = (widget.title != null && widget.title!.trim().isNotEmpty)
        ? widget.title!.trim()
        : 'Table Viewer';

    final builtTable = widget.tableBuilder != null
        ? Builder(builder: widget.tableBuilder!)
        : widget.tableWidget!;

    return Scaffold(
      backgroundColor: tokens.cardBackground,
      appBar: AppBar(
        backgroundColor: tokens.cardBackground,
        foregroundColor: tokens.textColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: tokens.textColor,
              ),
            ),
            Text(
              'Pinch to zoom • Pan all columns & rows',
              style: TextStyle(
                fontSize: 11,
                color: tokens.secondaryTextColor,
              ),
            ),
          ],
        ),
        leading: IconButton(
          icon: Icon(Icons.close_rounded, color: tokens.textColor),
          tooltip: 'Close',
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.fit_screen_rounded, color: tokens.accentColor),
            tooltip: 'Fit Width',
            onPressed: _fitToWidth,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1.0),
          child: Divider(
            height: 1.0,
            color: tokens.outerBorderColor,
          ),
        ),
      ),
      body: Stack(
        children: [
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _viewportSize = constraints.biggest;
                return SelectionArea(
                  child: InteractiveViewer(
                    transformationController: _transformController,
                    minScale: 0.2,
                    maxScale: 4.5,
                    boundaryMargin: const EdgeInsets.all(120.0),
                    constrained: false,
                    child: Padding(
                      key: _contentKey,
                      padding: const EdgeInsets.all(16.0),
                      child: MediaQuery(
                        data: MediaQuery.of(context)
                            .copyWith(textScaler: TextScaler.noScaling),
                        child: builtTable,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // Floating Thumb-Friendly Zoom Controls (zero elevation for E-Ink fidelity)
          Positioned(
            right: 16.0,
            bottom: 24.0,
            child: Material(
              elevation: tokens.elevation,
              borderRadius: BorderRadius.circular(tokens.isEInk ? 2.0 : 24.0),
              color: tokens.headerBackground,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.isEInk ? 2.0 : 24.0),
                  border: Border.all(
                    color: tokens.outerBorderColor,
                    width: tokens.outerBorderWidth,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.remove_rounded,
                        size: 20,
                        color: tokens.textColor,
                      ),
                      tooltip: 'Zoom Out',
                      onPressed: _zoomOut,
                    ),
                    Container(
                      width: 1.0,
                      height: 20.0,
                      color: tokens.cellBorderColor,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.fit_screen_rounded,
                        size: 18,
                        color: tokens.accentColor,
                      ),
                      tooltip: 'Fit Width',
                      onPressed: _fitToWidth,
                    ),
                    Container(
                      width: 1.0,
                      height: 20.0,
                      color: tokens.cellBorderColor,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.add_rounded,
                        size: 20,
                        color: tokens.textColor,
                      ),
                      tooltip: 'Zoom In',
                      onPressed: _zoomIn,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
