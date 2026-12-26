import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/src/rust/api/pdf.dart';
import '../controllers/pdf_page_controller.dart';
import '../controllers/pdf_tts_controller.dart';
import '../controllers/reader_chrome_controller.dart';
import '../controllers/reader_mode_controller.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';
import 'realistic_page_turn.dart';
import 'pdf_page_view_item.dart';
import 'package:ferrous/features/reader/widgets/reader_error_view.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class PdfPageViewer extends StatefulWidget {
  final PdfPageController pageController;
  final PdfTtsController ttsController;
  final ReaderChromeController chromeController;
  final ReaderModeController modeController;
  final TransformationController transformController;
  final GlobalKey pageImageKey;
  final VoidCallback? onLockedTap;

  const PdfPageViewer({
    super.key,
    required this.pageController,
    required this.ttsController,
    required this.chromeController,
    required this.modeController,
    required this.transformController,
    required this.pageImageKey,
    this.onLockedTap,
  });

  @override
  State<PdfPageViewer> createState() => _PdfPageViewerState();
}

class _PdfPageViewerState extends State<PdfPageViewer> {
  late PageController _viewPageController;
  bool _syncing = false;
  late int _lastPageCount;
  late bool _lastIsLoading;
  String? _lastError;
  late ReadingMode _lastReadingMode;

  // Active pointer tracking for multi-touch gestures & pinch zoom
  int _activePointers = 0;
  Offset? _pointerDownPos;
  bool _isMultiTouchZooming = false;

  // Double-tap and tap arbitration
  Timer? _singleTapTimer;
  Timer? _zoomRenderDebounce;
  Offset? _lastTapGlobalPos;
  DateTime? _lastTapTime;

  @override
  void initState() {
    super.initState();
    _viewPageController = PageController(
      initialPage: widget.pageController.pageIndex,
    );
    _lastPageCount = widget.pageController.pageCount;
    _lastIsLoading = widget.pageController.isLoading;
    _lastError = widget.pageController.error;
    _lastReadingMode = widget.pageController.readingMode;
    widget.pageController.addListener(_onPageControllerChanged);
    widget.transformController.addListener(_onTransformChanged);
    widget.ttsController.pdfTransformController = widget.transformController;
  }

  @override
  void didUpdateWidget(PdfPageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageController != widget.pageController) {
      oldWidget.pageController.removeListener(_onPageControllerChanged);
      widget.pageController.addListener(_onPageControllerChanged);
    }
    if (oldWidget.transformController != widget.transformController) {
      oldWidget.transformController.removeListener(_onTransformChanged);
      widget.transformController.addListener(_onTransformChanged);
      widget.ttsController.pdfTransformController = widget.transformController;
    }
  }

  @override
  void dispose() {
    _singleTapTimer?.cancel();
    _zoomRenderDebounce?.cancel();
    widget.pageController.removeListener(_onPageControllerChanged);
    widget.transformController.removeListener(_onTransformChanged);
    _viewPageController.dispose();
    super.dispose();
  }

  void _onPageControllerChanged() {
    if (_syncing) return;
    final pc = widget.pageController;
    final structuralChanged = pc.pageCount != _lastPageCount ||
        pc.isLoading != _lastIsLoading ||
        pc.error != _lastError ||
        pc.readingMode != _lastReadingMode;
    _lastPageCount = pc.pageCount;
    _lastIsLoading = pc.isLoading;
    _lastError = pc.error;
    _lastReadingMode = pc.readingMode;

    if (pc.isContinuousMode) {
      // In continuous mode, only rebuild on structural changes (load/error/mode/pageCount),
      // never on scroll or background page texture completions.
      if (structuralChanged && mounted) {
        setState(() {});
      }
      return;
    }
    if (_viewPageController.hasClients) {
      final target = widget.pageController.pageIndex;
      if (_viewPageController.page?.round() != target) {
        _syncing = true;
        _viewPageController.jumpToPage(target);
        _syncing = false;
      }
    } else {
      final target = widget.pageController.pageIndex;
      if (_viewPageController.initialPage != target) {
        _viewPageController.dispose();
        _viewPageController = PageController(initialPage: target);
      }
    }
    setState(() {});
  }

  void _onTransformChanged() {
    setState(() {});
  }

  void _onPageViewChanged(int index) {
    if (_syncing) return;
    _zoomRenderDebounce?.cancel();
    _zoomRenderDebounce = null;
    widget.pageController.clearZoomTile();
    _syncing = true;
    widget.pageController.renderPage(index, userInitiated: true);
    widget.transformController.value = Matrix4.identity();
    _syncing = false;
  }

  void _handleInteractionStart(ScaleStartDetails details) {
    _zoomRenderDebounce?.cancel();
    _zoomRenderDebounce = null;
  }

  void _handleInteractionEnd(ScaleEndDetails details, int pageIndex) {
    _zoomRenderDebounce?.cancel();
    _zoomRenderDebounce = null;

    final scale = widget.transformController.value.getMaxScaleOnAxis();
    bool throttled = false;
    try {
      throttled = context.read<ReaderMemoryGovernor>().isThermallyThrottled;
    } catch (_) {}

    if (scale <= 1.25 || throttled) {
      widget.pageController.clearZoomTile();
      return;
    }

    _zoomRenderDebounce = Timer(const Duration(milliseconds: 160), () {
      if (!mounted) return;
      final currentMatrix = widget.transformController.value;
      final currentScale = currentMatrix.getMaxScaleOnAxis();
      if (currentScale <= 1.25 || widget.pageController.pageIndex != pageIndex) {
        widget.pageController.clearZoomTile();
        return;
      }

      final visibleRect = _computeVisibleNormalizedRect(pageIndex, currentMatrix);
      if (visibleRect != null) {
        unawaited(
          widget.pageController.requestZoomTile(
            pageIndex,
            visibleRect,
            currentScale,
          ),
        );
      }
    });
  }

  Rect? _computeVisibleNormalizedRect(int pageIndex, Matrix4 matrix) {
    final viewerBox = context.findRenderObject() as RenderBox?;
    if (viewerBox != null && viewerBox.hasSize) {
      final imageKeys = widget.pageController.pageImageKeys;
      final imageCtx = (pageIndex >= 0 && pageIndex < imageKeys.length)
          ? imageKeys[pageIndex].currentContext
          : null;
      final imageBox = imageCtx?.findRenderObject() as RenderBox?;
      if (imageBox != null &&
          imageBox.hasSize &&
          imageBox.size.width > 0 &&
          imageBox.size.height > 0) {
        final vpTopLeft = viewerBox.localToGlobal(Offset.zero);
        final vpBottomRight = viewerBox.localToGlobal(
          Offset(viewerBox.size.width, viewerBox.size.height),
        );
        final localTL = imageBox.globalToLocal(vpTopLeft);
        final localBR = imageBox.globalToLocal(vpBottomRight);

        final left = (localTL.dx / imageBox.size.width).clamp(0.0, 1.0);
        final top = (localTL.dy / imageBox.size.height).clamp(0.0, 1.0);
        final right = (localBR.dx / imageBox.size.width).clamp(0.0, 1.0);
        final bottom = (localBR.dy / imageBox.size.height).clamp(0.0, 1.0);
        if (right - left >= 0.02 && bottom - top >= 0.02) {
          return Rect.fromLTRB(left, top, right, bottom);
        }
      }
    }

    final viewerSize = widget.pageController.viewerSize;
    final pageSize = widget.pageController.getLogicalPageSize(pageIndex);
    if (viewerSize.isEmpty || pageSize.isEmpty) return null;

    final inv = Matrix4.tryInvert(matrix);
    if (inv == null) return null;

    final sceneTL = MatrixUtils.transformPoint(inv, Offset.zero);
    final sceneBR = MatrixUtils.transformPoint(
      inv,
      Offset(viewerSize.width, viewerSize.height),
    );
    final originX = (viewerSize.width - pageSize.width) / 2.0;
    final originY = (viewerSize.height - pageSize.height) / 2.0;

    final left = ((sceneTL.dx - originX) / pageSize.width).clamp(0.0, 1.0);
    final top = ((sceneTL.dy - originY) / pageSize.height).clamp(0.0, 1.0);
    final right = ((sceneBR.dx - originX) / pageSize.width).clamp(0.0, 1.0);
    final bottom = ((sceneBR.dy - originY) / pageSize.height).clamp(0.0, 1.0);
    if (right - left < 0.02 || bottom - top < 0.02) return null;
    return Rect.fromLTRB(left, top, right, bottom);
  }

  bool _canSwipe() {
    if (_isMultiTouchZooming) return false;
    final scale = widget.transformController.value.getMaxScaleOnAxis();
    return (scale - 1.0).abs() < 0.01;
  }

  // ---------------------------------------------------------------------------
  // Gesture Arena & Tap Handling
  // ---------------------------------------------------------------------------

  void _cancelSingleTapTimer() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
  }

  void _handlePointerDown(PointerDownEvent event) {
    _activePointers++;
    _pointerDownPos = event.position;

    // If second finger touches down, user is starting a pinch zoom
    if (_activePointers >= 2) {
      _cancelSingleTapTimer();
      if (!_isMultiTouchZooming) {
        _isMultiTouchZooming = true;
        setState(() {});
      }
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    // If finger moves more than touch slop (18px), user is panning/scrolling
    if (_pointerDownPos != null &&
        (event.position - _pointerDownPos!).distance > kTouchSlop) {
      _cancelSingleTapTimer();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    _activePointers = (_activePointers - 1).clamp(0, 10);
    if (_activePointers < 2 && _isMultiTouchZooming) {
      _isMultiTouchZooming = false;
      setState(() {});
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _activePointers = 0;
    _cancelSingleTapTimer();
    if (_isMultiTouchZooming) {
      _isMultiTouchZooming = false;
      setState(() {});
    }
  }

  /// Resolves the tapped page index and page-local normalized coordinates (0.0 to 1.0)
  /// using RenderBox.globalToLocal on pageImageKeys to test the exact page image bounds.
  (int pageIndex, Offset normalizedOffset)? _resolvePageTapCoordinates(Offset globalPos) {
    final activePage = widget.pageController.pageIndex;
    final totalCount = widget.pageController.pageCount;
    final imageKeys = widget.pageController.pageImageKeys;
    final containerKeys = widget.pageController.pageKeys;

    (int, Offset)? testKey(int index, GlobalKey key) {
      final context = key.currentContext;
      if (context == null) return null;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || box.size.width <= 0 || box.size.height <= 0) return null;
      final local = box.globalToLocal(globalPos);
      final rect = Offset.zero & box.size;
      if (rect.contains(local)) {
        final xNorm = (local.dx / box.size.width).clamp(0.0, 1.0);
        final yNorm = (local.dy / box.size.height).clamp(0.0, 1.0);
        return (index, Offset(xNorm, yNorm));
      }
      return null;
    }

    // 1. Build priority candidate list: activePage, activePage - 1, activePage + 1
    final candidates = <int>[];
    if (activePage >= 0 && activePage < totalCount) {
      candidates.add(activePage);
    }
    if (activePage - 1 >= 0 && activePage - 1 < totalCount) {
      candidates.add(activePage - 1);
    }
    if (activePage + 1 < totalCount) {
      candidates.add(activePage + 1);
    }

    // Test candidate pages using pageImageKeys
    for (final page in candidates) {
      if (page >= 0 && page < imageKeys.length) {
        final hit = testKey(page, imageKeys[page]);
        if (hit != null) return hit;
      }
    }

    // In continuous mode, test any remaining mounted pageImageKeys
    for (int i = 0; i < imageKeys.length; i++) {
      if (candidates.contains(i)) continue;
      final hit = testKey(i, imageKeys[i]);
      if (hit != null) return hit;
    }

    // Fallback: test containerKeys for candidate pages (in case image is loading)
    for (final page in candidates) {
      if (page >= 0 && page < containerKeys.length) {
        final hit = testKey(page, containerKeys[page]);
        if (hit != null) return hit;
      }
    }

    // Final fallback: activePage clamped
    if (activePage >= 0) {
      final key = (activePage < imageKeys.length)
          ? imageKeys[activePage]
          : (activePage < containerKeys.length ? containerKeys[activePage] : null);
      if (key != null && key.currentContext != null) {
        final box = key.currentContext!.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize && box.size.width > 0 && box.size.height > 0) {
          final local = box.globalToLocal(globalPos);
          final xNorm = (local.dx / box.size.width).clamp(0.0, 1.0);
          final yNorm = (local.dy / box.size.height).clamp(0.0, 1.0);
          return (activePage, Offset(xNorm, yNorm));
        }
      }
    }

    return null;
  }

  void _handleTapUp(BuildContext context, TapUpDetails details) async {
    final chromeController = widget.chromeController;
    final renderBox = context.findRenderObject() as RenderBox?;
    final viewportSize = (renderBox != null && renderBox.hasSize)
        ? renderBox.size
        : MediaQuery.sizeOf(context);
    final localPos = (renderBox != null && renderBox.hasSize)
        ? renderBox.globalToLocal(details.globalPosition)
        : details.localPosition;
    final now = DateTime.now();

    // Check if this tap constitutes a double-tap
    final isDoubleTap = _lastTapTime != null &&
        _lastTapGlobalPos != null &&
        now.difference(_lastTapTime!) < const Duration(milliseconds: 300) &&
        (details.globalPosition - _lastTapGlobalPos!).distance < 48.0;

    if (isDoubleTap) {
      _cancelSingleTapTimer();
      _lastTapTime = null;
      _lastTapGlobalPos = null;

      // Handle Double-Tap to Speak
      final resolved = _resolvePageTapCoordinates(details.globalPosition);
      if (resolved != null) {
        final (pageIdx, normOffset) = resolved;
        await widget.ttsController.startTtsFromPoint(pageIdx, normOffset);
      }
      return;
    }

    _lastTapTime = now;
    _lastTapGlobalPos = details.globalPosition;

    final isCenter = chromeController.isCenterTapLocal(localPos, viewportSize);

    if (isCenter) {
      if (chromeController.isLocked) {
        widget.onLockedTap?.call();
        return;
      }

      // Fast-path rule 1: if toolbars are already visible, dismiss immediately (0ms)
      if (chromeController.showChrome) {
        _cancelSingleTapTimer();
        _handleToggleChrome();
        return;
      }

      // Fast-path rule 2: if TTS is NOT playing / controls not visible, toggle toolbars immediately (0ms)
      if (!widget.ttsController.showTtsControls && !widget.ttsController.isPlaying) {
        _cancelSingleTapTimer();
        _handleToggleChrome();
        return;
      }

      // Check if tap lands over a sentence
      final resolved = _resolvePageTapCoordinates(details.globalPosition);
      PdfSentence? hitSentence;
      if (resolved != null) {
        final (pageIdx, normOffset) = resolved;
        hitSentence = await widget.ttsController.hitTestSentence(pageIdx, normOffset);
      }

      if (hitSentence == null) {
        // Fast-path rule: tap on whitespace or margin with no sentence -> toggle toolbars instantly (0ms)
        _cancelSingleTapTimer();
        _handleToggleChrome();
      } else {
        // Text-zone fallback: tap landed over text. Wait 250ms for potential double tap.
        // If no second tap arrives, toggle chrome on!
        _cancelSingleTapTimer();
        _singleTapTimer = Timer(const Duration(milliseconds: 250), () {
          if (!mounted) return;
          _handleToggleChrome();
        });
      }
      return;
    }

    if (chromeController.isLocked) {
      widget.onLockedTap?.call();
      return;
    }

    // Outer margin taps for page turning in paged mode
    if (widget.modeController.isPagedMode) {
      final tapX = localPos.dx;
      if (tapX < viewportSize.width * 0.22) {
        // Previous page
        if (widget.pageController.pageIndex > 0) {
          widget.pageController.previousPage();
        }
      } else if (tapX > viewportSize.width * 0.78) {
        // Next page
        if (widget.pageController.pageIndex < widget.pageController.pageCount - 1) {
          widget.pageController.nextPage();
        }
      }
    }
  }

  void _handleToggleChrome() {
    widget.chromeController.toggleChrome();
    if (!widget.chromeController.showChrome) {
      widget.ttsController.setTtsControlsVisible(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Build Methods
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pageController = widget.pageController;

    Widget body;
    if (pageController.error != null) {
      body = _buildErrorState(pageController.error!);
    } else if (pageController.isLoading && pageController.pageCount == 0) {
      body = Center(
        child: SizedBox(
          width: 32,
          height: 32,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            valueColor: AlwaysStoppedAnimation<Color>(
              Theme.of(context).colorScheme.primary.withValues(alpha: 0.8),
            ),
          ),
        ),
      );
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          widget.pageController.updateViewportSize(
            Size(constraints.maxWidth, constraints.maxHeight),
            MediaQuery.devicePixelRatioOf(context),
          );

          return _buildGallery();
        },
      );
    }

    return Listener(
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: (details) => _handleTapUp(context, details),
        child: body,
      ),
    );
  }

  Widget _buildGallery() {
    final mode = widget.pageController.readingMode;

    if (mode == ReadingMode.verticalContinuous || mode == ReadingMode.webtoon) {
      return _buildVerticalContinuousView();
    }

    if (mode == ReadingMode.horizontalContinuous) {
      return _buildHorizontalContinuousView();
    }

    return _buildPagedView();
  }

  Widget _buildPagedView() {
    final themeRepo = context.watch<ReaderThemeRepository>();
    final hostData = ReaderHostContext.of(context);
    bool thermallyThrottled = false;
    try {
      thermallyThrottled = context.select<ReaderMemoryGovernor, bool>(
        (g) => g.isThermallyThrottled,
      );
    } catch (_) {}
    final forceInstant = hostData.forceInstantPageTurn || thermallyThrottled;
    final useRealisticCurl =
        !forceInstant &&
        !widget.modeController.useVerticalSwipe &&
        themeRepo.config.pageFlip;

    if (useRealisticCurl) {
      return RealisticPageTurn(
        key: ValueKey('pdf-realistic-curl-${widget.pageController.book.id}'),
        pageCount: widget.pageController.pageCount,
        currentPage: widget.pageController.pageIndex,
        textureId: themeRepo.config.paperTexture,
        showSpine: themeRepo.config.showBookSpine,
        canSwipe: _canSwipe,
        onPageChanged: _onPageViewChanged,
        onToggleChrome: _handleToggleChrome,
        onTapUp: (details) => _handleTapUp(context, details),
        pageBuilder: (context, index) {
          return InteractiveViewer(
            transformationController: widget.transformController,
            minScale: 1.0,
            maxScale: 5.0,
            panEnabled: true,
            scaleEnabled: true,
            onInteractionStart: _handleInteractionStart,
            onInteractionEnd: (details) => _handleInteractionEnd(details, index),
            child: Center(
              child: _buildPageLayer(context, index),
            ),
          );
        },
      );
    }

    return PageView.builder(
      controller: _viewPageController,
      scrollDirection: widget.modeController.useVerticalSwipe
          ? Axis.vertical
          : Axis.horizontal,
      physics: _canSwipe()
          ? const AlwaysScrollableScrollPhysics()
          : const NeverScrollableScrollPhysics(),
      itemCount: widget.pageController.pageCount,
      onPageChanged: _onPageViewChanged,
      itemBuilder: (context, index) {
        return InteractiveViewer(
          transformationController: widget.transformController,
          minScale: 1.0,
          maxScale: 5.0,
          panEnabled: true,
          scaleEnabled: true,
          onInteractionStart: _handleInteractionStart,
          onInteractionEnd: (details) => _handleInteractionEnd(details, index),
          child: Center(
            child: _buildPageLayer(context, index),
          ),
        );
      },
    );
  }

  Widget _buildVerticalContinuousView() {
    final isWebtoon = widget.pageController.readingMode == ReadingMode.webtoon;
    final spacing = isWebtoon ? 1.0 : 12.0;
    final size = MediaQuery.of(context).size;
    final host = ReaderHostContext.of(context);
    final cacheExtentPx = (host.isBubble || widget.pageController.maxResidentPages <= 4)
        ? size.height * 0.75
        : size.height * 2;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification ||
            (notification is UserScrollNotification &&
                notification.direction == ScrollDirection.idle)) {
          widget.pageController.flushContinuousProgressSave();
        }
        return false;
      },
      child: ListView.separated(
        key: ValueKey('pdf-vertical-continuous-${widget.pageController.book.id}-${widget.pageController.readingMode.name}'),
        scrollCacheExtent: ScrollCacheExtent.pixels(cacheExtentPx),
        controller: widget.pageController.scrollController,
        physics: _isMultiTouchZooming
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.symmetric(vertical: isWebtoon ? 0 : 16),
        itemCount: widget.pageController.pageCount,
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: true,
        separatorBuilder: (_, __) => SizedBox(height: spacing),
        itemBuilder: (context, index) {
          final ar = widget.pageController.getPageAspectRatio(index) ?? 0.70;
          return Center(
            child: AspectRatio(
              aspectRatio: ar > 0 ? ar : 0.70,
              child: _buildPageLayer(context, index),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHorizontalContinuousView() {
    final size = MediaQuery.of(context).size;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification ||
            (notification is UserScrollNotification &&
                notification.direction == ScrollDirection.idle)) {
          widget.pageController.flushContinuousProgressSave();
        }
        return false;
      },
      child: ListView.separated(
        scrollCacheExtent: ScrollCacheExtent.pixels(size.width),
        controller: widget.pageController.scrollController,
        physics: _isMultiTouchZooming
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        key: PageStorageKey(
            'pdf-${widget.pageController.book.id}-${widget.pageController.readingMode.name}'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: widget.pageController.pageCount,
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: true,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final ar = widget.pageController.getPageAspectRatio(index) ?? 0.70;
          return Center(
            child: AspectRatio(
              aspectRatio: ar > 0 ? ar : 0.70,
              child: _buildPageLayer(context, index),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPageLayer(BuildContext context, int index) {
    return PdfPageViewItem(
      pageIndex: index,
      pageController: widget.pageController,
      ttsController: widget.ttsController,
      isHorizontal: widget.pageController.readingMode == ReadingMode.horizontalContinuous,
    );
  }

  Widget _buildErrorState(String error) {
    final currentTheme = context.watch<AppTheme?>();
    final isEInk = currentTheme == AppTheme.eInk;
    return ReaderErrorView(
      formatTitle: 'PDF',
      error: error,
      isEInk: isEInk,
    );
  }
}

/// Zero-allocation, high-contrast vector highlighter for PDF.
/// Fully supports both standard and E-Ink paper styles across softPill, underline, and classicClean.
class PdfHighlightPainter extends CustomPainter {
  final List<PdfTextRect> rects;
  final TtsHighlightStyle style;
  final Color primaryColor;
  final bool isEInk;
  final bool isDarkMode;

  PdfHighlightPainter({
    required this.rects,
    required this.style,
    required this.primaryColor,
    this.isEInk = false,
    this.isDarkMode = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (rects.isEmpty || size.isEmpty) return;

    // 1. Handle Underline style separately (stroke bottom line with no fill)
    if (style == TtsHighlightStyle.underline) {
      final linePaint = Paint()
        ..color = isEInk
            ? const Color(0xFF000000)
            : (isDarkMode ? primaryColor.withValues(alpha: 0.85) : primaryColor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;

      for (final rect in rects) {
        final r = Rect.fromLTRB(
          (rect.left * size.width).clamp(0.0, size.width),
          (rect.top * size.height).clamp(0.0, size.height),
          (rect.right * size.width).clamp(0.0, size.width),
          (rect.bottom * size.height).clamp(0.0, size.height),
        );
        if (r.width <= 0 || r.height <= 0) continue;
        canvas.drawLine(
          Offset(r.left, r.bottom + 1.5),
          Offset(r.right, r.bottom + 1.5),
          linePaint,
        );
      }
      return;
    }

    // 2. Select compositing blend mode and alpha based on display type
    final Paint fillPaint = Paint()..style = PaintingStyle.fill;

    if (isEInk) {
      // E-Ink: Darken mode with 15% opacity dark gray tint (never hides text glyphs)
      fillPaint
        ..blendMode = BlendMode.darken
        ..color = const Color(0xFF202020).withValues(alpha: 0.15);
    } else if (isDarkMode) {
      // Dark Mode: Screen mode with luminous primary accent (lifts text against dark background)
      fillPaint
        ..blendMode = BlendMode.screen
        ..color = primaryColor.withValues(alpha: 0.35);
    } else {
      // Normal LCD/OLED: Multiply mode blends yellow/primary tint directly into paper pixels
      fillPaint
        ..blendMode = BlendMode.multiply
        ..color = primaryColor.withValues(alpha: 0.28);
    }

    // 3. Construct a unified silhouette path using PathOperation.union
    // to prevent double-multiplying overlapping line rects and eliminate internal border seams
    Path? combinedPath;
    for (final rect in rects) {
      final r = Rect.fromLTRB(
        (rect.left * size.width).clamp(0.0, size.width),
        (rect.top * size.height).clamp(0.0, size.height),
        (rect.right * size.width).clamp(0.0, size.width),
        (rect.bottom * size.height).clamp(0.0, size.height),
      );
      if (r.width <= 0 || r.height <= 0) continue;

      final inflated = r.inflate(2.0);
      final rr = RRect.fromRectAndRadius(
        inflated,
        Radius.circular(style == TtsHighlightStyle.softPill ? 4.0 : 2.0),
      );

      final linePath = Path()..addRRect(rr);
      if (combinedPath == null) {
        combinedPath = linePath;
      } else {
        combinedPath = Path.combine(PathOperation.union, combinedPath, linePath);
      }
    }

    if (combinedPath == null) return;

    // 4. Fill the union silhouette
    canvas.drawPath(combinedPath, fillPaint);

    // 5. If classicClean, stroke ONLY the exterior perimeter of the union silhouette
    if (style == TtsHighlightStyle.classicClean) {
      final borderPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isEInk ? 1.5 : 1.0
        ..color = isEInk
            ? const Color(0xFF000000)
            : (isDarkMode
                ? primaryColor.withValues(alpha: 0.70)
                : primaryColor.withValues(alpha: 0.55));
      canvas.drawPath(combinedPath, borderPaint);
    }
  }

  @override
  bool shouldRepaint(covariant PdfHighlightPainter oldDelegate) =>
      oldDelegate.rects != rects ||
      oldDelegate.style != style ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.isEInk != isEInk ||
      oldDelegate.isDarkMode != isDarkMode;
}
