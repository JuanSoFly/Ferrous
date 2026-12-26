import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:ferrous/src/rust/api/cbz.dart' as cbz_api;
import 'package:ferrous/core/utils/performance.dart';
import 'package:ferrous/core/errors/exceptions.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import '../models/page_corner_colors.dart';

class _ExtractionTask {
  final int pageIndex;
  int maxWidth;
  int priority; // 1 = Immediate (visible page), 2 = Preload
  final Completer<ui.Image?> completer;
  final DateTime createdAt;

  _ExtractionTask({
    required this.pageIndex,
    required this.maxWidth,
    required this.priority,
    required this.completer,
  }) : createdAt = DateTime.now();
}

typedef CbzPageExtractor = Future<cbz_api.CbzPageData> Function(
  String path,
  int index,
  int? maxWidth,
);

typedef CbzRawPageExtractor = Future<cbz_api.CbzRawPageData> Function(
  String path,
  int index,
);

/// Controller for serialized, priority-aware CBZ/CBR page image caching and preloading.
///
/// Features:
/// 1. Serialized archive extraction queue: never allows concurrent uncoordinated
///    reads against archive handles.
/// 2. Priority-aware scheduling: visible page (Priority 1) takes precedence over
///    background preloads (Priority 2), with forward-first preload ordering for solid RARs.
/// 3. Native platform codec decoding via `ui.instantiateImageCodec` with raw compressed
///    FFI transfer (~30x smaller) and lossless native preservation when within budget.
/// 4. Byte-budgeted LRU page cache: enforces both [maxCacheSize] and [maxCacheBytes]
///    while protecting immediate neighbor pages around [currentPage].
/// 5. Non-blocking background `PageCornerColors` extraction so adaptive backgrounds
///    update smoothly with zero page-load delay.
/// 6. Automatic retries with backoff on intermittent read errors.
class CbzCacheController {
  /// GPU-safe maximum decoded texture height for tall Webtoon/Manhwa strips.
  static const int _maxTextureHeight = 8192;
  static const int _maxQueuedCornerJobs = 4;

  final String archivePath;
  final List<String> pageNames;
  int maxCacheSize;
  int prefetchRadius;
  int maxCacheBytes;
  int maxDecodeWidth;

  // LRU cache of decoded images keyed by pageIndex
  final Map<int, ui.Image> _imageCache = {};
  final Map<int, int> _imageBytes = {};
  final List<int> _cacheOrder = [];
  int _totalCacheBytes = 0;

  // Original dimensions learned from header-only Rust inspection
  final Map<int, ({int width, int height})> _origDimensions = {};

  // In-flight extraction requests
  final Map<int, Future<ui.Image?>> _inFlightRequests = {};

  // Serialized task queue
  final List<_ExtractionTask> _taskQueue = [];
  bool _isProcessingQueue = false;
  bool _disposed = false;
  int _currentPage = 0;

  static final RegExp _errorPrefixRegex = RegExp(r'^(Exception|Error|AnyhowError):\s*');

  // Specific extraction error messages keyed by pageIndex
  final Map<int, String> _pageErrors = {};

  final Map<int, double> _aspectRatios = {};
  double? _averageAspectRatio;

  final Map<int, PageCornerColors> _cornerColors = {};
  final Queue<(int, Uint8List)> _cornerColorQueue = Queue();
  bool _isExtractingCornerColors = false;

  final CbzPageExtractor? pageExtractor;
  final CbzRawPageExtractor? rawPageExtractor;
  final void Function(int pageIndex)? onCornerColorsUpdated;
  final Duration retryDelay;

  CbzCacheController({
    required this.archivePath,
    required this.pageNames,
    this.maxCacheSize = 16,
    this.prefetchRadius = 3,
    this.maxCacheBytes = CbzMemoryBudget.defaultMaxCacheBytes,
    this.maxDecodeWidth = CbzMemoryBudget.defaultMaxDecodeWidth,
    this.pageExtractor,
    this.rawPageExtractor,
    this.onCornerColorsUpdated,
    this.retryDelay = const Duration(milliseconds: 100),
  });

  /// Updates cache size, byte ceiling, decode cap, and prefetch radius dynamically.
  void applyBudget({
    required int maxCacheSize,
    required int prefetchRadius,
    int? maxCacheBytes,
    int? maxDecodeWidth,
  }) {
    this.maxCacheSize = maxCacheSize;
    this.prefetchRadius = prefetchRadius;
    if (maxCacheBytes != null) {
      this.maxCacheBytes = maxCacheBytes;
    }
    if (maxDecodeWidth != null) {
      this.maxDecodeWidth = maxDecodeWidth;
    }
    if (prefetchRadius <= 0) {
      cancelPendingPreloads();
    }
    _pruneCacheAround(_currentPage);
  }

  /// Drops queued Priority-2 background preloads while preserving Priority-1 visible loads.
  void cancelPendingPreloads() {
    if (_taskQueue.isEmpty) return;
    final remaining = <_ExtractionTask>[];
    for (final task in _taskQueue) {
      if (task.priority == 2) {
        if (!task.completer.isCompleted) {
          task.completer.complete(null);
        }
        _inFlightRequests.remove(task.pageIndex);
      } else {
        remaining.add(task);
      }
    }
    _taskQueue
      ..clear()
      ..addAll(remaining);
  }

  /// Current reading page index for distance-based priority and eviction.
  int get currentPage => _currentPage;

  /// Number of currently cached decoded images.
  int get cachedCount => _imageCache.length;

  /// Total GPU RGBA byte footprint of currently resident decoded images.
  int get totalCacheBytes => _totalCacheBytes;

  /// Original pixel dimensions of [index] if inspected via raw extraction.
  ({int width, int height})? getOriginalDimensions(int index) => _origDimensions[index];

  /// Check whether an image is decoded in cache and immediately ready to render.
  bool isPageDecoded(int index, [int? maxWidth]) {
    final img = _imageCache[index];
    if (img == null) return false;
    return !_needsResolutionUpgrade(index, img, maxWidth);
  }

  /// Get estimated aspect ratio for a page, or the global average if unknown.
  double? getEstimatedAspectRatio(int index, {double fallback = 0.70}) {
    return _aspectRatios[index] ?? _averageAspectRatio ?? fallback;
  }

  /// Get strictly verified known aspect ratio for a page, if already decoded.
  double? getKnownAspectRatio(int index) {
    return _aspectRatios[index];
  }

  /// All currently learned aspect ratios for the comic.
  Map<int, double> get allKnownAspectRatios => Map.unmodifiable(_aspectRatios);

  /// Get detected corner and edge colors for a page, if already extracted.
  PageCornerColors? getCornerColors(int index) {
    return _cornerColors[index];
  }

  /// All currently extracted corner colors for the comic.
  Map<int, PageCornerColors> get allKnownCornerColors => Map.unmodifiable(_cornerColors);

  /// Get the last recorded extraction error message for a page, if any.
  String? getPageError(int index) => _pageErrors[index];

  int get _maxExplicitDecodePixels {
    if (maxCacheBytes <= 0) return 10500000;
    // Allow up to half the cache byte budget (4 bytes/px => maxCacheBytes / 8 pixels)
    // bounded cleanly between 3 MP (thermal) and 12 MP (tall webtoons / zoomed spreads).
    return (maxCacheBytes ~/ 8).clamp(3000000, 12000000);
  }

  int _computeEffectiveDecodeCap(int origWidth, int origHeight, int requestedWidth) {
    final isConstrainedHost = maxDecodeWidth < CbzMemoryBudget.defaultMaxDecodeWidth;
    if (isConstrainedHost) {
      // Strictly honor Bubble (1600), Split (1600), and Thermal (1280) caps.
      return maxDecodeWidth;
    }

    final isLandscapeSpread = origWidth > origHeight * 1.15;
    final desiredBase = isLandscapeSpread
        ? math.max(requestedWidth, 2400)
        : math.max(requestedWidth, 1600);
    final hardCap = isLandscapeSpread
        ? math.max(maxDecodeWidth, 2400)
        : math.max(maxDecodeWidth, requestedWidth.clamp(0, 3200));
    return math.min(desiredBase, hardCap);
  }

  int? _computeCodecTargetWidth(int origWidth, int origHeight, int requestedWidth) {
    final desiredCap = _computeEffectiveDecodeCap(origWidth, origHeight, requestedWidth);
    final origPixels = origWidth * origHeight;
    final explicitPixelCeiling = _maxExplicitDecodePixels;

    // Lossless fast path: zero downscale when within width, height, and budget pixel ceiling
    // (~10.5 MP full-screen, ~4.2 MP bubble, ~3.14 MP thermal).
    if (origWidth <= desiredCap &&
        origHeight <= _maxTextureHeight &&
        origPixels <= explicitPixelCeiling) {
      return null;
    }

    int targetW = math.min(origWidth, desiredCap);
    double scaledH = origHeight * (targetW / origWidth);

    // Protect mobile GPUs (e.g. Mali GL_MAX_TEXTURE_SIZE = 8192) on extreme Webtoon strips.
    if (scaledH > _maxTextureHeight) {
      targetW = math.max(1, (targetW * (_maxTextureHeight / scaledH)).floor());
      scaledH = origHeight * (targetW / origWidth);
    }

    // Keep single decoded image within explicit GPU pixel ceiling (<= half of maxCacheBytes).
    final scaledPixels = targetW * scaledH;
    if (scaledPixels > explicitPixelCeiling) {
      final scale = math.sqrt(explicitPixelCeiling / scaledPixels);
      targetW = math.max(1, (targetW * scale).floor());
    }

    return targetW >= origWidth ? null : targetW;
  }

  /// Exposed for unit testing width/Webtoon/zoom/budget target computation.
  @visibleForTesting
  int? computeCodecTargetWidthForTest(
    int origWidth,
    int origHeight,
    int requestedWidth,
  ) =>
      _computeCodecTargetWidth(origWidth, origHeight, requestedWidth);

  bool _needsResolutionUpgrade(int index, ui.Image cached, int? requestedWidth) {
    if (requestedWidth == null || requestedWidth <= 0) return false;
    final orig = _origDimensions[index];
    if (orig == null) return false;
    if (cached.width >= orig.width) return false;

    final targetW = _computeCodecTargetWidth(orig.width, orig.height, requestedWidth) ??
        orig.width;
    return targetW > (cached.width * 1.25).round();
  }

  /// Get an image for a specific page. Returns null if loading, not in cache,
  /// or if a significantly higher decode resolution is requested for a downscaled page.
  ui.Image? getCachedImage(int index, [int? maxWidth]) {
    if (index < 0 || index >= pageNames.length) return null;
    final img = _imageCache[index];
    if (img != null && !_needsResolutionUpgrade(index, img, maxWidth)) {
      _touchCache(index);
      return img;
    }
    return null;
  }

  /// Load a page and add it to cache.
  ///
  /// If [isImmediate] is true (default), this task is assigned Priority 1 and processed ahead
  /// of any background preloads. If the page is already in flight, it attaches to the existing
  /// future and promotes its priority.
  Future<ui.Image?> loadPage(
    int index,
    int maxWidth, {
    bool isImmediate = true,
  }) async {
    if (_disposed) return null;
    if (index < 0 || index >= pageNames.length) return null;

    if (isImmediate) {
      _currentPage = index;
      _pageErrors.remove(index);
    }

    // 1. Return cached if available and sufficient resolution
    final cached = _imageCache[index];
    if (cached != null && !_needsResolutionUpgrade(index, cached, maxWidth)) {
      _touchCache(index);
      return cached.clone();
    }

    // 2. Attach to existing in-flight request if present
    if (_inFlightRequests.containsKey(index)) {
      final idx = _taskQueue.indexWhere((t) => t.pageIndex == index);
      if (idx != -1) {
        final task = _taskQueue[idx];
        if (maxWidth > task.maxWidth) {
          task.maxWidth = maxWidth;
        }
        if (isImmediate) {
          _taskQueue.removeAt(idx);
          task.priority = 1;
          _taskQueue.insert(0, task);
        }
      }
      final future = _inFlightRequests[index]!;
      final result = await future;
      if (_disposed || result == null) return null;
      final live = _imageCache[index];
      return live?.clone();
    }

    // 3. Queue new extraction task
    final completer = Completer<ui.Image?>();
    _inFlightRequests[index] = completer.future;

    final task = _ExtractionTask(
      pageIndex: index,
      maxWidth: maxWidth,
      priority: isImmediate ? 1 : 2,
      completer: completer,
    );

    if (isImmediate) {
      final insertPos = _taskQueue.lastIndexWhere((t) => t.priority == 1);
      if (insertPos == -1) {
        _taskQueue.insert(0, task);
      } else {
        _taskQueue.insert(insertPos + 1, task);
      }
    } else {
      _taskQueue.add(task);
    }

    _processQueue();

    final result = await completer.future;
    if (_disposed || result == null) return null;
    final live = _imageCache[index];
    return live?.clone();
  }

  /// Process serialized extraction queue one task at a time.
  Future<void> _processQueue() async {
    if (_isProcessingQueue || _disposed) return;
    _isProcessingQueue = true;

    try {
      while (_taskQueue.isNotEmpty && !_disposed) {
        // Sort by priority (1 before 2), then by insertion order for Priority 1,
        // or forward-first then distance to _currentPage for Priority 2 (optimal for solid RARs).
        _taskQueue.sort((a, b) {
          if (a.priority != b.priority) {
            return a.priority.compareTo(b.priority);
          }
          if (a.priority == 1) {
            return a.createdAt.compareTo(b.createdAt);
          }
          final aForward = a.pageIndex >= _currentPage;
          final bForward = b.pageIndex >= _currentPage;
          if (aForward != bForward) {
            return aForward ? -1 : 1;
          }
          final distA = (a.pageIndex - _currentPage).abs();
          final distB = (b.pageIndex - _currentPage).abs();
          if (distA != distB) {
            return distA.compareTo(distB);
          }
          return a.createdAt.compareTo(b.createdAt);
        });

        final task = _taskQueue.removeAt(0);

        if (_disposed) {
          if (!task.completer.isCompleted) {
            task.completer.complete(null);
          }
          _inFlightRequests.remove(task.pageIndex);
          continue;
        }

        // Drop stale background preloads if the user has navigated far away (> 5 pages away)
        if (task.priority == 2 && (task.pageIndex - _currentPage).abs() > 5) {
          if (!task.completer.isCompleted) {
            task.completer.complete(null);
          }
          _inFlightRequests.remove(task.pageIndex);
          continue;
        }

        // If page became cached at sufficient resolution while waiting in queue, complete immediately
        final existing = _imageCache[task.pageIndex];
        if (existing != null &&
            !_needsResolutionUpgrade(task.pageIndex, existing, task.maxWidth)) {
          _touchCache(task.pageIndex);
          if (!task.completer.isCompleted) {
            task.completer.complete(existing);
          }
          _inFlightRequests.remove(task.pageIndex);
          continue;
        }

        // Execute extraction with up to 2 retries (100ms backoff)
        ui.Image? decodedImage;
        int attempt = 0;
        const maxAttempts = 3;
        Object? lastError;
        StackTrace? lastStack;

        while (attempt < maxAttempts && decodedImage == null && !_disposed) {
          attempt++;
          try {
            decodedImage = await _extractAndDecodePage(task.pageIndex, task.maxWidth);
          } catch (e, st) {
            lastError = e;
            lastStack = st;
            debugPrint('Extraction attempt $attempt failed for page ${task.pageIndex}: $e');
            if (attempt < maxAttempts && !_disposed) {
              if (retryDelay > Duration.zero) {
                await Future.delayed(retryDelay);
              }
            }
          }
        }

        if (decodedImage != null && !_disposed) {
          _pageErrors.remove(task.pageIndex);
          _addToCache(task.pageIndex, decodedImage);
          if (!task.completer.isCompleted) {
            final stillResident =
                !_disposed && _imageCache[task.pageIndex] == decodedImage;
            task.completer.complete(stillResident ? decodedImage : null);
          }
        } else {
          if (lastError != null) {
            final formatted = _formatExtractionError(lastError);
            _pageErrors[task.pageIndex] = formatted;
            DiagnosticLogger.instance.log(
              'CBZ',
              'Failed to extract page ${task.pageIndex} from $archivePath: $formatted',
            );
          }
          if (!task.completer.isCompleted) {
            if (task.priority == 1 && lastError != null) {
              task.completer.completeError(
                ArchiveExtractionException(
                  _pageErrors[task.pageIndex] ?? 'Failed to extract page',
                  pageIndex: task.pageIndex,
                  originalError: lastError,
                  stackTrace: lastStack,
                ),
                lastStack,
              );
            } else {
              task.completer.complete(null);
            }
          }
        }
        _inFlightRequests.remove(task.pageIndex);
      }
    } finally {
      _isProcessingQueue = false;
    }
  }

  String _formatExtractionError(dynamic error) {
    final msg = error.toString().replaceFirst(_errorPrefixRegex, '');
    if (msg.contains('Encrypted') || msg.contains('password')) {
      return 'Encrypted / password-protected archive';
    }
    if (msg.contains('Corrupted') || msg.contains('damaged') || msg.contains('checksum')) {
      return 'Archive data is corrupted';
    }
    if (msg.contains('MemberNotFound') || msg.contains('not found in archive')) {
      return 'Page file missing or path mismatch in archive';
    }
    if (msg.contains('Unrar error') || msg.contains('RarError')) {
      return 'RAR extraction failed: $msg';
    }
    if (msg.contains('Zip error')) {
      return 'ZIP extraction failed: $msg';
    }
    return msg;
  }

  Future<ui.Image> _extractAndDecodePage(int index, int maxWidth) async {
    // Preserve injected legacy RGBA extractor for unit tests and direct overrides.
    if (pageExtractor != null) {
      return _extractAndDecodeLegacy(pageExtractor!, index, maxWidth);
    }

    final rawExtractor = rawPageExtractor ??
        ((path, idx) => cbz_api.getCbzPageRaw(path: path, index: idx));

    final raw = await measureAsync(
      'get_cbz_page_raw',
      () => rawExtractor(archivePath, index),
      metadata: {'page': index, 'maxWidth': maxWidth},
    );

    if (raw.origWidth <= 0 || raw.origHeight <= 0 || raw.bytes.isEmpty) {
      throw Exception('Extracted empty page bytes for page $index');
    }

    _origDimensions[index] = (width: raw.origWidth, height: raw.origHeight);
    final ar = raw.origWidth / raw.origHeight;
    _aspectRatios[index] = ar;
    _averageAspectRatio = ar;

    final targetWidth = _computeCodecTargetWidth(
      raw.origWidth,
      raw.origHeight,
      maxWidth,
    );

    try {
      final codec = await ui.instantiateImageCodec(
        raw.bytes,
        targetWidth: targetWidth,
      );
      try {
        final frame = await codec.getNextFrame();
        _scheduleCornerColorsExtraction(index, raw.bytes);
        return frame.image;
      } finally {
        codec.dispose();
      }
    } catch (codecError) {
      if (rawPageExtractor != null) {
        rethrow;
      }
      debugPrint(
        'Native codec failed for CBZ page $index, falling back to Rust decoder: $codecError',
      );
      final fallbackCap = _computeEffectiveDecodeCap(
        raw.origWidth,
        raw.origHeight,
        maxWidth,
      );
      return _extractAndDecodeLegacy(
        (path, idx, maxW) => cbz_api.getCbzPage(
          path: path,
          index: idx,
          maxWidth: maxW,
        ),
        index,
        fallbackCap,
      );
    }
  }

  Future<ui.Image> _extractAndDecodeLegacy(
    CbzPageExtractor extractor,
    int index,
    int maxWidth,
  ) async {
    final data = await measureAsync(
      'get_cbz_page',
      () => extractor(archivePath, index, maxWidth),
      metadata: {'page': index, 'maxWidth': maxWidth},
    );

    if (data.width <= 0 || data.height <= 0 || data.rgbaBytes.isEmpty) {
      throw Exception('Extracted empty page bytes for page $index');
    }

    final ar = data.width / data.height;
    _aspectRatios[index] = ar;
    _averageAspectRatio = ar;

    _cornerColors[index] = PageCornerColors.fromRgbaBytes(
      data.rgbaBytes,
      data.width,
      data.height,
    );

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      data.rgbaBytes,
      data.width,
      data.height,
      ui.PixelFormat.rgba8888,
      (image) => completer.complete(image),
    );

    return await completer.future;
  }

  void _scheduleCornerColorsExtraction(int pageIndex, Uint8List compressedBytes) {
    if (_disposed || _cornerColors.containsKey(pageIndex)) return;
    // Cap queued raw byte buffers to avoid retaining memory while scrolling quickly.
    while (_cornerColorQueue.length >= _maxQueuedCornerJobs) {
      _cornerColorQueue.removeFirst();
    }
    _cornerColorQueue.addLast((pageIndex, compressedBytes));
    if (!_isExtractingCornerColors) {
      unawaited(_drainCornerColorQueue());
    }
  }

  Future<void> _drainCornerColorQueue() async {
    if (_isExtractingCornerColors || _disposed) return;
    _isExtractingCornerColors = true;
    try {
      while (_cornerColorQueue.isNotEmpty && !_disposed) {
        final (pageIdx, bytes) = _cornerColorQueue.removeFirst();
        if (_cornerColors.containsKey(pageIdx)) continue;
        // Skip if page was already evicted and is far from active reading position.
        if (!_imageCache.containsKey(pageIdx) && (pageIdx - _currentPage).abs() > 3) {
          continue;
        }
        ui.Codec? codec;
        ui.Image? tinyImg;
        try {
          codec = await ui.instantiateImageCodec(bytes, targetWidth: 96);
          final frame = await codec.getNextFrame();
          tinyImg = frame.image;
          if (_disposed) break;
          final byteData = await tinyImg.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (byteData != null && !_disposed) {
            _cornerColors[pageIdx] = PageCornerColors.fromRgbaBytes(
              byteData.buffer.asUint8List(),
              tinyImg.width,
              tinyImg.height,
            );
            onCornerColorsUpdated?.call(pageIdx);
          }
        } catch (_) {
          // Corner color extraction is purely cosmetic; never fail page rendering.
        } finally {
          tinyImg?.dispose();
          codec?.dispose();
        }
      }
    } finally {
      _isExtractingCornerColors = false;
    }
  }

  /// Preload adjacent pages with Priority 2 (background), ordered forward-first
  /// so solid RAR streams advance sequentially before touching backward indices.
  void preloadAround(int index, int maxWidth) {
    if (_disposed) return;
    _currentPage = index;

    if (prefetchRadius <= 0) {
      _pruneCacheAround(index);
      return;
    }

    final List<int> preloadTargets;
    if (prefetchRadius == 1) {
      preloadTargets = <int>[index + 1, index - 1];
    } else if (prefetchRadius == 2) {
      preloadTargets = <int>[index + 1, index + 2, index - 1, index - 2];
    } else {
      // Forward-first order: +1, +2, +3 before -1, -2 to avoid solid RAR stream rewinds.
      preloadTargets = <int>[
        index + 1,
        index + 2,
        index + 3,
        index - 1,
        index - 2,
      ];
    }

    for (final p in preloadTargets) {
      if (p >= 0 && p < pageNames.length) {
        final cached = _imageCache[p];
        final needsLoad = cached == null || _needsResolutionUpgrade(p, cached, maxWidth);
        if (needsLoad && !_inFlightRequests.containsKey(p)) {
          loadPage(p, maxWidth, isImmediate: false);
        }
      }
    }

    _pruneCacheAround(index);
  }

  void _evictPage(int pageIndex) {
    _cacheOrder.remove(pageIndex);
    final removedBytes = _imageBytes.remove(pageIndex) ?? 0;
    _totalCacheBytes = math.max(0, _totalCacheBytes - removedBytes);
    _imageCache.remove(pageIndex)?.dispose();
  }

  void _pruneCacheAround(int currentIndex) {
    // Keep [currentIndex - 2 ... currentIndex + 3] safe in memory.
    // Only evict distance-stale pages when (page - currentIndex).abs() > 5.
    final toEvict = <int>[];
    for (final p in _cacheOrder) {
      final dist = (p - currentIndex).abs();
      if (dist > 5 && (_imageCache.length - toEvict.length) > 6) {
        toEvict.add(p);
      }
    }

    for (final p in toEvict) {
      _evictPage(p);
    }

    // Enforce both entry count (maxCacheSize) and decoded GPU byte budget (maxCacheBytes).
    final protectedRadius = maxCacheSize <= 4 ? 1 : 2;
    while (_imageCache.length > maxCacheSize ||
        (maxCacheBytes > 0 && _totalCacheBytes > maxCacheBytes)) {
      int? furthestPage;
      int maxDist = -1;
      for (final p in _cacheOrder) {
        if ((p - currentIndex).abs() <= protectedRadius) continue;
        final d = (p - currentIndex).abs();
        if (d > maxDist) {
          maxDist = d;
          furthestPage = p;
        }
      }
      if (furthestPage == null && protectedRadius > 1) {
        // Under byte pressure, narrow protection to [currentIndex - 1 .. currentIndex + 1]
        for (final p in _cacheOrder) {
          if ((p - currentIndex).abs() <= 1) continue;
          final d = (p - currentIndex).abs();
          if (d > maxDist) {
            maxDist = d;
            furthestPage = p;
          }
        }
      }
      if (furthestPage == null) {
        // Fallback: strictly honor caps by evicting furthest non-active page
        for (final p in _cacheOrder) {
          if (p == currentIndex) continue;
          final d = (p - currentIndex).abs();
          if (d > maxDist) {
            maxDist = d;
            furthestPage = p;
          }
        }
      }
      if (furthestPage != null) {
        _evictPage(furthestPage);
      } else {
        break;
      }
    }
  }

  void _addToCache(int index, ui.Image image) {
    if (_disposed) {
      image.dispose();
      return;
    }

    // If already exists, replace with new decoded instance
    if (_imageCache.containsKey(index)) {
      _evictPage(index);
    }

    final bytes = image.width * image.height * 4;
    _imageCache[index] = image;
    _imageBytes[index] = bytes;
    _totalCacheBytes += bytes;
    _cacheOrder.add(index);
    _pruneCacheAround(_currentPage);
  }

  void _touchCache(int index) {
    _cacheOrder.remove(index);
    _cacheOrder.add(index);
  }

  /// Clear all resources and pending tasks.
  void dispose() {
    _disposed = true;
    _cornerColorQueue.clear();
    for (final task in _taskQueue) {
      if (!task.completer.isCompleted) {
        task.completer.complete(null);
      }
    }
    _taskQueue.clear();
    _inFlightRequests.clear();
    for (final image in _imageCache.values) {
      image.dispose();
    }
    _imageCache.clear();
    _imageBytes.clear();
    _totalCacheBytes = 0;
    _cacheOrder.clear();
    _origDimensions.clear();
    _aspectRatios.clear();
    _cornerColors.clear();
    _pageErrors.clear();
  }
}
