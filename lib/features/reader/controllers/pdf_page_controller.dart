import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:ferrous/src/rust/api/pdf.dart' as pdf_api;
import 'package:ferrous/src/rust/api/pdf.dart' show PdfTextRect;
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/services/book_file_resolver.dart';
import 'package:ferrous/core/utils/performance.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import '../models/pdf_chapter.dart';
import '../models/page_corner_colors.dart';
import '../services/pdf_outline_service.dart';

/// Decoded viewport-sized zoom overlay tile for crisp high-magnification PDF reading.
class PdfZoomTile {
  final int pageIndex;
  final Rect normalizedRect;
  final ui.Image image;
  final double scale;

  const PdfZoomTile({
    required this.pageIndex,
    required this.normalizedRect,
    required this.image,
    required this.scale,
  });
}

/// Resident cache for decoded GPU ui.Image handles with pinned-page protection,
/// strict GPU byte budgeting, and frame-synced deferred disposal.
class PdfGpuImageCache {
  int maxResident;
  int maxGpuBytes;
  final LinkedHashMap<int, ui.Image> _cache = LinkedHashMap();
  int _totalBytes = 0;

  PdfGpuImageCache({
    this.maxResident = 8,
    this.maxGpuBytes = PdfMemoryBudget.defaultMaxGpuBytes,
  });

  int get length => _cache.length;
  int get totalBytes => _totalBytes;

  static int _imageBytes(ui.Image image) => image.width * image.height * 4;

  /// Read-only lookup that does NOT mutate LRU order.
  ui.Image? peek(int pageIndex) => _cache[pageIndex];

  /// LRU-mutating lookup (moves [pageIndex] to most-recently-used tail).
  ui.Image? get(int pageIndex) {
    if (!_cache.containsKey(pageIndex)) return null;
    final img = _cache.remove(pageIndex)!;
    _cache[pageIndex] = img;
    return img;
  }

  /// Inserts [image] for [pageIndex] and returns any evicted page indices.
  ///
  /// When [anchorPage] is null and [pinnedPages] is empty, preserves strict LRU
  /// eviction (`_cache.keys.first`) for backward compatibility.
  /// When [anchorPage] or [pinnedPages] is supplied, never evicts any page in
  /// [pinnedPages] and evicts the unpinned page farthest from [anchorPage]
  /// (breaking ties by oldest insertion order) until both count and [maxGpuBytes]
  /// limits are satisfied.
  List<int> put(
    int pageIndex,
    ui.Image image, {
    int? anchorPage,
    Set<int> pinnedPages = const {},
    void Function(List<int> evictedKeys)? onBeforeDispose,
  }) {
    ui.Image? replacedImage;
    if (_cache.containsKey(pageIndex)) {
      final old = _cache.remove(pageIndex);
      if (old != null) {
        _totalBytes = math.max(0, _totalBytes - _imageBytes(old));
        if (old != image) {
          replacedImage = old;
        }
      }
    }

    final newBytes = _imageBytes(image);
    final evictedEntries = <(int, ui.Image)>[];
    final baseLimit = maxResident < 1 ? 1 : maxResident;

    bool exceedsByteBudget() =>
        maxGpuBytes > 0 && (_totalBytes + newBytes) > maxGpuBytes;

    if (anchorPage == null && pinnedPages.isEmpty) {
      while (_cache.isNotEmpty &&
          (_cache.length >= baseLimit || exceedsByteBudget())) {
        final oldestKey = _cache.keys.first;
        final evicted = _cache.remove(oldestKey);
        if (evicted != null) {
          _totalBytes = math.max(0, _totalBytes - _imageBytes(evicted));
          evictedEntries.add((oldestKey, evicted));
        }
      }
    } else {
      final anchor = anchorPage ?? pageIndex;
      final effectiveCap = math.max(baseLimit, pinnedPages.length);
      while (_cache.isNotEmpty &&
          (_cache.length >= effectiveCap || exceedsByteBudget())) {
        int? victimKey;
        int maxDist = -1;
        for (final key in _cache.keys) {
          if (pinnedPages.contains(key)) continue;
          final dist = (key - anchor).abs();
          if (dist > maxDist) {
            maxDist = dist;
            victimKey = key;
          }
        }
        if (victimKey == null) {
          // Every resident texture is pinned; never evict a visible page.
          break;
        }
        final evicted = _cache.remove(victimKey);
        if (evicted != null) {
          _totalBytes = math.max(0, _totalBytes - _imageBytes(evicted));
          evictedEntries.add((victimKey, evicted));
        }
      }
    }

    _cache[pageIndex] = image;
    _totalBytes += newBytes;

    final evictedKeys = evictedEntries.map((e) => e.$1).toList(growable: false);
    if (evictedKeys.isNotEmpty) {
      onBeforeDispose?.call(evictedKeys);
      for (final entry in evictedEntries) {
        safeDispose(entry.$2);
      }
    }
    if (replacedImage != null) {
      safeDispose(replacedImage);
    }
    return evictedKeys;
  }

  bool contains(int pageIndex) => _cache.containsKey(pageIndex);

  /// Evicts unpinned resident textures until both count and [maxGpuBytes] limits
  /// are satisfied, returning the list of evicted page indices.
  List<int> trimToMaxResident({
    int? preservePageIndex,
    int? anchorPage,
    Set<int> pinnedPages = const {},
    void Function(List<int> evictedKeys)? onBeforeDispose,
  }) {
    final effectivePinned = <int>{
      ...pinnedPages,
      if (preservePageIndex != null) preservePageIndex,
    };
    final baseLimit = maxResident < 1 ? 1 : maxResident;
    final effectiveCap = math.max(baseLimit, effectivePinned.length);
    final evictedEntries = <(int, ui.Image)>[];

    while (_cache.isNotEmpty &&
        (_cache.length > effectiveCap ||
            (maxGpuBytes > 0 && _totalBytes > maxGpuBytes))) {
      int? victimKey;
      if (anchorPage != null) {
        int maxDist = -1;
        for (final key in _cache.keys) {
          if (effectivePinned.contains(key)) continue;
          final dist = (key - anchorPage).abs();
          if (dist > maxDist) {
            maxDist = dist;
            victimKey = key;
          }
        }
      } else {
        for (final key in _cache.keys) {
          if (!effectivePinned.contains(key)) {
            victimKey = key;
            break;
          }
        }
      }
      if (victimKey == null) break;
      final evicted = _cache.remove(victimKey);
      if (evicted != null) {
        _totalBytes = math.max(0, _totalBytes - _imageBytes(evicted));
        evictedEntries.add((victimKey, evicted));
      }
    }

    final evictedKeys = evictedEntries.map((e) => e.$1).toList(growable: false);
    if (evictedKeys.isNotEmpty) {
      onBeforeDispose?.call(evictedKeys);
      for (final entry in evictedEntries) {
        safeDispose(entry.$2);
      }
    }
    return evictedKeys;
  }

  void clear() {
    for (final img in _cache.values) {
      safeDispose(img);
    }
    _cache.clear();
    _totalBytes = 0;
  }

  /// Disposes [image] after two post-frame callbacks when the scheduler is
  /// active so any detached [RawImage] finishes rasterization safely first.
  void safeDispose(ui.Image? image) {
    if (image == null) return;
    try {
      final binding = SchedulerBinding.instance;
      if (binding.hasScheduledFrame || binding.schedulerPhase != SchedulerPhase.idle) {
        binding.addPostFrameCallback((_) {
          binding.addPostFrameCallback((_) {
            try {
              image.dispose();
            } catch (_) {}
          });
          binding.scheduleFrame();
        });
        return;
      }
    } catch (_) {}

    Future.delayed(const Duration(milliseconds: 32), () {
      try {
        image.dispose();
      } catch (_) {}
    });
  }
}

class PdfPageController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;

  final ScrollController scrollController = ScrollController();
  Timer? _progressSaveTimer;
  double _lastScrollPosition;
  ReadingMode _readingMode;
  final bool evictOnDispose;

  int? _maxResidentOverride;
  int _maxTextureDimensionLimit;
  double _maxDprLimit;
  int _maxPixelsPerPageLimit;
  int _maxGpuBytesLimit;
  int? _prefetchAheadOverride;
  int? _prefetchBehindOverride;
  PdfMemoryBudget? _lastAppliedBudget;

  final Set<int> _visiblePages = {};
  final Map<int, ValueNotifier<int>> _pageNotifiers = {};
  PdfZoomTile? _activeZoomTile;
  int _zoomTileGeneration = 0;

  PdfPageController({
    required this.book,
    required this.repository,
    Size? initialViewportSize,
    PdfMemoryBudget? memoryBudget,
    this.evictOnDispose = false,
  }) : _pageIndex = book.currentPage,
       _pageCount = (book.totalPages > 0) ? book.totalPages : 0,
       _readingMode = book.readingMode,
       _lastScrollPosition = book.scrollPosition,
       _viewerSize = initialViewportSize ?? Size.zero,
       _maxResidentOverride = memoryBudget?.maxResidentPages,
       _maxTextureDimensionLimit = memoryBudget?.maxTextureDimension ?? _defaultMaxTextureDimension,
       _maxDprLimit = memoryBudget?.maxDpr ?? 4.0,
       _maxPixelsPerPageLimit =
           memoryBudget?.maxPixelsPerPage ?? PdfMemoryBudget.defaultMaxPixelsPerPage,
       _maxGpuBytesLimit =
           memoryBudget?.maxGpuBytes ?? PdfMemoryBudget.defaultMaxGpuBytes,
       _prefetchAheadOverride = memoryBudget?.prefetchAhead,
       _prefetchBehindOverride = memoryBudget?.prefetchBehind,
       _lastAppliedBudget = memoryBudget {
    if (_pageCount > 0) {
      _ensureKeysLength(_pageCount);
    }
    _visiblePages.add(_pageIndex);
    scrollController.addListener(_handleScrollUpdate);
  }

  double get scrollPosition => scrollController.hasClients ? scrollController.offset : _lastScrollPosition;

  int get maxResidentPages => _gpuImageCache.maxResident;

  /// Read-only presence check (never mutates cache eviction order).
  bool hasPageImage(int index) => _gpuImageCache.contains(index);

  /// Pages currently intersecting the viewport (plus the active page).
  Set<int> get pinnedPages => isContinuousMode ? {..._visiblePages, _pageIndex} : {_pageIndex};

  /// Per-page listenable notified only when [index] renders, errors, or evicts.
  ValueListenable<int> pageListenable(int index) {
    return _pageNotifiers.putIfAbsent(index, () => ValueNotifier<int>(0));
  }

  void _notifyPageChanged(int index) {
    if (_disposed) return;
    final notifier = _pageNotifiers[index];
    if (notifier != null) {
      notifier.value = notifier.value + 1;
    }
  }

  /// True when [index] is visible or within the allowed prefetch window around
  /// the visible/active pages so off-screen mounts never thrash the GPU cache.
  bool isPageWithinRenderWindow(int index) {
    if (index < 0 || (_pageCount > 0 && index >= _pageCount)) return false;
    if (index == _pageIndex || (isContinuousMode && _visiblePages.contains(index))) {
      return true;
    }
    int minAnchor = _pageIndex;
    int maxAnchor = _pageIndex;
    if (isContinuousMode && _visiblePages.isNotEmpty) {
      for (final p in _visiblePages) {
        if (p < minAnchor) minAnchor = p;
        if (p > maxAnchor) maxAnchor = p;
      }
    }
    return index >= minAnchor - prefetchBehind && index <= maxAnchor + prefetchAhead;
  }

  PageCornerColors? getPageCornerColors(int index) => _cornerColorsCache[index];

  double? getPageAspectRatio(int index) {
    final size = _renderedPageSizes[index];
    if (size != null && size.height > 0) {
      return (size.width / size.height).clamp(0.2, 5.0);
    }
    return _defaultAspectRatio > 0 ? _defaultAspectRatio : 0.70;
  }

  ResolvedBookFile? _resolvedFile;
  Uint8List? _currentPageImage;
  bool _isLoading = true;
  String? _error;
  int _pageIndex = 0;
  int _pageCount = 0;
  Size _renderedPageSize = Size.zero;
  Size _logicalPageSize = Size.zero;
  Size _viewerSize = Size.zero;
  double _devicePixelRatio = 2.0;
  double _currentZoomScale = 1.0;
  bool _disposed = false;

  final Map<int, Size> _renderedPageSizes = {};
  double _defaultAspectRatio = 0.70;

  // Maximum safe texture dimension (2880) allowing 1:1 native sharpness on 1080p/1440p screens
  static const int _defaultMaxTextureDimension = 2880;

  int get prefetchAhead => _prefetchAheadOverride ?? (isContinuousMode ? 3 : 2);
  int get prefetchBehind => _prefetchBehindOverride ?? (isContinuousMode ? 2 : 1);

  /// Updates cache, texture, and prefetch limits dynamically (e.g. on thermal tier change).
  void applyMemoryBudget(PdfMemoryBudget budget) {
    if (_lastAppliedBudget == budget) return;
    _lastAppliedBudget = budget;
    _maxResidentOverride = budget.maxResidentPages;
    _maxTextureDimensionLimit = budget.maxTextureDimension;
    _maxDprLimit = budget.maxDpr;
    _maxPixelsPerPageLimit = budget.maxPixelsPerPage;
    _maxGpuBytesLimit = budget.maxGpuBytes;
    _prefetchAheadOverride = budget.prefetchAhead;
    _prefetchBehindOverride = budget.prefetchBehind;
    _gpuImageCache.maxResident = budget.maxResidentPages;
    _gpuImageCache.maxGpuBytes = budget.maxGpuBytes;
    _gpuImageCache.trimToMaxResident(
      anchorPage: _pageIndex,
      pinnedPages: pinnedPages,
      onBeforeDispose: (evictedKeys) {
        for (final idx in evictedKeys) {
          _notifyPageChanged(idx);
        }
        if (evictedKeys.isNotEmpty) {
          notifyListeners();
        }
      },
    );
    if (budget.prefetchAhead == 0 && budget.prefetchBehind == 0) {
      cancelPendingPrefetches();
      clearZoomTile();
    }
  }

  /// Drops queued background page renders while keeping all visible pages intact.
  void cancelPendingPrefetches() {
    if (_pendingRenderQueue.isEmpty) return;
    final pinned = pinnedPages;
    final toRemove = _pendingRenderQueue.where((idx) => !pinned.contains(idx)).toList();
    for (final idx in toRemove) {
      _pendingRenderQueue.remove(idx);
      final completers = _pageRenderCompleters.remove(idx);
      if (completers != null) {
        for (final c in completers) {
          if (!c.isCompleted) c.complete();
        }
      }
    }
  }

  final Set<int> _pendingRenderQueue = {};
  bool _isRustWorkerBusy = false;
  int? _currentlyRenderingIndex;
  int _workerGeneration = 0;
  int _activeNativeRenders = 0;
  static const int _maxConcurrentNativeRenders = 1;
  bool _isTransitioningMode = false;
  bool get isTransitioningMode => _isTransitioningMode;

  // GlobalKeys per page for layout anchoring
  final List<GlobalKey> _pageKeys = [];
  List<GlobalKey> get pageKeys => _pageKeys;

  // GlobalKeys per inner page image for precise hit testing
  final List<GlobalKey> _pageImageKeys = [];
  List<GlobalKey> get pageImageKeys => _pageImageKeys;

  void _updatePageCount(int count) {
    if (count > 0) {
      if (_pageCount <= 0 || count > _pageCount) {
        _pageCount = count;
      }
      _ensureKeysLength(_pageCount);
    }
  }

  void _ensureKeysLength(int count) {
    while (_pageKeys.length < count) {
      _pageKeys.add(GlobalKey(debugLabel: 'pdf-page-${_pageKeys.length}'));
    }
    while (_pageImageKeys.length < count) {
      _pageImageKeys.add(GlobalKey(debugLabel: 'pdf-page-img-${_pageImageKeys.length}'));
    }
  }

  // Adaptive background corner & edge colors
  final Map<int, PageCornerColors> _cornerColorsCache = {};
  PageCornerColors? get currentCornerColors => _cornerColorsCache[_pageIndex];
  PageCornerColors? getCornerColorsForPage(int pageIndex) => _cornerColorsCache[pageIndex];

  // Chapters & Table of Contents
  List<PdfChapter> _chapters = const [];
  List<PdfChapter> get chapters => _chapters;
  bool _isLoadingChapters = true;
  bool get isLoadingChapters => _isLoadingChapters;

  bool _isRestoringScroll = false;
  bool get isRestoringScroll => _isRestoringScroll;

  PdfChapter? get currentChapter {
    if (_chapters.isEmpty) return null;
    for (int i = _chapters.length - 1; i >= 0; i--) {
      if (_chapters[i].pageIndex <= _pageIndex) {
        return _chapters[i];
      }
    }
    return _chapters.first;
  }

  // Text loading state
  final Map<int, String> _pageTextCache = {};
  final Map<int, Future<String>> _pageTextInFlight = {};
  final Map<int, List<PdfTextRect>> _pageCharBoundsCache = {};
  String _currentPageText = '';
  bool _isTextLoading = false;
  String? _textError;
  int _textRequestId = 0;

  // GPU texture cache & render generation tracking
  late final PdfGpuImageCache _gpuImageCache = PdfGpuImageCache(
    maxResident: _maxResidentOverride ?? (isContinuousMode ? 8 : 4),
    maxGpuBytes: _maxGpuBytesLimit,
  );
  /// Read-only texture fetch (never mutates cache eviction order).
  ui.Image? getPageUiImage(int index) => _gpuImageCache.peek(index);
  PdfZoomTile? get activeZoomTile => _activeZoomTile;
  int get residentGpuBytes => _gpuImageCache.totalBytes;
  int _renderEpoch = 0;
  int get renderEpoch => _renderEpoch;
  final Map<int, List<Completer<void>>> _pageRenderCompleters = {};

  final Map<int, pdf_api.SanitizedPdfText> _sanitizedTextCache = {};
  Map<int, pdf_api.SanitizedPdfText> get sanitizedTextCache => _sanitizedTextCache;

  // Getters
  ResolvedBookFile? get resolvedFile => _resolvedFile;
  Uint8List? get currentPageImage => _currentPageImage;
  bool get isLoading => _isLoading;
  String? get error => _error;
  int get pageIndex => _pageIndex;
  int get pageCount => _pageCount;
  Size get renderedPageSize => _renderedPageSize;
  Size get logicalPageSize => _logicalPageSize;
  Size get viewerSize => _viewerSize;
  double get currentZoomScale => _currentZoomScale;

  String get currentPageText => _currentPageText;
  bool get isTextLoading => _isTextLoading;
  String? get textError => _textError;
  Map<int, String> get pageTextCache => _pageTextCache;
  Map<int, List<PdfTextRect>> get pageCharBoundsCache => _pageCharBoundsCache;

  ReadingMode get readingMode => _readingMode;
  bool get isContinuousMode =>
      _readingMode == ReadingMode.verticalContinuous ||
      _readingMode == ReadingMode.webtoon ||
      _readingMode == ReadingMode.horizontalContinuous;

  void _handleScrollUpdate() {
    if (!isContinuousMode) return;
    if (_isRestoringScroll || _isTransitioningMode) return;
    _syncCurrentPageFromScroll();
    _scheduleContinuousProgressSave();
  }

  void _scheduleContinuousProgressSave() {
    if (_progressSaveTimer?.isActive ?? false) return;
    _progressSaveTimer = Timer(const Duration(milliseconds: 300), () {
      saveContinuousProgress();
    });
  }

  void flushContinuousProgressSave() {
    _progressSaveTimer?.cancel();
    saveContinuousProgress();
  }

  void _syncCurrentPageFromScroll() {
    if (_isRestoringScroll) return;
    if (!scrollController.hasClients || _pageCount == 0 || _pageKeys.isEmpty) return;

    RenderBox? viewportBox;
    try {
      final scrollCtx = scrollController.position.context.notificationContext;
      viewportBox = scrollCtx?.findRenderObject() as RenderBox?;
    } catch (_) {}

    if (viewportBox == null || !viewportBox.hasSize) return;

    final isHorizontal = _readingMode == ReadingMode.horizontalContinuous;
    final isWebtoon = _readingMode == ReadingMode.webtoon;
    final focusPoint = isHorizontal
        ? viewportBox.size.width * 0.35
        : viewportBox.size.height * 0.35;

    final offset = scrollController.offset;
    final defaultAr = _defaultAspectRatio > 0 ? _defaultAspectRatio : 0.70;
    final spacing = isWebtoon ? 1.0 : 12.0;

    double estimatedExtent;
    if (isHorizontal) {
      final effH = _viewerSize.height > 0 ? _viewerSize.height : 800.0;
      estimatedExtent = (effH * defaultAr) + spacing;
    } else {
      final effW = _viewerSize.width > 0 ? _viewerSize.width : 600.0;
      estimatedExtent = (effW / defaultAr) + spacing;
    }

    final estimatedIndex = (offset / (estimatedExtent > 0 ? estimatedExtent : 800.0)).floor().clamp(0, _pageCount - 1);
    final searchStart = (estimatedIndex - 4).clamp(0, _pageCount - 1);
    final searchEnd = (estimatedIndex + 6).clamp(0, _pageCount - 1);

    int? bestIndex;
    double minDistance = double.infinity;
    final Set<int> nextVisible = {};
    final List<int> inWindowMounted = [];

    for (int i = searchStart; i <= searchEnd; i++) {
      if (i >= _pageKeys.length) break;
      final ctx = _pageKeys[i].currentContext;
      if (ctx == null) continue;

      final renderBox = ctx.findRenderObject() as RenderBox?;
      if (renderBox == null || !renderBox.hasSize) continue;

      final itemStart = isHorizontal
          ? renderBox.localToGlobal(Offset.zero, ancestor: viewportBox).dx
          : renderBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
      final itemExtent = isHorizontal ? renderBox.size.width : renderBox.size.height;
      final itemEnd = itemStart + itemExtent;

      final viewportExtent = isHorizontal ? viewportBox.size.width : viewportBox.size.height;
      if (itemEnd > 0 && itemStart < viewportExtent) {
        nextVisible.add(i);
      }
      if (itemEnd > -100 && itemStart < viewportExtent + 100) {
        inWindowMounted.add(i);
      }

      if (itemStart <= focusPoint && itemEnd > focusPoint) {
        bestIndex = i;
      }

      final dist = (itemStart - focusPoint).abs();
      if (dist < minDistance) {
        minDistance = dist;
        bestIndex ??= i;
      }
    }

    bestIndex ??= estimatedIndex;
    nextVisible.add(bestIndex);

    final pageChanged = bestIndex != _pageIndex;
    if (pageChanged) {
      _pageIndex = bestIndex;
    }
    _visiblePages
      ..clear()
      ..addAll(nextVisible);

    for (final idx in nextVisible) {
      if (!hasPageImage(idx)) {
        requestPageRender(idx, isActivePage: true);
      }
    }
    for (final idx in inWindowMounted) {
      if (!nextVisible.contains(idx) && !hasPageImage(idx) && isPageWithinRenderWindow(idx)) {
        requestPageRender(idx, isActivePage: false);
      }
    }

    if (pageChanged) {
      notifyListeners();
    }
  }

  void saveContinuousProgress() {
    if (!scrollController.hasClients || _pageCount == 0 || _isRestoringScroll) return;

    _syncCurrentPageFromScroll();

    final offset = scrollController.offset;
    _lastScrollPosition = offset;
    book.scrollPosition = offset;

    final effectiveTotalPages = _pageCount > 0 ? _pageCount : (book.totalPages > 0 ? book.totalPages : 0);
    if (effectiveTotalPages <= 0) return;

    repository.updateReadingProgress(
      book.id,
      currentPage: _pageIndex,
      totalPages: effectiveTotalPages,
      scrollPosition: offset,
      readingMode: _readingMode,
    );
  }

  double calculateEstimatedOffsetForPage(int targetPage, double spacing) {
    if (targetPage <= 0) return 0.0;
    final defaultAr = _defaultAspectRatio > 0 ? _defaultAspectRatio : 0.70;
    final isHorizontal = _readingMode == ReadingMode.horizontalContinuous;
    final isWebtoon = _readingMode == ReadingMode.webtoon;

    double offset = isWebtoon ? 0.0 : 16.0;

    for (int i = 0; i < targetPage; i++) {
      final size = _renderedPageSizes[i];
      final ar = (size != null && size.height > 0)
          ? (size.width / size.height).clamp(0.2, 5.0)
          : defaultAr;

      double extent;
      if (isHorizontal) {
        final effH = _viewerSize.height > 0 ? _viewerSize.height : 800.0;
        extent = effH * ar;
      } else {
        final effW = _viewerSize.width > 0 ? _viewerSize.width : 600.0;
        extent = effW / ar;
      }

      offset += extent + spacing;
    }
    return offset;
  }

  void _anchorToContinuousPage(int targetPage, {int attempt = 0}) {
    if (!scrollController.hasClients || _disposed || !isContinuousMode) {
      _isRestoringScroll = false;
      return;
    }

    final position = scrollController.position;
    if (!position.hasContentDimensions) {
      if (attempt < 20) {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _anchorToContinuousPage(targetPage, attempt: attempt + 1);
        });
      } else {
        _isRestoringScroll = false;
      }
      return;
    }

    // Stage 1: If target page key is already mounted, anchor precisely to it
    if (targetPage < _pageKeys.length) {
      final ctx = _pageKeys[targetPage].currentContext;
      if (ctx != null) {
        final box = ctx.findRenderObject() as RenderBox?;
        final viewport = scrollController.position.context.notificationContext?.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize && viewport != null && viewport.hasSize) {
          final isHorizontal = _readingMode == ReadingMode.horizontalContinuous;
          final itemStart = isHorizontal
              ? box.localToGlobal(Offset.zero, ancestor: viewport).dx
              : box.localToGlobal(Offset.zero, ancestor: viewport).dy;
          if (itemStart.abs() > 1.0) {
            final corrected = (scrollController.offset + itemStart).clamp(0.0, position.maxScrollExtent);
            scrollController.jumpTo(corrected);
          }
          SchedulerBinding.instance.addPostFrameCallback((_) {
            _isRestoringScroll = false;
          });
          return;
        }
      }
    }

    // Stage 2: Coarse jump to estimated offset
    final isWebtoon = _readingMode == ReadingMode.webtoon;
    final spacing = isWebtoon ? 1.0 : 12.0;
    final targetOffset = calculateEstimatedOffsetForPage(targetPage, spacing);
    final maxExtent = position.maxScrollExtent;
    final targetJump = (maxExtent > 0 && targetOffset > maxExtent) ? maxExtent : targetOffset;

    if ((position.pixels - targetJump).abs() > 1.0) {
      scrollController.jumpTo(targetJump);
    }

    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!scrollController.hasClients || _disposed) {
        _isRestoringScroll = false;
        return;
      }
      if (attempt < 20) {
        _anchorToContinuousPage(targetPage, attempt: attempt + 1);
      } else {
        _isRestoringScroll = false;
      }
    });
  }

  void restoreContinuousScroll() {
    if (!scrollController.hasClients || _pageCount == 0 || !isContinuousMode) {
      _isRestoringScroll = false;
      return;
    }
    _isRestoringScroll = true;
    _anchorToContinuousPage(_pageIndex);
  }

  Future<ui.Image> _createUiImageFromRgba(Uint8List rgbaBytes, int width, int height) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgbaBytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      codec = await descriptor.instantiateCodec();
      final frameInfo = await codec.getNextFrame();
      return frameInfo.image;
    } finally {
      descriptor?.dispose();
      buffer.dispose();
      codec?.dispose();
    }
  }

  void updateReadingMode(ReadingMode mode, {PdfMemoryBudget? budget}) {
    if (_readingMode == mode || _isTransitioningMode) return;
    _isTransitioningMode = true;
    clearZoomTile(notify: false);

    final effectiveTotalPages = _pageCount > 0 ? _pageCount : (book.totalPages > 0 ? book.totalPages : 0);

    // Save exact progress before switching
    if (isContinuousMode) {
      saveContinuousProgress();
    } else if (effectiveTotalPages > 0) {
      repository.updateReadingProgress(
        book.id,
        currentPage: _pageIndex,
        totalPages: effectiveTotalPages,
        readingMode: mode,
      );
    }

    final wasContinuous = isContinuousMode;
    _readingMode = mode;
    _visiblePages
      ..clear()
      ..add(_pageIndex);
    // Invalidate cached textures from the previous reading mode so pages re-render
    // at the new mode's native physical target dimensions (e.g. Paged -> Horizontal).
    if (_gpuImageCache.length > 0) {
      final previouslyCached = List<int>.from(_pageNotifiers.keys);
      _gpuImageCache.clear();
      for (final idx in previouslyCached) {
        _notifyPageChanged(idx);
      }
    }
    if (budget != null) {
      applyMemoryBudget(budget);
    } else {
      _gpuImageCache.maxResident = _maxResidentOverride ?? (isContinuousMode ? 8 : 4);
    }
    repository.updateReadingProgress(book.id, readingMode: mode);

    if (isContinuousMode) {
      _isRestoringScroll = true;
      requestPageRender(_pageIndex, isActivePage: true);
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _anchorToContinuousPage(_pageIndex);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _isTransitioningMode = false;
        });
      });
    } else {
      _isRestoringScroll = false;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _isTransitioningMode = false;
      });
      if (wasContinuous || !hasPageImage(_pageIndex)) {
        // Ensure target page is rendered immediately at the new paged-mode dimensions
        renderPage(_pageIndex, userInitiated: true);
      }
    }

    notifyListeners();
  }

  void jumpToPage(int targetPage) {
    if (targetPage < 0 || targetPage >= _pageCount) return;
    if (targetPage != _pageIndex) {
      clearZoomTile();
    }
    if (isContinuousMode) {
      _pageIndex = targetPage;
      _isRestoringScroll = true;
      _anchorToContinuousPage(targetPage);
      notifyListeners();
    } else {
      renderPage(targetPage, userInitiated: true);
    }
  }

  void _saveProgressOnDispose() {
    if (isContinuousMode) {
      saveContinuousProgress();
    } else {
      final effectiveTotalPages = _pageCount > 0 ? _pageCount : (book.totalPages > 0 ? book.totalPages : 0);
      if (effectiveTotalPages > 0) {
        repository.updateReadingProgress(
          book.id,
          currentPage: _pageIndex,
          totalPages: effectiveTotalPages,
        );
      }
    }
  }

  Size getLogicalPageSize(int index) {
    final renderedSize = _renderedPageSizes[index];
    if (renderedSize == null || renderedSize.isEmpty || _viewerSize.isEmpty) {
      return Size.zero;
    }
    final widthClamped = renderedSize.width.clamp(1.0, double.infinity);
    final heightClamped = renderedSize.height.clamp(1.0, double.infinity);
    final aspectRatio = widthClamped / heightClamped;

    if (_readingMode == ReadingMode.verticalContinuous || _readingMode == ReadingMode.webtoon) {
      final w = _viewerSize.width;
      return Size(w, w / aspectRatio);
    } else if (_readingMode == ReadingMode.horizontalContinuous) {
      final h = _viewerSize.height;
      return Size(h * aspectRatio, h);
    }

    final viewerAspect = _viewerSize.width / _viewerSize.height;
    if (aspectRatio > viewerAspect) {
      return Size(_viewerSize.width, _viewerSize.width / aspectRatio);
    } else {
      return Size(_viewerSize.height * aspectRatio, _viewerSize.height);
    }
  }

  /// Computes exact aspect-preserving physical render pixel dimensions for [index]
  /// based on the current reading mode's laid-out page geometry and device pixel ratio.
  ({int width, int height}) computeTargetRenderDimensions(int index) {
    final effW = _viewerSize.width > 0 ? _viewerSize.width : 600.0;
    final effH = _viewerSize.height > 0 ? _viewerSize.height : 800.0;
    final ar = (getPageAspectRatio(index) ?? 0.70).clamp(0.2, 5.0);

    final double logicalW;
    final double logicalH;
    if (_readingMode == ReadingMode.verticalContinuous ||
        _readingMode == ReadingMode.webtoon) {
      logicalW = effW;
      logicalH = effW / ar;
    } else if (_readingMode == ReadingMode.horizontalContinuous) {
      logicalH = effH;
      logicalW = effH * ar;
    } else {
      final viewerAspect = effW / effH;
      if (ar > viewerAspect) {
        logicalW = effW;
        logicalH = effW / ar;
      } else {
        logicalW = effH * ar;
        logicalH = effH;
      }
    }

    return PdfMemoryBudget.computePagePixels(
      logicalWidth: logicalW,
      logicalHeight: logicalH,
      devicePixelRatio: _devicePixelRatio,
      maxDpr: _maxDprLimit,
      maxTextureDimension: _maxTextureDimensionLimit,
      maxPixelsPerPage: _maxPixelsPerPageLimit,
    );
  }

  /// Disposes the active zoomed overlay tile immediately (0 MiB idle overhead).
  void clearZoomTile({bool notify = true}) {
    _zoomTileGeneration++;
    _currentZoomScale = 1.0;
    final old = _activeZoomTile;
    if (old == null) return;
    _activeZoomTile = null;
    if (notify && !_disposed) {
      _notifyPageChanged(old.pageIndex);
    }
    _gpuImageCache.safeDispose(old.image);
  }

  /// Renders a single viewport-sized cropped tile for the visible region of a zoomed PDF page.
  Future<void> requestZoomTile(
    int pageIndex,
    Rect normalizedRect,
    double scale,
  ) async {
    if (_disposed || _resolvedFile == null) return;
    if (pageIndex < 0 || (_pageCount > 0 && pageIndex >= _pageCount)) return;
    if (scale <= 1.25) {
      clearZoomTile();
      return;
    }

    final left = normalizedRect.left.clamp(0.0, 1.0);
    final top = normalizedRect.top.clamp(0.0, 1.0);
    final right = normalizedRect.right.clamp(0.0, 1.0);
    final bottom = normalizedRect.bottom.clamp(0.0, 1.0);
    final normW = right - left;
    final normH = bottom - top;
    if (normW < 0.02 || normH < 0.02) return;

    _currentZoomScale = scale;
    final myZoomGen = ++_zoomTileGeneration;
    final myEpoch = _renderEpoch;

    final layout = getLogicalPageSize(pageIndex).isEmpty
        ? (_logicalPageSize.isEmpty ? _viewerSize : _logicalPageSize)
        : getLogicalPageSize(pageIndex);
    if (layout.isEmpty) return;

    final minDpr = _maxDprLimit < 1.5 ? _maxDprLimit : 1.5;
    final dpr = _devicePixelRatio.clamp(minDpr, _maxDprLimit);
    // Pass true proportional physical crop dimensions so Rust clamps both axes uniformly
    // (avoiding anisotropic vertical compression on tall >2160px screens).
    final rawW = (normW * layout.width * scale * dpr).round().clamp(1, 16384);
    final rawH = (normH * layout.height * scale * dpr).round().clamp(1, 16384);

    try {
      final result = await measureAsync(
        'render_pdf_page_region',
        () => pdf_api.renderPdfPageRegion(
          path: _resolvedFile!.path,
          pageIndex: pageIndex,
          viewportWidth: rawW,
          viewportHeight: rawH,
          normLeft: left,
          normTop: top,
          normRight: right,
          normBottom: bottom,
          expectedEpoch: myEpoch,
        ),
        metadata: {
          'page': pageIndex,
          'width': rawW,
          'height': rawH,
          'scale': scale,
        },
      );

      if (_disposed ||
          _zoomTileGeneration != myZoomGen ||
          pageIndex != _pageIndex) {
        return;
      }

      final uiImage = await _createUiImageFromRgba(
        result.data,
        result.width,
        result.height,
      );

      if (_disposed ||
          _zoomTileGeneration != myZoomGen ||
          pageIndex != _pageIndex) {
        _gpuImageCache.safeDispose(uiImage);
        return;
      }

      final old = _activeZoomTile;
      _activeZoomTile = PdfZoomTile(
        pageIndex: pageIndex,
        normalizedRect: Rect.fromLTRB(left, top, right, bottom),
        image: uiImage,
        scale: scale,
      );
      _notifyPageChanged(pageIndex);
      if (old != null) {
        _gpuImageCache.safeDispose(old.image);
      }
    } catch (e) {
      if (!e.toString().contains('RENDER_CANCELLED')) {
        debugPrint('PDF zoom tile render skipped for page $pageIndex: $e');
      }
    }
  }

  void updateViewportSize(Size newSize, [double? dpr]) {
    final effectiveDpr = (dpr ?? _devicePixelRatio).clamp(1.5, 4.0);
    if (_viewerSize.isEmpty) {
      _viewerSize = newSize;
      _devicePixelRatio = effectiveDpr;
      return;
    }

    final dprChanged = dpr != null && (effectiveDpr - _devicePixelRatio).abs() > 0.05;
    final dw = (newSize.width - _viewerSize.width).abs();
    final dh = (newSize.height - _viewerSize.height).abs();
    if (!dprChanged && dw < _viewerSize.width * 0.10 && dh < _viewerSize.height * 0.10) {
      _viewerSize = newSize;
      _devicePixelRatio = effectiveDpr;
      return;
    }

    _viewerSize = newSize;
    _devicePixelRatio = effectiveDpr;
    if (dprChanged) {
      clearZoomTile(notify: false);
      _gpuImageCache.clear();
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (hasListeners && _resolvedFile != null && !_isLoading) {
        if (!isContinuousMode) {
          renderPage(_pageIndex);
        } else {
          for (final idx in pinnedPages) {
            requestPageRender(idx, isActivePage: true);
          }
          notifyListeners();
        }
      }
    });
  }

  void nextPage() {
    if (_pageIndex < _pageCount - 1) {
      renderPage(_pageIndex + 1, userInitiated: true);
    }
  }

  void previousPage() {
    if (_pageIndex > 0) {
      renderPage(_pageIndex - 1, userInitiated: true);
    }
  }

  double get devicePixelRatio => _devicePixelRatio;

  set devicePixelRatio(double ratio) {
    _devicePixelRatio = ratio.clamp(1.5, 4.0);
  }

  void preloadPage(int index) {
    requestPageRender(index, isActivePage: false);
  }

  Future<void> loadDocument() async {
    await measureAsync('pdf_load_document', () async {
      _isLoading = true;
      _error = null;
      notifyListeners();

      Object? failure;
      try {
        await _loadDocumentInternal();
        if (_disposed) return;
        return;
      } catch (e) {
        if (_disposed) return;
        failure = e;
      }

      if (_shouldRetryPdfOpen(failure)) {
        try {
          await _loadDocumentInternal(forceRefresh: true);
          if (_disposed) return;
          return;
        } catch (e) {
          if (_disposed) return;
          failure = e;
        }
      }

      debugPrint('PDF load error: $failure');
      DiagnosticLogger.instance.logError('PDF::Load', failure);
      _error = _formatPdfError(failure);
      _isLoading = false;
      notifyListeners();
    }, metadata: {'book_id': book.id});
  }

  /// Request a page render with prioritization and render-window gating.
  void requestPageRender(int index, {bool isActivePage = false}) {
    if (_disposed || _resolvedFile == null) return;
    if (index < 0 || (_pageCount > 0 && index >= _pageCount)) return;
    if (hasPageImage(index)) return;
    if (!isActivePage && !isPageWithinRenderWindow(index)) return;

    if (isActivePage) {
      // Only cancel Rust if Rust is currently rendering a page outside the render window
      if (_currentlyRenderingIndex != null &&
          !isPageWithinRenderWindow(_currentlyRenderingIndex!)) {
        _renderEpoch++;
        unawaited(
          pdf_api.setDocumentRenderEpoch(
            path: _resolvedFile!.path,
            epoch: _renderEpoch,
          ),
        );
      }
    }

    _pendingRenderQueue.add(index);
    _drainRenderQueue();
  }

  Future<void> _drainRenderQueue() async {
    if (_activeNativeRenders >= _maxConcurrentNativeRenders ||
        _pendingRenderQueue.isEmpty ||
        _disposed ||
        _resolvedFile == null) {
      return;
    }
    _activeNativeRenders++;
    _isRustWorkerBusy = true;

    try {
      while (_pendingRenderQueue.isNotEmpty && !_disposed && _resolvedFile != null) {
        // Render visible/active pages first, then closest distance to _pageIndex
        final pinned = pinnedPages;
        final sorted = _pendingRenderQueue.toList()
          ..sort((a, b) {
            final aPinned = pinned.contains(a);
            final bPinned = pinned.contains(b);
            if (aPinned != bPinned) return aPinned ? -1 : 1;
            return (a - _pageIndex).abs().compareTo((b - _pageIndex).abs());
          });
        final nextIndex = sorted.first;
        _pendingRenderQueue.remove(nextIndex);

        // Drop stale queue items that are now outside the render window or already cached
        if (!isPageWithinRenderWindow(nextIndex) || hasPageImage(nextIndex)) {
          final completers = _pageRenderCompleters.remove(nextIndex);
          if (completers != null) {
            for (final c in completers) {
              if (!c.isCompleted) c.complete();
            }
          }
          continue;
        }

        // Enforce decode backpressure before decoding next page
        if (_gpuImageCache.length >= _gpuImageCache.maxResident && !_gpuImageCache.contains(nextIndex)) {
          await Future.delayed(const Duration(milliseconds: 16));
          if (_disposed) return;
        }

        final int myGen = ++_workerGeneration;
        _currentlyRenderingIndex = nextIndex;
        final int myEpoch = _renderEpoch;

        Timer? watchdogTimer = Timer(const Duration(milliseconds: 5000), () {
          if (_workerGeneration == myGen && _isRustWorkerBusy) {
            debugPrint('⚠️ PDF render watchdog fired for page $nextIndex (gen $myGen)');
            _isRustWorkerBusy = false;
            _currentlyRenderingIndex = null;
            unawaited(_drainRenderQueue());
          }
        });

        try {
          final target = computeTargetRenderDimensions(nextIndex);
          final targetW = target.width;
          final targetH = target.height;

          final result = await measureAsync('render_pdf_page', () => pdf_api.renderPdfPage(
            path: _resolvedFile!.path,
            pageIndex: nextIndex,
            width: targetW,
            height: targetH,
            expectedEpoch: myEpoch,
          ), metadata: {'page': nextIndex, 'width': targetW, 'height': targetH});

          watchdogTimer.cancel();
          watchdogTimer = null;

          if (_disposed) return;

          // Only commit if this render generation is still valid
          if (_workerGeneration != myGen) {
            continue;
          }

          // Keep the rendered image only if it is still within the active render window
          if (isPageWithinRenderWindow(nextIndex)) {
            _renderedPageSizes[nextIndex] = Size(result.pageWidthPt, result.pageHeightPt);
            if (nextIndex == 0 || _defaultAspectRatio == 0.70) {
              _defaultAspectRatio = result.aspectRatio;
            }

            _cornerColorsCache[nextIndex] = PageCornerColors.fromRgbaBytes(
              result.data,
              result.width,
              result.height,
              fallbackColor: const Color(0xFFFFFFFF),
            );

            final uiImage = await _createUiImageFromRgba(result.data, result.width, result.height);
            if (!_disposed && _workerGeneration == myGen && isPageWithinRenderWindow(nextIndex)) {
              _gpuImageCache.put(
                nextIndex,
                uiImage,
                anchorPage: _pageIndex,
                pinnedPages: pinnedPages,
                onBeforeDispose: (evictedKeys) {
                  for (final evictedIdx in evictedKeys) {
                    _notifyPageChanged(evictedIdx);
                  }
                  if (evictedKeys.isNotEmpty) {
                    notifyListeners();
                  }
                },
              );
              _notifyPageChanged(nextIndex);

              if (nextIndex == _pageIndex) {
                _currentPageImage = null;
                final widthClamped = result.width.toDouble().clamp(1.0, double.infinity);
                final heightClamped = result.height.toDouble().clamp(1.0, double.infinity);
                _renderedPageSize = Size(widthClamped, heightClamped);
                _currentZoomScale = 1.0;

                final aspectRatio = widthClamped / heightClamped;
                final viewerAspect = _viewerSize.height > 0
                    ? _viewerSize.width / _viewerSize.height
                    : 0.70;
                if (aspectRatio > viewerAspect) {
                  _logicalPageSize = Size(_viewerSize.width, _viewerSize.width / aspectRatio);
                } else {
                  _logicalPageSize = Size(_viewerSize.height * aspectRatio, _viewerSize.height);
                }

                _isLoading = false;
                _error = null;
                unawaited(loadPageText(nextIndex));
              }
            } else {
              _gpuImageCache.safeDispose(uiImage);
            }
          }
        } catch (e, stack) {
          watchdogTimer?.cancel();
          watchdogTimer = null;

          if (e.toString().contains('RENDER_CANCELLED')) {
            // Re-enqueue only if still inside the active render window
            if (isPageWithinRenderWindow(nextIndex) && !hasPageImage(nextIndex)) {
              _pendingRenderQueue.add(nextIndex);
            }
            continue;
          }
          debugPrint('PDF render error for page $nextIndex: $e');
          DiagnosticLogger.instance.logError('PDF::Render', e, stack);
          if (nextIndex == _pageIndex && !_disposed) {
            _error = _formatPdfError(e, context: 'Render');
          }
          _notifyPageChanged(nextIndex);
        } finally {
          watchdogTimer?.cancel();
          if (_workerGeneration == myGen) {
            _currentlyRenderingIndex = null;
          }
          final completers = _pageRenderCompleters.remove(nextIndex);
          if (completers != null) {
            for (final c in completers) {
              if (!c.isCompleted) c.complete();
            }
          }
          if (!_disposed) {
            if (nextIndex == _pageIndex) {
              _isLoading = false;
              notifyListeners();
            } else if (_error != null) {
              notifyListeners();
            }
          }
        }

        // Automatically enqueue immediate neighbors within render window once active page finishes
        if (nextIndex == _pageIndex) {
          final aheadCount = prefetchAhead;
          final behindCount = prefetchBehind;
          for (int i = 1; i <= aheadCount; i++) {
            final target = _pageIndex + i;
            if (target < _pageCount && !hasPageImage(target) && isPageWithinRenderWindow(target)) {
              _pendingRenderQueue.add(target);
            }
          }
          for (int i = 1; i <= behindCount; i++) {
            final target = _pageIndex - i;
            if (target >= 0 && !hasPageImage(target) && isPageWithinRenderWindow(target)) {
              _pendingRenderQueue.add(target);
            }
          }
        }
      }
    } finally {
      _activeNativeRenders = (_activeNativeRenders - 1).clamp(0, _maxConcurrentNativeRenders);
      if (_activeNativeRenders == 0) {
        _isRustWorkerBusy = false;
      }
    }
  }

  Future<void> renderPage(int index, {bool userInitiated = false}) async {
    if (_disposed) return;
    final effectiveTotalPages = _pageCount > 0 ? _pageCount : (book.totalPages > 0 ? book.totalPages : 0);
    if (effectiveTotalPages <= 0 || index < 0 || (effectiveTotalPages > 0 && index >= effectiveTotalPages)) {
      _isLoading = false;
      _error = effectiveTotalPages <= 0 ? 'This PDF document is empty.' : 'Page index out of bounds.';
      notifyListeners();
      return;
    }

    if (index != _pageIndex) {
      clearZoomTile();
    }
    _pageIndex = index;
    if (!isContinuousMode) {
      _visiblePages
        ..clear()
        ..add(index);
    } else {
      _visiblePages.add(index);
    }

    if (hasPageImage(index)) {
      _isLoading = false;
      _error = null;
      notifyListeners();

      if (effectiveTotalPages > 0) {
        repository.updateReadingProgress(
          book.id,
          currentPage: index,
          totalPages: effectiveTotalPages,
        );
      }

      unawaited(loadPageText(index));
      _schedulePrefetch(index);
      return;
    }

    _isLoading = true;
    _error = null;
    notifyListeners();

    if (effectiveTotalPages > 0) {
      repository.updateReadingProgress(
        book.id,
        currentPage: index,
        totalPages: effectiveTotalPages,
      );
    }

    final completer = Completer<void>();
    _pageRenderCompleters.putIfAbsent(index, () => []).add(completer);
    requestPageRender(index, isActivePage: true);

    await completer.future.timeout(const Duration(seconds: 10), onTimeout: () {});
  }

  Future<void> _loadDocumentInternal({bool forceRefresh = false}) async {
    final resolver = BookFileResolver();
    final resolved = await resolver.resolve(book, forceRefresh: forceRefresh);
    if (_disposed) return;
    _resolvedFile = resolved;

    _isLoadingChapters = true;
    _isRestoringScroll = isContinuousMode;

    final count = await pdf_api.getPdfPageCount(path: resolved.path);
    if (_disposed) return;
    if (count <= 0) {
      throw StateError('PDF returned $count pages (PDF_OPEN_ERROR::EMPTY)');
    }
    _renderEpoch = await pdf_api.incrementDocumentRenderEpoch(path: resolved.path);
    if (_disposed) return;
    _updatePageCount(count);
    _pageIndex = book.currentPage.clamp(0, count - 1);

    // Preload intrinsic page dimensions (<3ms for 1,000+ pages) so aspect ratios
    // are exact before first render and Continuous mode has zero layout jumps.
    try {
      final dims = await pdf_api.getPdfPageDimensions(path: resolved.path);
      if (_disposed) return;
      for (int i = 0; i < dims.length; i++) {
        final d = dims[i];
        if (d.width > 0 && d.height > 0) {
          _renderedPageSizes[i] = Size(d.width, d.height);
          if (i == 0) {
            _defaultAspectRatio = d.aspectRatio;
          }
        }
      }
    } catch (e) {
      debugPrint('PDF page dimensions preload skipped: $e');
    }

    notifyListeners();

    // Render Saved Page IMMEDIATELY! (Intrinsic dimensions returned in PdfPageRenderResult)
    await renderPage(_pageIndex);

    // Extract table of contents bookmarks asynchronously after the first frame
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      unawaited(PdfOutlineService.extractBookmarks(resolved.path).then((extracted) {
        if (_disposed) return;
        _chapters = extracted;
      }).catchError((e) {
        debugPrint('Failed to extract bookmarks: $e');
      }).whenComplete(() {
        if (_disposed) return;
        _isLoadingChapters = false;
        notifyListeners();
      }));
    });

    if (isContinuousMode) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) {
          restoreContinuousScroll();
        }
      });
    } else {
      _isRestoringScroll = false;
    }
  }

  bool _shouldRetryPdfOpen(Object error) {
    if (book.sourceType != BookSourceType.linked || book.sourceUri == null) {
      return false;
    }
    final message = error.toString();
    return message.contains('PDF_OPEN_ERROR::FORMAT') ||
        message.contains('PDF_OPEN_ERROR::HEADER') ||
        message.contains('PDF_OPEN_ERROR::EMPTY') ||
        message.contains('PDF_OPEN_ERROR::FILE') ||
        message.contains('FormatError');
  }

  String _formatPdfError(Object error, {String? context}) {
    final message = error.toString();
    if (message.contains('PDF_OPEN_ERROR::HEADER')) {
      return 'This file does not appear to be a valid PDF.';
    }
    if (message.contains('PDF_OPEN_ERROR::EMPTY')) {
      return 'This PDF appears to be empty or still syncing.';
    }
    if (message.contains('PDF_OPEN_ERROR::FORMAT') || message.contains('FormatError')) {
      return 'This PDF appears to be corrupted or invalid.';
    }
    if (message.contains('PDF_OPEN_ERROR::PASSWORD')) {
      return 'This PDF is password-protected and cannot be opened.';
    }
    if (message.contains('PDF_OPEN_ERROR::SECURITY')) {
      return 'This PDF cannot be opened due to its security settings.';
    }
    if (message.contains('PDF_OPEN_ERROR::FILE')) {
      return 'Unable to access the PDF file. Try re-linking the folder.';
    }
    if (context != null) {
      return '$context Error: $message';
    }
    return message;
  }

  void _schedulePrefetch(int currentIndex) {
    if (_viewerSize.isEmpty) return;

    SchedulerBinding.instance.addPostFrameCallback((_) {
      for (int i = 1; i <= prefetchAhead; i++) {
        requestPageRender(currentIndex + i, isActivePage: false);
      }
      for (int i = 1; i <= prefetchBehind; i++) {
        requestPageRender(currentIndex - i, isActivePage: false);
      }
    });
  }

  Future<pdf_api.SanitizedPdfText?> loadSanitizedPageText(int index) async {
    if (_disposed || _pageCount <= 0 || index < 0 || index >= _pageCount) return null;

    final cached = _sanitizedTextCache[index];
    if (cached != null) return cached;

    try {
      if (_resolvedFile == null) return null;
      final sanitized = await pdf_api.extractSanitizedPageText(
        path: _resolvedFile!.path,
        pageIndex: index,
      );
      if (_disposed) return null;
      _sanitizedTextCache[index] = sanitized;
      _pageTextCache[index] = sanitized.cleanText;
      return sanitized;
    } catch (e) {
      if (e.toString().contains('PREEMPTED_BY_VISUAL_RENDER')) {
        debugPrint('PDF: Text extraction preempted by visual render for page $index');
        return null;
      }
      debugPrint('PDF: Failed to extract sanitized text for page $index: $e');
      return null;
    }
  }

  Future<void> loadPageText(int index) async {
    if (_disposed || _pageCount <= 0 || index < 0 || index >= _pageCount) return;

    await measureAsync('pdf_load_text', () async {
      final cached = _pageTextCache[index];
      if (cached != null) {
        _currentPageText = cached;
        _isTextLoading = false;
        _textError = null;
        notifyListeners();
        return;
      }

      final requestId = ++_textRequestId;
      _isTextLoading = true;
      _textError = null;
      _currentPageText = '';
      notifyListeners();

      try {
        final sanitized = await loadSanitizedPageText(index);
        if (_disposed || requestId != _textRequestId) return;

        if (sanitized != null) {
          _currentPageText = sanitized.cleanText;
          _isTextLoading = false;
          _textError = null;
          notifyListeners();
        }
      } catch (e) {
        if (_disposed || requestId != _textRequestId) return;
        _isTextLoading = false;
        _textError = e.toString();
        _currentPageText = '';
        notifyListeners();
      }
    }, metadata: {'page_index': index, 'book_id': book.id});
  }

  Future<void> precomputeCharacterBounds(int pageIndex) async {
    if (_resolvedFile == null || _pageCharBoundsCache.containsKey(pageIndex) || _disposed) return;

    try {
      final bounds = await measureAsync('extract_all_page_character_bounds', () => pdf_api.extractAllPageCharacterBounds(
        path: _resolvedFile!.path,
        pageIndex: pageIndex,
      ), metadata: {'page': pageIndex});
      if (_disposed) return;
      _pageCharBoundsCache[pageIndex] = bounds;
    } catch (e) {
      if (_disposed) return;
      if (e.toString().contains('PREEMPTED_BY_VISUAL_RENDER')) {
        debugPrint('TTS: Bounds extraction preempted by visual render for page $pageIndex');
        return;
      }
      debugPrint('TTS: Failed to precompute bounds for page $pageIndex: $e');
    }
  }

  Future<void> ensureCharacterBoundsLoaded(int pageIndex) async {
    if (_pageCharBoundsCache.containsKey(pageIndex)) return;
    await precomputeCharacterBounds(pageIndex);
  }

  @override
  void dispose() {
    _disposed = true;
    _progressSaveTimer?.cancel();
    _saveProgressOnDispose();
    for (final list in _pageRenderCompleters.values) {
      for (final c in list) {
        if (!c.isCompleted) c.complete();
      }
    }
    _pageRenderCompleters.clear();
    for (final notifier in _pageNotifiers.values) {
      notifier.dispose();
    }
    _pageNotifiers.clear();
    scrollController.dispose();
    cleanup();
    final resolved = _resolvedFile;
    if (resolved != null) {
      _resolvedFile = null;
      if (evictOnDispose) {
        unawaited(
          pdf_api
              .evictPdfDocument(path: resolved.path)
              .catchError((_) => false),
        );
      }
      unawaited(BookFileResolver().release(resolved));
    }
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  void cleanup() {
    clearZoomTile(notify: false);
    _currentPageImage = null;
    _gpuImageCache.clear();
    _renderedPageSizes.clear();
    _cornerColorsCache.clear();
    _pageTextCache.clear();
    _sanitizedTextCache.clear();
    _pageCharBoundsCache.clear();
    _pageTextInFlight.clear();
    _pendingRenderQueue.clear();
    _currentlyRenderingIndex = null;
    _isRustWorkerBusy = false;
    _activeNativeRenders = 0;
    _workerGeneration++;
  }
}
