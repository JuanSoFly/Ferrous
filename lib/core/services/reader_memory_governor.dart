import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/src/rust/api/pdf.dart' as pdf_api;

/// Named Flutter imageCache budget profiles owned by [ReaderMemoryGovernor].
enum ReaderImageCacheProfile {
  defaultApp,
  cbzFullScreen,
  bubble,
  thermalConstrained,
}

/// Memory and prefetch caps for a mounted [PdfPageController].
@immutable
class PdfMemoryBudget {
  final int maxResidentPages;
  final int maxTextureDimension;
  final double maxDpr;
  final int prefetchAhead;
  final int prefetchBehind;
  final bool forceInstantPageTurn;

  const PdfMemoryBudget({
    required this.maxResidentPages,
    required this.maxTextureDimension,
    required this.maxDpr,
    required this.prefetchAhead,
    required this.prefetchBehind,
    required this.forceInstantPageTurn,
  });

  /// Computes the capped PDF decode pixel width for logical [canvasWidth] and
  /// display [devicePixelRatio], enforcing
  /// `<= min(maxTextureDimension, (canvasWidth * dpr.clamp(1.5, maxDpr)).round())`.
  int computeTargetTextureWidth(double canvasWidth, double devicePixelRatio) {
    final safeWidth = canvasWidth > 0 ? canvasWidth : 600.0;
    final minDpr = maxDpr < 1.5 ? maxDpr : 1.5;
    final effectiveDpr = devicePixelRatio.clamp(minDpr, maxDpr);
    final scaled = (safeWidth * effectiveDpr).round();
    final clampedMax = maxTextureDimension < 1 ? 1 : maxTextureDimension;
    return scaled.clamp(1, clampedMax);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfMemoryBudget &&
        other.maxResidentPages == maxResidentPages &&
        other.maxTextureDimension == maxTextureDimension &&
        other.maxDpr == maxDpr &&
        other.prefetchAhead == prefetchAhead &&
        other.prefetchBehind == prefetchBehind &&
        other.forceInstantPageTurn == forceInstantPageTurn;
  }

  @override
  int get hashCode => Object.hash(
        maxResidentPages,
        maxTextureDimension,
        maxDpr,
        prefetchAhead,
        prefetchBehind,
        forceInstantPageTurn,
      );
}

/// Memory and prefetch caps for a mounted [CbzCacheController].
@immutable
class CbzMemoryBudget {
  final int maxCacheSize;
  final int prefetchRadius;
  final bool forceInstantPageTurn;

  const CbzMemoryBudget({
    required this.maxCacheSize,
    required this.prefetchRadius,
    required this.forceInstantPageTurn,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CbzMemoryBudget &&
        other.maxCacheSize == maxCacheSize &&
        other.prefetchRadius == prefetchRadius &&
        other.forceInstantPageTurn == forceInstantPageTurn;
  }

  @override
  int get hashCode => Object.hash(
        maxCacheSize,
        prefetchRadius,
        forceInstantPageTurn,
      );
}

typedef PdfDocumentEvictor = Future<bool> Function(String path);

/// Centralizes Flutter [ImageCache] budgets, PDF/CBZ cache & prefetch caps,
/// Rust PDF document eviction, and Android thermal status degradation.
class ReaderMemoryGovernor extends ChangeNotifier {
  static const int _defaultFallbackMaxSize = 1000;
  static const int _defaultFallbackMaxBytes = 100 << 20; // 100 MiB

  final PdfDocumentEvictor _pdfEvictor;
  final Map<Object, ReaderImageCacheProfile> _activeProfiles = {};
  final Set<VoidCallback> _cancelPrefetchCallbacks = {};

  int? _baselineMaxSize;
  int? _baselineMaxBytes;
  int _thermalStatus = 0;

  ReaderMemoryGovernor({
    PdfDocumentEvictor? pdfEvictor,
  }) : _pdfEvictor = pdfEvictor ??
            ((path) => pdf_api.evictPdfDocument(path: path));

  /// Current Android `PowerManager.THERMAL_STATUS_*` level (`0 = NONE`, `2 = MODERATE`).
  int get thermalStatus => _thermalStatus;

  /// True at `THERMAL_STATUS_MODERATE` (level >= 2) or higher.
  bool get isThermallyThrottled => _thermalStatus >= 2;

  /// True at `THERMAL_STATUS_SEVERE` (level >= 3) or higher.
  bool get isSeverelyThrottled => _thermalStatus >= 3;

  /// Number of currently registered active reader prefetch cancellation hooks.
  int get activePrefetchCancellerCount => _cancelPrefetchCallbacks.length;

  /// Effective Flutter [ImageCache] budget profile currently active.
  ReaderImageCacheProfile get effectiveImageCacheProfile {
    if (isThermallyThrottled) {
      return ReaderImageCacheProfile.thermalConstrained;
    }
    if (_activeProfiles.values.contains(ReaderImageCacheProfile.bubble)) {
      return ReaderImageCacheProfile.bubble;
    }
    if (_activeProfiles.values
        .contains(ReaderImageCacheProfile.cbzFullScreen)) {
      return ReaderImageCacheProfile.cbzFullScreen;
    }
    return ReaderImageCacheProfile.defaultApp;
  }

  void _captureBaselineIfNeeded() {
    if (_baselineMaxSize != null && _baselineMaxBytes != null) return;
    try {
      final cache = PaintingBinding.instance.imageCache;
      _baselineMaxSize = cache.maximumSize > 0
          ? cache.maximumSize
          : _defaultFallbackMaxSize;
      _baselineMaxBytes = cache.maximumSizeBytes > 0
          ? cache.maximumSizeBytes
          : _defaultFallbackMaxBytes;
    } catch (_) {
      _baselineMaxSize = _defaultFallbackMaxSize;
      _baselineMaxBytes = _defaultFallbackMaxBytes;
    }
  }

  /// Applies a scoped imageCache profile for [ownerToken]. Call
  /// [releaseImageCacheProfile] with the same token in `dispose()`.
  void acquireImageCacheProfile(
    Object ownerToken,
    ReaderImageCacheProfile profile,
  ) {
    _captureBaselineIfNeeded();
    _activeProfiles[ownerToken] = profile;
    _recomputeImageCacheBudget();
  }

  /// Releases the scoped imageCache profile associated with [ownerToken].
  void releaseImageCacheProfile(Object ownerToken) {
    if (_activeProfiles.remove(ownerToken) != null) {
      _recomputeImageCacheBudget();
    }
  }

  /// Registers a callback invoked when collapsing a bubble, starting a drag,
  /// or entering thermal throttling so active readers cancel queued prefetches.
  void registerPrefetchCanceller(VoidCallback callback) {
    _cancelPrefetchCallbacks.add(callback);
  }

  void unregisterPrefetchCanceller(VoidCallback callback) {
    _cancelPrefetchCallbacks.remove(callback);
  }

  /// Cancels queued background prefetches across all active readers.
  void cancelActivePrefetches() {
    for (final cb in List<VoidCallback>.from(_cancelPrefetchCallbacks)) {
      try {
        cb();
      } catch (_) {}
    }
  }

  /// Updates the Android thermal status tier (`PowerManager.THERMAL_STATUS_*`).
  void updateThermalStatus(int level) {
    final normalized = level < 0 ? 0 : level;
    if (_thermalStatus == normalized) return;
    final wasThrottled = isThermallyThrottled;
    final wasSevere = isSeverelyThrottled;
    _thermalStatus = normalized;
    _recomputeImageCacheBudget();

    if (isThermallyThrottled) {
      cancelActivePrefetches();
    }
    if (isSeverelyThrottled) {
      trimImageCache();
    }

    if (wasThrottled != isThermallyThrottled ||
        wasSevere != isSeverelyThrottled ||
        isSeverelyThrottled) {
      notifyListeners();
    }
  }

  /// Computes PDF texture, resident cache, and prefetch limits for [host].
  PdfMemoryBudget pdfBudgetFor(
    ReaderHostData host, {
    required bool isContinuousMode,
  }) {
    final throttled = isThermallyThrottled;

    final int maxResident;
    if (throttled) {
      maxResident = host.isBubble ? 3 : (isContinuousMode ? 4 : 3);
    } else if (host.pdfMaxResidentPages != null) {
      maxResident = host.pdfMaxResidentPages!;
    } else {
      maxResident = isContinuousMode ? 8 : 4;
    }

    final int maxTextureDimension =
        throttled ? 1280 : (host.pdfMaxTextureDimension ?? 1600);

    final double maxDpr = throttled ? 1.5 : (host.pdfMaxDpr ?? 2.0);

    final int prefetchAhead;
    final int prefetchBehind;
    if (throttled) {
      prefetchAhead = 0;
      prefetchBehind = 0;
    } else {
      prefetchAhead = host.pdfPrefetchAhead ?? (isContinuousMode ? 3 : 2);
      prefetchBehind = host.pdfPrefetchBehind ?? (isContinuousMode ? 2 : 1);
    }

    return PdfMemoryBudget(
      maxResidentPages: maxResident,
      maxTextureDimension: maxTextureDimension,
      maxDpr: maxDpr,
      prefetchAhead: prefetchAhead,
      prefetchBehind: prefetchBehind,
      forceInstantPageTurn: host.forceInstantPageTurn || throttled,
    );
  }

  /// Computes CBZ decoded cache and prefetch limits for [host].
  CbzMemoryBudget cbzBudgetFor(ReaderHostData host) {
    final throttled = isThermallyThrottled;

    final int maxCacheSize =
        throttled ? 4 : (host.cbzMaxCacheSize ?? 16);
    final int prefetchRadius =
        throttled ? 0 : (host.cbzPrefetchRadius ?? 3);

    return CbzMemoryBudget(
      maxCacheSize: maxCacheSize,
      prefetchRadius: prefetchRadius,
      forceInstantPageTurn: host.forceInstantPageTurn || throttled,
    );
  }

  /// Drops Flutter's decoded image cache entries immediately.
  void trimImageCache() {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
  }

  /// Evicts a PDF document from Rust's in-memory `DOCUMENT_POOL` immediately
  /// (freeing up to 16 MB of buffered PDF bytes on bubble dismiss/hibernation).
  Future<void> evictPdfDocument(String path) async {
    if (path.isEmpty) return;
    try {
      await _pdfEvictor(path);
    } catch (_) {
      // Ignore if RustLib is not initialized (e.g. unit tests).
    }
  }

  void _recomputeImageCacheBudget() {
    _captureBaselineIfNeeded();
    final baselineSize = _baselineMaxSize ?? _defaultFallbackMaxSize;
    final baselineBytes = _baselineMaxBytes ?? _defaultFallbackMaxBytes;

    final effective = effectiveImageCacheProfile;

    try {
      final cache = PaintingBinding.instance.imageCache;
      switch (effective) {
        case ReaderImageCacheProfile.defaultApp:
          cache.maximumSize = baselineSize;
          cache.maximumSizeBytes = baselineBytes;
          break;
        case ReaderImageCacheProfile.cbzFullScreen:
          cache.maximumSize = 10;
          cache.maximumSizeBytes = 50 << 20;
          break;
        case ReaderImageCacheProfile.bubble:
          cache.maximumSize = 8;
          cache.maximumSizeBytes = 32 << 20;
          break;
        case ReaderImageCacheProfile.thermalConstrained:
          cache.maximumSize = 6;
          cache.maximumSizeBytes = 24 << 20;
          break;
      }
    } catch (_) {
      // Safe no-op if PaintingBinding is unavailable.
    }
  }
}
