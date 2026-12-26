import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/services/bubble_platform_service.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/bubbles/models/bubble_book_slot.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Current surface state of the floating reading bubbles session.
enum BubbleDisplayState {
  /// Standard full-screen Ferrous app inside MainActivity; no bubble overlay active.
  inApp,

  /// Native 58dp collapsed floating bubble head over other Android apps.
  collapsed,

  /// Translucent expanded reading canvas hosted inside BubbleCanvasActivity.
  expanded,

  /// MainActivity is foregrounded while bubble slots remain parked (native head
  /// hidden with `View.GONE` and background TTS preserved uninterrupted).
  suspendedInApp,
}

/// 3-tier memory hydration classification for an open bubble book slot.
enum BubbleSlotTier {
  /// Tier 1: Currently mounted inside expanded BubbleCanvasActivity (max 1).
  active,

  /// Tier 2: Headless background TTS audio only, 0 mounted UI widgets (0 or 1).
  warmTts,

  /// Tier 3: Lightweight metadata slot (~2 KB RAM), 0 reader/GPU/PDFium caches.
  hibernated,
}

/// Outcome of attempting to open one or more books in a floating bubble.
enum BubbleOpenStatus {
  /// Book(s) added and bubble session started or updated.
  opened,

  /// Book was already open in the bubble stack; focused its existing head.
  focusedExisting,

  /// Adding would exceed the soft cap (default 5); caller should prompt user.
  capReached,

  /// Bubble mode is disabled in Settings.
  disabled,

  /// Overlay permission (`SYSTEM_ALERT_WINDOW`) is missing or was revoked.
  permissionDenied,

  /// Native platform failed to start or update the bubble session.
  failed,
}

@immutable
class BubbleOpenResult {
  final BubbleOpenStatus status;
  final List<BubbleBookSlot> replacementCandidates;

  const BubbleOpenResult(
    this.status, {
    this.replacementCandidates = const [],
  });

  bool get isSuccess =>
      status == BubbleOpenStatus.opened ||
      status == BubbleOpenStatus.focusedExisting;
}

class _ActiveFullScreenReaderHandle {
  final Object token;
  final String bookId;
  final VoidCallback popReader;

  const _ActiveFullScreenReaderHandle({
    required this.token,
    required this.bookId,
    required this.popReader,
  });
}

/// Owns the floating reading bubble session across Ferrous's single shared
/// FlutterEngine: ordered [BubbleBookSlot] list, active book selection,
/// collapsed/expanded/in-app display state, 5-book soft cap with oldest
/// inactive non-TTS replacement, Hive recovery persistence, [BookRepository]
/// deletion pruning, and native [BubblePlatformService] coordination.
class BubbleSessionController extends ChangeNotifier {
  static const String settingsBoxName = 'settings';
  static const String keyOpenBookIds = 'bubble_open_book_ids';
  static const String keyActiveBookId = 'bubble_active_book_id';
  static const int _defaultAccentArgb = 0xFFE0623A;

  final BookRepository _bookRepository;
  final BubbleSettingsController _settings;
  final BubblePlatformService _platform;
  final TtsCoordinator _ttsCoordinator;
  final ReaderMemoryGovernor _memoryGovernor;
  final ReaderThemeRepository? _readerThemeRepository;

  Box<dynamic>? _settingsBox;
  final List<BubbleBookSlot> _slots = <BubbleBookSlot>[];
  String? _activeBookId;
  BubbleDisplayState _displayState = BubbleDisplayState.inApp;
  BubbleExpandRequest? _lastExpandRequest;
  bool _wasLaunchedFromMainApp = false;
  bool _isEInk = false;
  int _accentColorArgb = _defaultAccentArgb;
  String? _themeName;
  int? _surfaceColorArgb;
  int? _borderColorArgb;
  String? _cornerStyle;
  bool _lastSyncedTtsForegroundActive = false;
  bool _lastSyncedTtsPlaying = false;
  String _lastSyncedTtsTitle = '';
  BubbleHeadPayload? _lastPushedHeadPayload;
  bool _isHandlingUserLeaveHint = false;
  bool _isLaunchingExpandedFromMain = false;
  bool _hasPreservedAudioFocus = false;
  Timer? _expandLaunchGuardTimer;
  bool _disposed = false;

  _ActiveFullScreenReaderHandle? _activeFullScreenReader;

  /// Wired by [ReaderApp] in `main.dart` to navigate to [ReaderScreen] when
  /// promoting a bubble book back to full-screen `MainActivity`.
  void Function(Book book)? onNavigateToFullScreenBook;

  BubbleSessionController({
    required BookRepository bookRepository,
    required BubbleSettingsController settings,
    required BubblePlatformService platform,
    required TtsCoordinator ttsCoordinator,
    required ReaderMemoryGovernor memoryGovernor,
    ReaderThemeRepository? readerThemeRepository,
    Box<dynamic>? settingsBox,
  })  : _bookRepository = bookRepository,
        _settings = settings,
        _platform = platform,
        _ttsCoordinator = ttsCoordinator,
        _memoryGovernor = memoryGovernor,
        _readerThemeRepository = readerThemeRepository,
        _settingsBox = settingsBox {
    _bookRepository.addListener(_onBookRepositoryChanged);
    _settings.addListener(_onSettingsChanged);
    _ttsCoordinator.addListener(_onTtsCoordinatorChanged);
    _bindPlatformCallbacks();
  }

  // --- Read-only state getters ---

  List<BubbleBookSlot> get slots => List<BubbleBookSlot>.unmodifiable(_slots);

  int get slotCount => _slots.length;

  bool get hasOpenSlots => _slots.isNotEmpty;

  String? get activeBookId => _activeBookId;

  BubbleDisplayState get displayState => _displayState;

  bool get isInApp => _displayState == BubbleDisplayState.inApp;

  bool get isSuspendedInApp =>
      _displayState == BubbleDisplayState.suspendedInApp;

  bool get hasSuspendedBubbles =>
      _displayState == BubbleDisplayState.suspendedInApp && _slots.isNotEmpty;

  bool get isBubbleActive =>
      _displayState == BubbleDisplayState.collapsed ||
      _displayState == BubbleDisplayState.expanded;

  bool get hasActiveOrSuspendedSession =>
      _displayState != BubbleDisplayState.inApp && _slots.isNotEmpty;

  bool get isCollapsed => _displayState == BubbleDisplayState.collapsed;

  bool get isExpanded => _displayState == BubbleDisplayState.expanded;

  bool get isLaunchingExpandedFromMain => _isLaunchingExpandedFromMain;

  BubbleExpandRequest? get lastExpandRequest => _lastExpandRequest;

  String? get activeFullScreenBookId => _activeFullScreenReader?.bookId;

  BubblePlatformService get platform => _platform;

  BubbleSettingsController get settings => _settings;

  BubbleBookSlot? get activeSlot {
    final id = _activeBookId;
    if (id == null) return _slots.isNotEmpty ? _slots.first : null;
    for (final slot in _slots) {
      if (slot.bookId == id) return slot;
    }
    return _slots.isNotEmpty ? _slots.first : null;
  }

  /// Always reloads a fresh [Book] snapshot from [BookRepository] so reading
  /// progress, cover path, and settings never drift from Hive.
  Book? get activeBook {
    final id = activeSlot?.bookId;
    if (id == null) return null;
    return _bookRepository.getBook(id);
  }

  Book? freshBookForId(String bookId) => _bookRepository.getBook(bookId);

  bool containsBook(String bookId) {
    return _slots.any((slot) => slot.bookId == bookId);
  }

  /// Returns the current 3-tier memory hydration state for [bookId].
  ///
  /// - [BubbleSlotTier.active]: mounted inside the expanded bubble canvas (max 1).
  /// - [BubbleSlotTier.warmTts]: speaking or paused headlessly via [TtsCoordinator].
  /// - [BubbleSlotTier.hibernated]: metadata-only slot with evicted GPU/PDFium caches.
  BubbleSlotTier tierForBook(String bookId) {
    if (!containsBook(bookId)) return BubbleSlotTier.hibernated;
    if (_displayState == BubbleDisplayState.expanded &&
        _activeBookId == bookId) {
      return BubbleSlotTier.active;
    }
    if (_ttsCoordinator.isBookActive(bookId)) {
      return BubbleSlotTier.warmTts;
    }
    return BubbleSlotTier.hibernated;
  }

  bool wouldExceedCap(String bookId) {
    return !containsBook(bookId) && _slots.length >= _settings.maxCount;
  }

  int overflowCountForBooks(Iterable<Book> books) {
    final existingIds = _slots.map((s) => s.bookId).toSet();
    final incomingNewIds = <String>{};
    for (final book in books) {
      if (!existingIds.contains(book.id)) {
        incomingNewIds.add(book.id);
      }
    }
    final overflow = (_slots.length + incomingNewIds.length) - _settings.maxCount;
    return overflow > 0 ? overflow : 0;
  }

  /// Selects up to [count] oldest inactive, non-TTS-playing slots eligible
  /// for replacement when opening new book(s) above the 5-book soft cap.
  List<BubbleBookSlot> findReplacementCandidates(
    int count, {
    Set<String> excludeBookIds = const {},
  }) {
    if (count <= 0 || _slots.isEmpty) return const [];

    bool isTtsProtected(BubbleBookSlot slot) =>
        _ttsCoordinator.isBookActive(slot.bookId);

    final primary = _slots
        .where(
          (slot) =>
              slot.bookId != _activeBookId &&
              !excludeBookIds.contains(slot.bookId) &&
              !isTtsProtected(slot),
        )
        .toList()
      ..sort((a, b) => a.lastActivatedAt.compareTo(b.lastActivatedAt));

    if (primary.length >= count) {
      return primary.take(count).toList(growable: false);
    }

    // Fallback if active slot itself is non-TTS and needed to satisfy count
    final selectedIds = primary.map((s) => s.bookId).toSet();
    final fallbackNonTts = _slots
        .where(
          (slot) =>
              !selectedIds.contains(slot.bookId) &&
              !excludeBookIds.contains(slot.bookId) &&
              !isTtsProtected(slot),
        )
        .toList()
      ..sort((a, b) => a.lastActivatedAt.compareTo(b.lastActivatedAt));

    return [...primary, ...fallbackNonTts].take(count).toList(growable: false);
  }

  // --- Initialization & theme sync ---

  Future<void> init() async {
    try {
      _settingsBox ??= await Hive.openBox(
        settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      _restorePersistedSlots();
      await _reconcileWithNativeOverlayOnStartup();
    } catch (e) {
      debugPrint('BubbleSessionController.init failed: $e');
    }
  }

  /// Synchronizes Dart session state with `BubbleOverlayService` /
  /// `BubbleCanvasActivity` after cold process-death restoration (e.g.
  /// `START_REDELIVER_INTENT` or notification tap).
  Future<void> _reconcileWithNativeOverlayOnStartup() async {
    if (_disposed) return;
    final nativeState = await _platform.getNativeOverlayState();
    if (_disposed || nativeState == null) {
      return;
    }

    if (!nativeState.isServiceRunning) {
      // Clear stale persisted slots when the overlay service is no longer alive
      // so cold-start recovery cannot resurrect ghost parked bubbles.
      if (_slots.isNotEmpty || _activeBookId != null) {
        _slots.clear();
        _activeBookId = null;
        _displayState = BubbleDisplayState.inApp;
        await _persistSlots();
        notifyListeners();
      }
      return;
    }

    _pruneMissingBooks();

    if (_slots.isEmpty) {
      _displayState = BubbleDisplayState.inApp;
      await _persistSlots();
      await _platform.closeAllBubblesAndExit(closeMainApp: false);
      notifyListeners();
      return;
    }

    if (nativeState.hostMode == BubbleHostMode.main ||
        nativeState.isSuppressedForMainApp) {
      _displayState = BubbleDisplayState.suspendedInApp;
    } else if (nativeState.isCanvasVisible || nativeState.isExpanding) {
      _displayState = BubbleDisplayState.expanded;
    } else {
      _displayState = BubbleDisplayState.collapsed;
    }

    notifyListeners();
    await _pushHeadUpdateToNative(force: true);
    _syncTtsForegroundToNative(force: true);
  }

  /// Updates the current [AppTheme], accent color, and optional theme ambiance
  /// tokens so the native collapsed bubble head matches every theme immediately.
  void updateAppTheme(
    AppTheme appTheme,
    Color accentColor, {
    Color? surfaceColor,
    Color? borderColor,
    String? cornerStyle,
  }) {
    final nextEInk = appTheme == AppTheme.eInk;
    final nextAccent = accentColor.toARGB32();
    final nextThemeName = appTheme.name;
    final nextSurface = surfaceColor?.toARGB32();
    final nextBorder = borderColor?.toARGB32();
    if (_isEInk == nextEInk &&
        _accentColorArgb == nextAccent &&
        _themeName == nextThemeName &&
        _surfaceColorArgb == nextSurface &&
        _borderColorArgb == nextBorder &&
        _cornerStyle == cornerStyle) {
      return;
    }
    _isEInk = nextEInk;
    _accentColorArgb = nextAccent;
    _themeName = nextThemeName;
    _surfaceColorArgb = nextSurface;
    _borderColorArgb = nextBorder;
    _cornerStyle = cornerStyle;
    if (hasActiveOrSuspendedSession) {
      unawaited(_pushHeadUpdateToNative());
    }
  }

  // --- Active full-screen reader tracking (for onUserLeaveHint & A1 handoff) ---

  void registerFullScreenReader({
    required Object token,
    required String bookId,
    required VoidCallback popReader,
  }) {
    _activeFullScreenReader = _ActiveFullScreenReaderHandle(
      token: token,
      bookId: bookId,
      popReader: popReader,
    );
    detachBookIfSuspended(bookId);
  }

  /// Sub-policy A1 helper for non-full-screen reader hosts (such as Split View)
  /// that should detach [bookId] from suspended parked bubble slots without
  /// registering for single-book `onUserLeaveHint` auto-minimize.
  void detachBookIfSuspended(String bookId) {
    if (_displayState == BubbleDisplayState.suspendedInApp &&
        containsBook(bookId)) {
      unawaited(_detachBookFromSuspendedBubbles(bookId));
    }
  }

  void unregisterFullScreenReader(Object token) {
    if (_activeFullScreenReader?.token == token) {
      _activeFullScreenReader = null;
    }
  }

  // --- Session mutations ---

  /// Opens [book] in the floating bubble stack (deduplicating if already open).
  ///
  /// When the soft cap (`settings.maxCount`, default 5) would be exceeded and
  /// [replaceOldestIfFull] is `false`, returns [BubbleOpenStatus.capReached]
  /// along with the oldest inactive non-TTS candidate so the caller can prompt
  /// the user before replacing it.
  Future<BubbleOpenResult> openBookInBubble(
    Book book, {
    bool startExpanded = false,
    bool replaceOldestIfFull = false,
    bool launchedFromMainApp = true,
  }) async {
    return openBooksInBubble(
      <Book>[book],
      startExpanded: startExpanded,
      replaceOldestIfFull: replaceOldestIfFull,
      launchedFromMainApp: launchedFromMainApp,
    );
  }

  /// Opens one or more [books] in the floating bubble stack (used both for
  /// single-book launch and Split View's "Bubble both books").
  Future<BubbleOpenResult> openBooksInBubble(
    List<Book> books, {
    bool startExpanded = false,
    bool replaceOldestIfFull = false,
    bool launchedFromMainApp = true,
  }) async {
    if (_disposed || books.isEmpty) {
      return const BubbleOpenResult(BubbleOpenStatus.failed);
    }
    if (!_settings.bubbleModeEnabled) {
      return const BubbleOpenResult(BubbleOpenStatus.disabled);
    }

    final hasOverlay = await _platform.hasOverlayPermission();
    if (!hasOverlay) {
      return const BubbleOpenResult(BubbleOpenStatus.permissionDenied);
    }

    // Deduplicate input list while preserving order
    final uniqueBooks = <Book>[];
    final seenIds = <String>{};
    for (final b in books) {
      if (seenIds.add(b.id)) {
        uniqueBooks.add(_bookRepository.getBook(b.id) ?? b);
      }
    }

    final allAlreadyOpen =
        uniqueBooks.every((book) => containsBook(book.id));
    final overflow = overflowCountForBooks(uniqueBooks);

    if (overflow > 0 && !replaceOldestIfFull) {
      final candidates = findReplacementCandidates(
        overflow,
        excludeBookIds: seenIds,
      );
      return BubbleOpenResult(
        BubbleOpenStatus.capReached,
        replacementCandidates: candidates,
      );
    }

    final previousSlots = List<BubbleBookSlot>.from(_slots);
    final previousActiveBookId = _activeBookId;
    final previousWasLaunchedFromMainApp = _wasLaunchedFromMainApp;

    if (overflow > 0 && replaceOldestIfFull) {
      final toReplace = findReplacementCandidates(
        overflow,
        excludeBookIds: seenIds,
      );
      for (final victim in toReplace) {
        await _evictBookResources(
          victim.bookId,
          slot: victim,
          stopTtsIfOwner: false,
        );
        _slots.removeWhere((s) => s.bookId == victim.bookId);
      }
    }

    final now = DateTime.now();
    for (int i = 0; i < uniqueBooks.length; i++) {
      final fresh = _bookRepository.getBook(uniqueBooks[i].id) ?? uniqueBooks[i];
      final activationTime = now.add(Duration(microseconds: i));
      final existingIdx = _slots.indexWhere((s) => s.bookId == fresh.id);
      if (existingIdx != -1) {
        _slots[existingIdx] = BubbleBookSlot.fromBook(
          fresh,
          lastActivatedAt: activationTime,
        );
      } else {
        _slots.add(
          BubbleBookSlot.fromBook(
            fresh,
            lastActivatedAt: activationTime,
          ),
        );
      }
    }

    // Make the first requested book active (with latest timestamp so it isn't
    // immediately picked as oldest on subsequent replacements).
    final primaryBook =
        _bookRepository.getBook(uniqueBooks.first.id) ?? uniqueBooks.first;
    final primaryIdx = _slots.indexWhere((s) => s.bookId == primaryBook.id);
    if (primaryIdx != -1) {
      _slots[primaryIdx] = _slots[primaryIdx].copyWith(
        lastActivatedAt: DateTime.now(),
      );
    }

    final previousState = _displayState;
    final isFromMainApp = previousState == BubbleDisplayState.inApp ||
        previousState == BubbleDisplayState.suspendedInApp;
    _activeBookId = primaryBook.id;
    if (launchedFromMainApp && isFromMainApp) {
      _wasLaunchedFromMainApp = true;
    }

    final targetState =
        startExpanded ? BubbleDisplayState.expanded : BubbleDisplayState.collapsed;

    if (isFromMainApp && startExpanded) {
      _startExpandLaunchGuard();
    }

    // Set expanded state BEFORE entering native session so BubbleCanvasActivity
    // renders the bubble surface on its very first frame with zero AppShell flash.
    _displayState = targetState;
    await _persistSlots();
    notifyListeners();

    final payload = _buildHeadPayload();
    bool ok;
    if (isFromMainApp ||
        (startExpanded && previousState == BubbleDisplayState.collapsed)) {
      ok = await _platform.enterBubbleSession(
        payload,
        startExpanded: startExpanded,
      );
    } else {
      ok = await _platform.updateBubbleHead(payload);
    }

    if (!ok) {
      if (isFromMainApp && startExpanded) {
        _clearExpandLaunchGuard();
      }
      _slots
        ..clear()
        ..addAll(previousSlots);
      _activeBookId = previousActiveBookId;
      _wasLaunchedFromMainApp = previousWasLaunchedFromMainApp;
      _displayState = previousState;
      await _persistSlots();
      if (!_disposed) {
        notifyListeners();
      }
      return const BubbleOpenResult(BubbleOpenStatus.failed);
    }

    _lastPushedHeadPayload = payload;
    _syncTtsForegroundToNative(force: true);
    _bookRepository.notifyListeners();

    return BubbleOpenResult(
      allAlreadyOpen
          ? BubbleOpenStatus.focusedExisting
          : BubbleOpenStatus.opened,
    );
  }

  /// Switches the active book inside the bubble canvas, evicting outgoing
  /// heavy GPU/PDF caches while preserving background TTS playback if active.
  Future<void> selectBook(String bookId) async {
    if (_disposed) return;
    final index = _slots.indexWhere((s) => s.bookId == bookId);
    if (index == -1) return;

    final previousBookId = _activeBookId;
    if (previousBookId == bookId) return;

    final previousSlot = previousBookId != null
        ? _findSlotById(previousBookId)
        : null;

    _memoryGovernor.cancelActivePrefetches();
    if (previousBookId != null) {
      await _evictBookResources(
        previousBookId,
        slot: previousSlot,
        stopTtsIfOwner: false,
      );
      if (_isHeavyImageFormat(previousSlot?.format)) {
        _memoryGovernor.trimImageCache();
      }
    }

    final fresh = _bookRepository.getBook(bookId);
    if (fresh == null) {
      await removeBook(bookId);
      return;
    }

    final refreshedIndex = _slots.indexWhere((s) => s.bookId == bookId);
    if (refreshedIndex == -1) return;

    _slots[refreshedIndex] = BubbleBookSlot.fromBook(
      fresh,
      lastActivatedAt: DateTime.now(),
    );
    _activeBookId = bookId;
    await _persistSlots();
    notifyListeners();

    if (hasActiveOrSuspendedSession) {
      await _pushHeadUpdateToNative();
    }
  }

  /// Removes [bookId] from the bubble stack. If it was speaking TTS, stops TTS.
  /// When the final book is removed, shuts down the bubble session cleanly.
  Future<void> removeBook(String bookId) async {
    if (_disposed) return;
    final idx = _slots.indexWhere((s) => s.bookId == bookId);
    if (idx == -1) return;

    final wasActive = _activeBookId == bookId;
    final removedSlot = _slots.removeAt(idx);

    if (wasActive) {
      _memoryGovernor.cancelActivePrefetches();
    }
    await _evictBookResources(
      bookId,
      slot: removedSlot,
      stopTtsIfOwner: true,
    );
    if (_isHeavyImageFormat(removedSlot.format)) {
      _memoryGovernor.trimImageCache();
    }

    if (_slots.isEmpty) {
      await closeAllBubbles(closeMainApp: _wasLaunchedFromMainApp);
      return;
    }

    if (wasActive) {
      final nextIdx = idx < _slots.length ? idx : _slots.length - 1;
      final nextSlot = _slots[nextIdx];
      final fresh = _bookRepository.getBook(nextSlot.bookId);
      if (fresh != null) {
        _slots[nextIdx] = BubbleBookSlot.fromBook(
          fresh,
          lastActivatedAt: DateTime.now(),
        );
      }
      _activeBookId = nextSlot.bookId;
    }

    await _persistSlots();
    notifyListeners();

    if (hasActiveOrSuspendedSession) {
      await _pushHeadUpdateToNative();
      _syncTtsForegroundToNative();
    }
  }

  /// Collapses the expanded bubble canvas back into the native 58dp head.
  ///
  /// Transitions the active book to Tier 3 (Hibernated) or Tier 2 (Warm TTS),
  /// cancels pending PDF/CBZ prefetches, evicts any active PDF document from
  /// Rust's pool, trims Flutter's image cache, and flushes Hive persistence.
  Future<void> collapseToHead() async {
    if (_disposed || _displayState != BubbleDisplayState.expanded) return;

    _clearExpandLaunchGuard();
    final outgoingSlot = activeSlot;
    _memoryGovernor.cancelActivePrefetches();
    _displayState = BubbleDisplayState.collapsed;
    notifyListeners();

    if (outgoingSlot != null) {
      await _evictBookResources(
        outgoingSlot.bookId,
        slot: outgoingSlot,
        stopTtsIfOwner: false,
      );
    }
    _memoryGovernor.trimImageCache();

    await _persistSlots();
    await _flushPersistenceSafely();

    await _pushHeadUpdateToNative(force: true);
    await _platform.collapseBubble();
  }

  /// Promotes [bookId] from bubble mode into the full-screen `MainActivity`
  /// reader at its exact saved progress.
  Future<void> promoteToFullApp(
    String bookId, {
    bool keepRemainingBubbles = false,
  }) async {
    if (_disposed) return;

    _memoryGovernor.cancelActivePrefetches();
    await _readerThemeRepository?.flush();

    // Preserve active TTS audio while transitioning from bubble reader to full-screen.
    if (_ttsCoordinator.isBookActive(bookId)) {
      _ttsCoordinator.detachLeaseForBackground(bookId);
    }

    final freshBook = _bookRepository.getBook(bookId);

    if (keepRemainingBubbles) {
      _slots.removeWhere((s) => s.bookId == bookId);
      if (_slots.isEmpty) {
        _activeBookId = null;
      } else if (_activeBookId == bookId) {
        _activeBookId = _slots.first.bookId;
      }
    } else {
      for (final slot in _slots) {
        if (slot.bookId != bookId) {
          await _evictBookResources(
            slot.bookId,
            slot: slot,
            stopTtsIfOwner: true,
          );
        }
      }
      _slots.clear();
      _activeBookId = null;
    }

    final hasRemaining = keepRemainingBubbles && _slots.isNotEmpty;
    _displayState =
        hasRemaining ? BubbleDisplayState.collapsed : BubbleDisplayState.inApp;
    _wasLaunchedFromMainApp = false;
    _lastPushedHeadPayload = null;

    await _persistSlots();
    notifyListeners();

    await _platform.promoteToFullApp(
      bookId,
      keepRemainingBubbles: hasRemaining,
    );

    if (hasRemaining) {
      await _pushHeadUpdateToNative();
    } else {
      _syncTtsForegroundToNative(force: true);
    }

    _bookRepository.notifyListeners();
    if (freshBook != null) {
      onNavigateToFullScreenBook?.call(freshBook);
    }
  }

  /// Flushes all state cleanly, stops TTS, clears slots, and shuts down the
  /// native overlay service (and backgrounded MainActivity when [closeMainApp]
  /// is true).
  Future<void> closeAllBubbles({bool closeMainApp = false}) async {
    if (_disposed) return;

    _clearExpandLaunchGuard();
    _hasPreservedAudioFocus = false;
    _memoryGovernor.cancelActivePrefetches();

    final slotsToEvict = List<BubbleBookSlot>.from(_slots);
    _slots.clear();
    _activeBookId = null;
    _displayState = BubbleDisplayState.inApp;
    _wasLaunchedFromMainApp = false;
    _lastPushedHeadPayload = null;
    notifyListeners();

    for (final slot in slotsToEvict) {
      await _evictBookResources(
        slot.bookId,
        slot: slot,
        stopTtsIfOwner: false,
      );
    }
    _memoryGovernor.trimImageCache();

    await _ttsCoordinator.stopAll();
    _lastSyncedTtsForegroundActive = false;
    _lastSyncedTtsPlaying = false;
    _lastSyncedTtsTitle = '';

    await _persistSlots();
    await _flushPersistenceSafely();
    _bookRepository.notifyListeners();

    await _platform.closeAllBubblesAndExit(closeMainApp: closeMainApp);
  }

  /// Re-opens the expanded bubble reading canvas from parked slots while
  /// `MainActivity` is foregrounded (`suspendedInApp`).
  Future<bool> resumeSuspendedBubbles() async {
    if (_disposed ||
        _displayState != BubbleDisplayState.suspendedInApp ||
        _slots.isEmpty) {
      return false;
    }

    final hasOverlay = await _platform.hasOverlayPermission();
    if (_disposed || _displayState != BubbleDisplayState.suspendedInApp) {
      return false;
    }
    if (!hasOverlay) {
      return false;
    }

    _pruneMissingBooks();
    if (_slots.isEmpty) {
      await closeAllBubbles(closeMainApp: false);
      return false;
    }

    final active = activeSlot;
    if (active != null) {
      final fresh = _bookRepository.getBook(active.bookId);
      if (fresh != null) {
        final idx = _slots.indexWhere((s) => s.bookId == fresh.id);
        if (idx != -1) {
          _slots[idx] = BubbleBookSlot.fromBook(
            fresh,
            lastActivatedAt: DateTime.now(),
          );
        }
        _activeBookId = fresh.id;
      }
    }

    _startExpandLaunchGuard();
    _displayState = BubbleDisplayState.expanded;
    await _persistSlots();
    notifyListeners();

    final payload = _buildHeadPayload();
    final ok = await _platform.enterBubbleSession(
      payload,
      startExpanded: true,
    );
    if (!ok) {
      _clearExpandLaunchGuard();
      if (!_disposed) {
        _displayState = BubbleDisplayState.suspendedInApp;
        notifyListeners();
      }
      return false;
    }

    _lastPushedHeadPayload = payload;
    _syncTtsForegroundToNative(force: true);
    return true;
  }

  /// Collapses the expanded canvas if the user leaves `BubbleCanvasActivity`
  /// via Home/Recents so tapping the Ferrous launcher icon never reveals a
  /// stale expanded route inside `MainActivity`.
  void handleAppPausedWhileExpanded() {
    if (_disposed || _displayState != BubbleDisplayState.expanded) return;
    unawaited(collapseToHead());
  }

  // --- Platform callbacks (Kotlin -> Dart) ---

  void _bindPlatformCallbacks() {
    _platform.onExpandRequested = _handleExpandRequested;
    _platform.onCollapsedStackDismissed = _handleCollapsedStackDismissed;
    _platform.onUserLeaveHint = _handleUserLeaveHint;
    _platform.onAudioFocusChanged = _handleAudioFocusChanged;
    _platform.onThermalStatusChanged = _handleThermalStatusChanged;
    _platform.onNotificationTtsAction = _handleNotificationTtsAction;
    _platform.onHostModeChanged = _handleHostModeChanged;
  }

  Future<void> _handleHostModeChanged(BubbleHostMode mode) async {
    if (_disposed) return;
    final previousState = _displayState;
    DiagnosticLogger.instance.log(
      'Bubbles',
      'hostMode=${mode.wireName} prevState=$previousState slots=${_slots.length}',
    );

    switch (mode) {
      case BubbleHostMode.main:
        _clearExpandLaunchGuard();
        if (previousState == BubbleDisplayState.inApp) {
          break;
        }
        final wasExpanded = _displayState == BubbleDisplayState.expanded;
        final outgoingSlot = wasExpanded ? activeSlot : null;
        final nextState = _slots.isNotEmpty
            ? BubbleDisplayState.suspendedInApp
            : BubbleDisplayState.inApp;

        if (wasExpanded) {
          _memoryGovernor.cancelActivePrefetches();
        }
        if (_displayState != nextState) {
          _displayState = nextState;
          notifyListeners();
        }
        if (wasExpanded) {
          if (outgoingSlot != null &&
              outgoingSlot.bookId != _activeFullScreenReader?.bookId) {
            await _evictBookResources(
              outgoingSlot.bookId,
              slot: outgoingSlot,
              stopTtsIfOwner: false,
            );
          }
          _memoryGovernor.trimImageCache();
        }
        await _persistSlots();
        break;

      case BubbleHostMode.none:
        if (_displayState == BubbleDisplayState.suspendedInApp) {
          if (_slots.isNotEmpty) {
            _displayState = BubbleDisplayState.collapsed;
            notifyListeners();
            await _pushHeadUpdateToNative(force: true);
            _syncTtsForegroundToNative(force: true);
          } else {
            _displayState = BubbleDisplayState.inApp;
            notifyListeners();
          }
        }
        break;

      case BubbleHostMode.bubble:
        _clearExpandLaunchGuard();
        break;
    }
  }

  /// Sub-policy A1: when [bookId] opens full screen inside `MainActivity`
  /// while bubbles are suspended, detach only that book from parked slots
  /// without stopping its TTS lease or evicting its active PDF document.
  Future<void> _detachBookFromSuspendedBubbles(String bookId) async {
    await Future<void>.microtask(() {});
    if (_disposed ||
        _displayState != BubbleDisplayState.suspendedInApp ||
        !containsBook(bookId)) {
      return;
    }

    _slots.removeWhere((s) => s.bookId == bookId);
    DiagnosticLogger.instance.log(
      'Bubbles',
      'A1 detached book=$bookId remaining=${_slots.length}',
    );

    if (_slots.isEmpty) {
      final preserveAudioFocus = _ttsCoordinator.isActive;
      _hasPreservedAudioFocus = preserveAudioFocus;
      _activeBookId = null;
      _displayState = BubbleDisplayState.inApp;
      _wasLaunchedFromMainApp = false;
      _lastPushedHeadPayload = null;
      _lastSyncedTtsForegroundActive = false;
      _lastSyncedTtsPlaying = false;
      _lastSyncedTtsTitle = '';
      await _persistSlots();
      notifyListeners();
      await _platform.closeAllBubblesAndExit(
        closeMainApp: false,
        preserveAudioFocus: preserveAudioFocus,
      );
      return;
    }

    if (_activeBookId == bookId) {
      _activeBookId = _slots.first.bookId;
    }
    await _persistSlots();
    notifyListeners();
    await _pushHeadUpdateToNative(force: true);
  }

  void _startExpandLaunchGuard() {
    _expandLaunchGuardTimer?.cancel();
    _isLaunchingExpandedFromMain = true;
    _expandLaunchGuardTimer = Timer(const Duration(milliseconds: 1500), () {
      _expandLaunchGuardTimer = null;
      _isLaunchingExpandedFromMain = false;
    });
  }

  void _clearExpandLaunchGuard() {
    _expandLaunchGuardTimer?.cancel();
    _expandLaunchGuardTimer = null;
    _isLaunchingExpandedFromMain = false;
  }

  Future<void> _handleExpandRequested(BubbleExpandRequest request) async {
    if (_disposed) return;
    _lastExpandRequest = request;

    if (_slots.isEmpty) {
      _restorePersistedSlots();
    }
    _pruneMissingBooks();

    if (_slots.isEmpty) {
      await closeAllBubbles(closeMainApp: false);
      return;
    }

    // Pop any active full-screen reader before mounting /bubble_canvas so two
    // live ReaderScreen trees are never mounted in the root Navigator.
    final activeReader = _activeFullScreenReader;
    if (activeReader != null) {
      if (_ttsCoordinator.isBookActive(activeReader.bookId)) {
        _ttsCoordinator.detachLeaseForBackground(activeReader.bookId);
      }
      _activeFullScreenReader = null;
      activeReader.popReader();
    }

    if (_displayState == BubbleDisplayState.suspendedInApp) {
      _startExpandLaunchGuard();
    }

    // Refresh active book metadata from Hive before mounting the reader
    final active = activeSlot;
    if (active != null) {
      final fresh = _bookRepository.getBook(active.bookId);
      if (fresh != null) {
        final idx = _slots.indexWhere((s) => s.bookId == fresh.id);
        if (idx != -1) {
          _slots[idx] = BubbleBookSlot.fromBook(
            fresh,
            lastActivatedAt: DateTime.now(),
          );
        }
        _activeBookId = fresh.id;
      }
    }

    _displayState = BubbleDisplayState.expanded;
    notifyListeners();
  }

  Future<void> _handleCollapsedStackDismissed() async {
    if (_disposed) return;
    await closeAllBubbles(closeMainApp: _wasLaunchedFromMainApp);
  }

  Future<void> _handleUserLeaveHint() async {
    if (_disposed || _isHandlingUserLeaveHint) return;
    if (!_settings.effectiveAutoMinimizeOnHome) return;
    if (_displayState != BubbleDisplayState.inApp &&
        _displayState != BubbleDisplayState.suspendedInApp) {
      return;
    }

    final activeReader = _activeFullScreenReader;
    if (activeReader == null) return;

    _isHandlingUserLeaveHint = true;
    try {
      final hasOverlay = await _platform.hasOverlayPermission();
      if (!hasOverlay) return;

      final freshBook = _bookRepository.getBook(activeReader.bookId);
      if (freshBook == null) return;

      if (_ttsCoordinator.isBookActive(freshBook.id)) {
        _ttsCoordinator.detachLeaseForBackground(freshBook.id);
      }

      // Pop the full-screen reader so PopScope saves exact progress and frees
      // GPU/PDFium/CBZ memory before entering the collapsed bubble head.
      activeReader.popReader();

      final latestAfterPop = _bookRepository.getBook(freshBook.id) ?? freshBook;
      await openBookInBubble(
        latestAfterPop,
        startExpanded: false,
        replaceOldestIfFull: true,
        launchedFromMainApp: true,
      );
    } finally {
      _isHandlingUserLeaveHint = false;
    }
  }

  Future<void> _handleAudioFocusChanged(BubbleAudioFocusEvent event) async {
    if (_disposed) return;
    await _ttsCoordinator.handleAudioFocusEvent(event.wireName);
  }

  void _handleThermalStatusChanged(int level) {
    if (_disposed) return;
    _memoryGovernor.updateThermalStatus(level);
  }

  Future<void> _handleNotificationTtsAction(
    BubbleNotificationTtsAction action,
  ) async {
    if (_disposed) return;
    switch (action) {
      case BubbleNotificationTtsAction.toggle:
        await _ttsCoordinator.togglePlayPause();
        break;
      case BubbleNotificationTtsAction.stop:
        await _ttsCoordinator.stopAll();
        break;
    }
  }

  // --- Repository, settings, and TTS listeners ---

  void _onBookRepositoryChanged() {
    if (_disposed || _slots.isEmpty) return;

    final changed = _pruneMissingBooks();
    if (!changed) return;

    if (_slots.isEmpty) {
      if (_displayState != BubbleDisplayState.inApp) {
        final closeMain = _displayState == BubbleDisplayState.suspendedInApp
            ? false
            : _wasLaunchedFromMainApp;
        unawaited(closeAllBubbles(closeMainApp: closeMain));
      } else {
        unawaited(_persistSlots());
        notifyListeners();
      }
      return;
    }

    unawaited(_persistSlots());
    notifyListeners();

    if (hasActiveOrSuspendedSession) {
      unawaited(_pushHeadUpdateToNative());
      _syncTtsForegroundToNative();
    }
  }

  bool _pruneMissingBooks() {
    bool changed = false;
    final removedSlots = <BubbleBookSlot>[];
    final previousActiveIndex = _activeBookId == null
        ? -1
        : _slots.indexWhere((s) => s.bookId == _activeBookId);

    for (int i = _slots.length - 1; i >= 0; i--) {
      final slot = _slots[i];
      final fresh = _bookRepository.getBook(slot.bookId);
      if (fresh == null) {
        _slots.removeAt(i);
        removedSlots.add(slot);
        changed = true;
      } else {
        final nextPath = fresh.filePath.isNotEmpty ? fresh.filePath : null;
        if (fresh.title != slot.title ||
            fresh.coverPath != slot.coverPath ||
            fresh.format != slot.format ||
            nextPath != slot.filePath) {
          _slots[i] = slot.copyWith(
            title: fresh.title,
            coverPath: fresh.coverPath,
            clearCoverPath: fresh.coverPath == null,
            format: fresh.format,
            filePath: nextPath,
            clearFilePath: nextPath == null,
          );
          changed = true;
        }
      }
    }

    for (final removed in removedSlots) {
      unawaited(
        _evictBookResources(
          removed.bookId,
          slot: removed,
          stopTtsIfOwner: true,
        ),
      );
    }

    if (_slots.isEmpty) {
      if (_activeBookId != null) {
        _activeBookId = null;
        changed = true;
      }
    } else if (_activeBookId == null ||
        !_slots.any((slot) => slot.bookId == _activeBookId)) {
      final nextIdx = previousActiveIndex >= 0
          ? previousActiveIndex.clamp(0, _slots.length - 1)
          : 0;
      _activeBookId = _slots[nextIdx].bookId;
      changed = true;
    }

    return changed;
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    if (!_settings.bubbleModeEnabled) {
      if (_displayState != BubbleDisplayState.inApp || _slots.isNotEmpty) {
        unawaited(closeAllBubbles(closeMainApp: false));
      }
      return;
    }

    if (hasActiveOrSuspendedSession) {
      unawaited(_pushHeadUpdateToNative());
    }
  }

  void _onTtsCoordinatorChanged() {
    if (_disposed) return;
    if (!hasActiveOrSuspendedSession) {
      if (_hasPreservedAudioFocus && !_ttsCoordinator.isActive) {
        _hasPreservedAudioFocus = false;
        _lastSyncedTtsForegroundActive = false;
        _lastSyncedTtsPlaying = false;
        _lastSyncedTtsTitle = '';
        unawaited(
          _platform.setTtsForegroundActive(
            active: false,
            title: '',
            isPlaying: false,
          ),
        );
      }
      return;
    }
    if (_ttsCoordinator.isActive) {
      _hasPreservedAudioFocus = false;
    }
    _syncTtsForegroundToNative();
    unawaited(_pushHeadUpdateToNative());
  }

  // --- Internal helpers ---

  BubbleHeadPayload _buildHeadPayload() {
    final active = activeSlot;
    return BubbleHeadPayload(
      activeBookId: active?.bookId ?? '',
      title: active?.title ?? 'Ferrous',
      coverPath: active?.coverPath,
      count: _slots.isEmpty ? 1 : _slots.length,
      isTtsPlaying: _ttsCoordinator.isPlaying,
      isEInk: _isEInk,
      accentColor: _accentColorArgb,
      autoTuckEnabled: _settings.autoTuck,
      themeName: _themeName,
      surfaceColor: _surfaceColorArgb,
      borderColor: _borderColorArgb,
      cornerStyle: _cornerStyle,
    );
  }

  Future<void> _pushHeadUpdateToNative({bool force = false}) async {
    if (_disposed || !hasActiveOrSuspendedSession || _slots.isEmpty) return;
    final payload = _buildHeadPayload();
    if (!force && payload == _lastPushedHeadPayload) return;
    _lastPushedHeadPayload = payload;
    await _platform.updateBubbleHead(payload);
  }

  BubbleBookSlot? _findSlotById(String bookId) {
    for (final slot in _slots) {
      if (slot.bookId == bookId) return slot;
    }
    return null;
  }

  bool _isHeavyImageFormat(String? format) {
    final normalized = (format ?? '').toLowerCase().trim();
    return normalized == 'pdf' || normalized == 'cbz' || normalized == 'cbr';
  }

  void _syncTtsForegroundToNative({bool force = false}) {
    final active = hasActiveOrSuspendedSession && _ttsCoordinator.isActive;
    final playing = active && _ttsCoordinator.isPlaying;
    final title = _ttsCoordinator.ownerBookTitle ?? activeSlot?.title ?? '';

    if (!force &&
        active == _lastSyncedTtsForegroundActive &&
        playing == _lastSyncedTtsPlaying &&
        title == _lastSyncedTtsTitle) {
      return;
    }

    _lastSyncedTtsForegroundActive = active;
    _lastSyncedTtsPlaying = playing;
    _lastSyncedTtsTitle = title;

    unawaited(
      _platform.setTtsForegroundActive(
        active: active,
        title: title,
        isPlaying: playing,
      ),
    );
  }

  Future<void> _evictBookResources(
    String bookId, {
    BubbleBookSlot? slot,
    required bool stopTtsIfOwner,
  }) async {
    if (stopTtsIfOwner && _ttsCoordinator.isBookOwner(bookId)) {
      await _ttsCoordinator.stopBook(bookId);
    }
    final book = _bookRepository.getBook(bookId);
    final format = (book?.format ?? slot?.format ?? '').toLowerCase().trim();
    final path = (book != null && book.filePath.isNotEmpty)
        ? book.filePath
        : (slot?.filePath ?? '');
    if (format == 'pdf' && path.isNotEmpty) {
      await _memoryGovernor.evictPdfDocument(path);
    }
  }

  void _restorePersistedSlots() {
    final box = _settingsBox;
    if (box == null || !box.isOpen) return;

    final rawIds = box.get(keyOpenBookIds);
    final rawActive = box.get(keyActiveBookId) as String?;

    _slots.clear();
    if (rawIds is List) {
      final now = DateTime.now();
      int order = 0;
      for (final item in rawIds) {
        if (item is! String || item.isEmpty) continue;
        if (_slots.any((s) => s.bookId == item)) continue;
        final book = _bookRepository.getBook(item);
        if (book == null) continue;
        _slots.add(
          BubbleBookSlot.fromBook(
            book,
            lastActivatedAt: now.add(Duration(microseconds: order++)),
          ),
        );
        if (_slots.length >= _settings.maxCount) break;
      }
    }

    if (rawActive != null && _slots.any((s) => s.bookId == rawActive)) {
      _activeBookId = rawActive;
    } else if (_slots.isNotEmpty) {
      _activeBookId = _slots.first.bookId;
    } else {
      _activeBookId = null;
    }
  }

  Future<void> _persistSlots() async {
    try {
      _settingsBox ??= await Hive.openBox(
        settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      final ids = _slots.map((s) => s.bookId).toList(growable: false);
      await _settingsBox!.put(keyOpenBookIds, ids);
      if (_activeBookId != null) {
        await _settingsBox!.put(keyActiveBookId, _activeBookId);
      } else {
        await _settingsBox!.delete(keyActiveBookId);
      }
    } catch (e) {
      debugPrint('BubbleSessionController._persistSlots failed: $e');
    }
  }

  Future<void> _flushPersistenceSafely() async {
    try {
      await _readerThemeRepository?.flush();
    } catch (_) {}

    try {
      if (Hive.isBoxOpen('books')) {
        await Hive.box<Book>('books').flush();
      }
    } catch (_) {}

    try {
      if (Hive.isBoxOpen('annotations')) {
        await Hive.box<Annotation>('annotations').flush();
      }
    } catch (_) {}

    try {
      if (Hive.isBoxOpen('reader_theme')) {
        await Hive.box<ReaderThemeConfig>('reader_theme').flush();
      }
    } catch (_) {}

    try {
      if (_settingsBox != null && _settingsBox!.isOpen) {
        await _settingsBox!.flush();
      } else if (Hive.isBoxOpen(settingsBoxName)) {
        await Hive.box<dynamic>(settingsBoxName).flush();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _clearExpandLaunchGuard();
    _bookRepository.removeListener(_onBookRepositoryChanged);
    _settings.removeListener(_onSettingsChanged);
    _ttsCoordinator.removeListener(_onTtsCoordinatorChanged);
    _platform.onExpandRequested = null;
    _platform.onCollapsedStackDismissed = null;
    _platform.onUserLeaveHint = null;
    _platform.onAudioFocusChanged = null;
    _platform.onThermalStatusChanged = null;
    _platform.onNotificationTtsAction = null;
    _platform.onHostModeChanged = null;
    super.dispose();
  }
}
