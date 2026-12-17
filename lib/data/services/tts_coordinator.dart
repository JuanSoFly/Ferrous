import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:ferrous/core/utils/normalized_text_map.dart';
import 'package:ferrous/data/services/tts_service.dart';

typedef TtsServiceFactory = TtsService Function(double initialRate);

/// Lightweight in-RAM anchor mapping the currently speaking normalized TTS
/// buffer back to a book's exact chapter/page and UTF-16 raw text offsets.
///
/// Retained by [TtsCoordinator] while a book speaks headlessly in the
/// background so returning to that book reattaches live word highlighting at
/// the exact UTF-16 offset immediately.
@immutable
class TtsPlaybackContext {
  final String bookId;
  final int sectionIndex;
  final int rawBaseOffset;
  final NormalizedTextMap? normalizationMap;

  const TtsPlaybackContext({
    required this.bookId,
    this.sectionIndex = 0,
    this.rawBaseOffset = 0,
    this.normalizationMap,
  });

  /// Maps a normalized UTF-16 `[normalizedStart, normalizedEnd)` word range
  /// from [TtsService] back into the book section's raw UTF-16 offset space.
  ({int start, int end})? resolveRawRange(int? normalizedStart, int? normalizedEnd) {
    if (normalizedStart == null || normalizedEnd == null) return null;
    if (normalizedEnd <= normalizedStart) return null;

    final map = normalizationMap;
    if (map != null && map.normalizedToRaw.isNotEmpty) {
      final maxIdx = map.normalizedToRaw.length;
      final clampedStart = normalizedStart.clamp(0, maxIdx - 1);
      final clampedEnd = normalizedEnd.clamp(0, maxIdx);
      if (clampedEnd <= clampedStart) return null;

      final rawStart = map.normalizedToRaw[clampedStart];
      final rawEnd = clampedEnd < map.normalizedToRaw.length
          ? map.normalizedToRaw[clampedEnd]
          : map.normalizedToRaw[clampedEnd - 1] + 1;
      return (
        start: rawBaseOffset + rawStart,
        end: rawBaseOffset + rawEnd,
      );
    }

    return (
      start: rawBaseOffset + normalizedStart,
      end: rawBaseOffset + normalizedEnd,
    );
  }
}

/// Coordinates a single shared [TtsService] across all mounted readers
/// (full-screen, Split View panes, and multi-book floating reading bubbles).
///
/// Android's `flutter_tts` binds one process-global `TextToSpeech` instance and
/// MethodChannel callback table. Issuing scoped [TtsBookLease] handles prevents
/// multiple readers from overwriting each other's callbacks or stopping another
/// book's background playback on dispose.
///
/// Headless background guarantees:
/// - Switching away from a speaking bubble detaches its UI lease (`isHeadless`)
///   so word-progress ticks cause zero offscreen highlight repaints and zero
///   redundant coordinator/IPC notifications.
/// - Exact UTF-16 word offsets and [TtsPlaybackContext] remain tracked in RAM
///   so switching back to the speaking book reattaches live highlighting on the
///   first frame.
class TtsCoordinator extends ChangeNotifier {
  static const double normalVolume = 1.0;
  static const double duckedVolume = 0.25;

  final TtsServiceFactory _serviceFactory;

  TtsService? _engine;
  String? _ownerBookId;
  String? _ownerBookTitle;
  TtsBookLease? _activeLease;
  TtsPlaybackContext? _playbackContext;
  bool _disposed = false;
  bool _pausedByTransientFocusLoss = false;
  bool _isDucked = false;

  int? _lastKnownWordStart;
  int? _lastKnownWordEnd;
  String? _lastKnownWord;

  // Snapshot of coordinator-level state used to suppress per-word notifyListeners storms.
  TtsState _lastNotifiedState = TtsState.stopped;
  String? _lastNotifiedOwnerBookId;
  String? _lastNotifiedOwnerTitle;
  bool _lastNotifiedHeadless = false;
  bool _lastNotifiedDucked = false;

  TtsCoordinator({
    TtsService? engine,
    TtsServiceFactory? serviceFactory,
  })  : _engine = engine,
        _serviceFactory = serviceFactory ??
            ((initialRate) => TtsService(initialRate: initialRate)) {
    if (_engine != null) {
      _attachEngine(_engine!);
    }
  }

  String? get ownerBookId => _ownerBookId;
  String? get ownerBookTitle => _ownerBookTitle;

  TtsState get state => _engine?.state ?? TtsState.stopped;
  bool get isPlaying => state == TtsState.playing;
  bool get isPaused => state == TtsState.paused;
  bool get isActive => state != TtsState.stopped && _ownerBookId != null;

  /// True when a book is actively playing/paused without a mounted UI lease
  /// (e.g., while reading another bubble book or while collapsed).
  bool get isHeadless => isActive && _activeLease == null;

  /// True while output volume is ducked due to `AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK`.
  bool get isDucked => _isDucked;

  /// True when playback was paused due to `AUDIOFOCUS_LOSS_TRANSIENT` and will
  /// auto-resume when focus is regained.
  bool get isPausedByTransientFocusLoss => _pausedByTransientFocusLoss;

  double get volume => _engine?.volume ?? (_isDucked ? duckedVolume : normalVolume);

  bool isBookOwner(String bookId) => _ownerBookId == bookId;
  bool isBookPlaying(String bookId) =>
      _ownerBookId == bookId && state == TtsState.playing;
  bool isBookActive(String bookId) =>
      _ownerBookId == bookId && state != TtsState.stopped;

  TtsPlaybackContext? get playbackContext => _playbackContext;

  int? get currentWordStart => _engine?.currentWordStart ?? _lastKnownWordStart;
  int? get currentWordEnd => _engine?.currentWordEnd ?? _lastKnownWordEnd;
  String? get currentWord => _engine?.currentWord ?? _lastKnownWord;

  /// Current UTF-16 offset within the normalized TTS buffer (tracks continuously
  /// in RAM even during headless background playback).
  int? get currentNormalizedOffset => currentWordStart;

  /// Exact raw UTF-16 `[start, end)` range in the owning book's current section.
  ({int start, int end})? get currentBookRange {
    final start = currentWordStart;
    final end = currentWordEnd;
    if (start == null || end == null) return null;
    final ctx = _playbackContext;
    if (ctx != null && ctx.bookId == _ownerBookId) {
      return ctx.resolveRawRange(start, end);
    }
    return (start: start, end: end);
  }

  /// Exact raw UTF-16 offset in the owning book's current section (falls back
  /// to `rawBaseOffset` if speech has started before the first word callback).
  int? get currentBookOffset {
    final range = currentBookRange;
    if (range != null) return range.start;
    final ctx = _playbackContext;
    if (ctx != null && ctx.bookId == _ownerBookId && isActive) {
      return ctx.rawBaseOffset;
    }
    return currentWordStart;
  }

  TtsService _ensureEngine(double initialRate) {
    final existing = _engine;
    if (existing != null) return existing;
    final created = _serviceFactory(initialRate);
    _engine = created;
    _attachEngine(created);
    return created;
  }

  void _attachEngine(TtsService engine) {
    engine.addListener(_onEngineUpdated);
    engine.setOnFinished(_onEngineFinished);
  }

  void _notifyIfCoordinatorStateChanged({bool force = false}) {
    if (_disposed) return;
    final currentState = state;
    final currentHeadless = isHeadless;
    final changed = force ||
        currentState != _lastNotifiedState ||
        _ownerBookId != _lastNotifiedOwnerBookId ||
        _ownerBookTitle != _lastNotifiedOwnerTitle ||
        currentHeadless != _lastNotifiedHeadless ||
        _isDucked != _lastNotifiedDucked;
    if (!changed) return;

    _lastNotifiedState = currentState;
    _lastNotifiedOwnerBookId = _ownerBookId;
    _lastNotifiedOwnerTitle = _ownerBookTitle;
    _lastNotifiedHeadless = currentHeadless;
    _lastNotifiedDucked = _isDucked;
    notifyListeners();
  }

  void _clearLastKnownWord() {
    _lastKnownWordStart = null;
    _lastKnownWordEnd = null;
    _lastKnownWord = null;
  }

  Future<void> _restoreVolumeIfDucked() async {
    if (!_isDucked) return;
    _isDucked = false;
    await _engine?.setVolume(normalVolume);
  }

  void _onEngineUpdated() {
    if (_disposed) return;
    final engine = _engine;
    if (engine == null) return;

    // Track exact UTF-16 offsets in RAM even when headless (_activeLease == null)
    // so switching back to the speaking book restores immediately.
    if (engine.currentWordStart != null && engine.currentWordEnd != null) {
      _lastKnownWordStart = engine.currentWordStart;
      _lastKnownWordEnd = engine.currentWordEnd;
      _lastKnownWord = engine.currentWord;
    }

    final lease = _activeLease;
    if (lease != null && !lease._disposed) {
      lease._notifyEngineChanged();
    }

    if (engine.state == TtsState.stopped) {
      _pausedByTransientFocusLoss = false;
      if (_isDucked) {
        _isDucked = false;
        unawaited(engine.setVolume(normalVolume));
      }
      if (_activeLease == null) {
        _ownerBookId = null;
        _ownerBookTitle = null;
        _playbackContext = null;
        _clearLastKnownWord();
      }
    }

    // Do NOT broadcast per-word ticks to coordinator listeners (BubbleSessionController /
    // BubbleCanvasRoot); only notify on coordinator-level state/owner/headless/duck changes.
    _notifyIfCoordinatorStateChanged();
  }

  void _onEngineFinished() {
    if (_disposed) return;
    final lease = _activeLease;
    if (lease != null && !lease._disposed) {
      lease._invokeOnFinished();
    } else if (_engine == null || _engine!.state == TtsState.stopped) {
      // Headless background playback finished all chunks cleanly.
      _ownerBookId = null;
      _ownerBookTitle = null;
      _playbackContext = null;
      _pausedByTransientFocusLoss = false;
      _clearLastKnownWord();
      if (_isDucked) {
        _isDucked = false;
        unawaited(_engine?.setVolume(normalVolume));
      }
    }
    _notifyIfCoordinatorStateChanged();
  }

  /// Acquires a scoped [TtsBookLease] for a reader instance.
  ///
  /// Does not interrupt another book that is currently speaking in the
  /// background; audio ownership transfers only when the new lease starts
  /// playback (`speak()`). If [bookId] is already the active owner (for
  /// example, returning to a book speaking headlessly in the background), the
  /// new lease reattaches seamlessly at its exact UTF-16 offset.
  TtsBookLease acquireLease({
    required String bookId,
    String? bookTitle,
    double initialRate = 0.8,
    bool stopOnDispose = true,
  }) {
    final lease = TtsBookLease._(
      coordinator: this,
      bookId: bookId,
      bookTitle: bookTitle,
      initialRate: initialRate,
      stopOnDispose: stopOnDispose,
    );

    if (_ownerBookId == bookId) {
      final previous = _activeLease;
      _activeLease = lease;
      if (bookTitle != null && bookTitle.isNotEmpty) {
        _ownerBookTitle = bookTitle;
      }
      if (previous != null && previous != lease && !previous._disposed) {
        previous._notifyOwnershipChanged();
      }
      _notifyIfCoordinatorStateChanged();
    }

    return lease;
  }

  void _updatePlaybackContextForLease(
    TtsBookLease lease,
    TtsPlaybackContext context,
  ) {
    if (_disposed || lease._disposed) return;
    if (context.bookId != lease.bookId) return;
    if (_ownerBookId == null || _ownerBookId == lease.bookId || _activeLease == lease) {
      _playbackContext = context;
    }
  }

  Future<void> _speakForLease(TtsBookLease lease, String text) async {
    if (_disposed || lease._disposed) return;
    final engine = _ensureEngine(lease._cachedRate);

    final previousLease = _activeLease;
    final previousBookId = _ownerBookId;
    final ownershipChanged =
        previousBookId != lease.bookId || previousLease != lease;

    _ownerBookId = lease.bookId;
    _ownerBookTitle = lease.bookTitle;
    _activeLease = lease;
    _pausedByTransientFocusLoss = false;
    _clearLastKnownWord();
    if (_playbackContext != null && _playbackContext!.bookId != lease.bookId) {
      _playbackContext = null;
    }

    await _restoreVolumeIfDucked();

    if (ownershipChanged &&
        previousLease != null &&
        previousLease != lease &&
        !previousLease._disposed) {
      previousLease._notifyOwnershipChanged();
    }

    if ((engine.rate - lease._cachedRate).abs() > 0.001) {
      await engine.setRate(lease._cachedRate, immediateRestart: false);
    }

    _notifyIfCoordinatorStateChanged();
    await engine.speak(text);
    _notifyIfCoordinatorStateChanged();
  }

  Future<void> _stopForLease(TtsBookLease lease) async {
    if (_disposed) return;
    if (!_isLeaseOwner(lease)) return;
    final engine = _engine;
    _pausedByTransientFocusLoss = false;
    await _restoreVolumeIfDucked();
    if (engine != null) {
      await engine.stop();
    }
    if (_activeLease == lease) {
      _ownerBookId = null;
      _ownerBookTitle = null;
      _activeLease = null;
      _playbackContext = null;
      _clearLastKnownWord();
    }
    _notifyIfCoordinatorStateChanged();
  }

  Future<void> _pauseForLease(TtsBookLease lease) async {
    if (_disposed) return;
    if (!_isLeaseOwner(lease)) return;
    _pausedByTransientFocusLoss = false;
    await _engine?.pause();
    _notifyIfCoordinatorStateChanged();
  }

  Future<void> _resumeForLease(TtsBookLease lease) async {
    if (_disposed) return;
    if (!_isLeaseOwner(lease)) return;
    _pausedByTransientFocusLoss = false;
    await _restoreVolumeIfDucked();
    await _engine?.resume();
    _notifyIfCoordinatorStateChanged();
  }

  Future<void> _setRateForLease(
    TtsBookLease lease,
    double rate, {
    bool immediateRestart = true,
  }) async {
    lease._cachedRate = rate.clamp(0.25, 4.0);
    if (_disposed) return;
    final engine = _engine;
    if (engine == null) {
      lease._notifyEngineChanged();
      return;
    }
    if (_isLeaseOwner(lease) || engine.state == TtsState.stopped) {
      await engine.setRate(lease._cachedRate, immediateRestart: immediateRestart);
    } else {
      lease._notifyEngineChanged();
    }
  }

  Future<void> _setVolumeForLease(TtsBookLease lease, double volume) async {
    if (_disposed) return;
    final engine = _engine;
    if (engine == null) return;
    if (_isLeaseOwner(lease)) {
      _isDucked = false;
      await engine.setVolume(volume);
      _notifyIfCoordinatorStateChanged();
    }
  }

  void _releaseLease(TtsBookLease lease) {
    final wasActive = _activeLease == lease;
    if (!wasActive) return;

    if (lease.stopOnDispose) {
      _ownerBookId = null;
      _ownerBookTitle = null;
      _activeLease = null;
      _playbackContext = null;
      _pausedByTransientFocusLoss = false;
      _clearLastKnownWord();
      final engine = _engine;
      if (_isDucked) {
        _isDucked = false;
        unawaited(engine?.setVolume(normalVolume));
      }
      if (engine != null && engine.state != TtsState.stopped) {
        unawaited(engine.stop());
      }
      _notifyIfCoordinatorStateChanged();
    } else {
      // Detach UI lease while keeping headless background playback running.
      _activeLease = null;
      if (_engine?.state == TtsState.stopped) {
        _ownerBookId = null;
        _ownerBookTitle = null;
        _playbackContext = null;
        _clearLastKnownWord();
      }
      _notifyIfCoordinatorStateChanged();
    }
  }

  bool _isLeaseOwner(TtsBookLease lease) {
    return _ownerBookId == lease.bookId && _activeLease == lease;
  }

  /// Detaches the active UI lease for [bookId] while keeping TTS playback
  /// running headlessly (used when minimizing a full-screen reader into a
  /// floating bubble or promoting a bubble book to full screen so disposing
  /// the outgoing reader does not stop audio).
  void detachLeaseForBackground(String bookId) {
    if (_disposed || _ownerBookId != bookId) return;
    if (_engine == null || _engine!.state == TtsState.stopped) return;
    _activeLease = null;
    _notifyIfCoordinatorStateChanged();
  }

  /// Stops playback only if [bookId] currently owns the audio lease.
  Future<void> stopBook(String bookId) async {
    if (_disposed || _ownerBookId != bookId) return;
    await stopAll();
  }

  /// Toggles play/pause for the active TTS session (e.g. from notification controls).
  Future<void> togglePlayPause() async {
    if (_disposed) return;
    final engine = _engine;
    if (engine == null || _ownerBookId == null) return;
    if (engine.state == TtsState.playing) {
      _pausedByTransientFocusLoss = false;
      await engine.pause();
    } else if (engine.state == TtsState.paused && engine.canResume) {
      _pausedByTransientFocusLoss = false;
      await _restoreVolumeIfDucked();
      await engine.resume();
    }
    _notifyIfCoordinatorStateChanged();
  }

  /// Handles Android audio focus lifecycle events forwarded from native Kotlin
  /// (`TtsAudioFocusManager` -> `BubbleChannel` -> `BubblePlatformService`).
  Future<void> handleAudioFocusEvent(String event) async {
    if (_disposed) return;
    final engine = _engine;
    if (engine == null || _ownerBookId == null) return;
    switch (event) {
      case 'loss':
        _pausedByTransientFocusLoss = false;
        await _restoreVolumeIfDucked();
        if (engine.state == TtsState.playing) {
          await engine.pause();
        }
        break;
      case 'lossTransient':
        if (engine.state == TtsState.playing) {
          _pausedByTransientFocusLoss = true;
          await engine.pause();
        }
        break;
      case 'duck':
        if (engine.state == TtsState.playing && !_isDucked) {
          _isDucked = true;
          await engine.setVolume(duckedVolume);
        }
        break;
      case 'gain':
        await _restoreVolumeIfDucked();
        if (_pausedByTransientFocusLoss &&
            engine.state == TtsState.paused &&
            engine.canResume) {
          _pausedByTransientFocusLoss = false;
          await engine.resume();
        }
        break;
    }
    _notifyIfCoordinatorStateChanged();
  }

  /// Stops any active TTS playback and clears lease ownership.
  Future<void> stopAll() async {
    if (_disposed) return;
    final previousLease = _activeLease;
    _ownerBookId = null;
    _ownerBookTitle = null;
    _activeLease = null;
    _playbackContext = null;
    _pausedByTransientFocusLoss = false;
    _clearLastKnownWord();
    final engine = _engine;
    if (_isDucked) {
      _isDucked = false;
      await engine?.setVolume(normalVolume);
    }
    if (engine != null) {
      await engine.stop();
    }
    if (previousLease != null && !previousLease._disposed) {
      previousLease._notifyOwnershipChanged();
    }
    _notifyIfCoordinatorStateChanged();
  }

  @override
  void dispose() {
    _disposed = true;
    _activeLease = null;
    _ownerBookId = null;
    _ownerBookTitle = null;
    _playbackContext = null;
    _clearLastKnownWord();
    final engine = _engine;
    _engine = null;
    if (engine != null) {
      engine.removeListener(_onEngineUpdated);
      engine.setOnFinished(null);
      engine.dispose();
    }
    super.dispose();
  }
}

/// Scoped [TtsService] proxy bound to a single book reader instance.
class TtsBookLease extends ChangeNotifier implements TtsService {
  final TtsCoordinator _coordinator;
  final String bookId;
  final String? bookTitle;
  final bool stopOnDispose;

  double _cachedRate;
  VoidCallback? _onFinished;
  bool _disposed = false;

  TtsBookLease._({
    required TtsCoordinator coordinator,
    required this.bookId,
    this.bookTitle,
    required double initialRate,
    required this.stopOnDispose,
  })  : _coordinator = coordinator,
        _cachedRate = initialRate.clamp(0.25, 4.0);

  bool get isOwner => !_disposed && _coordinator._isLeaseOwner(this);

  TtsService? get _ownedEngine => isOwner ? _coordinator._engine : null;

  /// Returns the persisted [TtsPlaybackContext] if this lease owns active playback.
  TtsPlaybackContext? get playbackContext {
    if (!isOwner) return null;
    final ctx = _coordinator._playbackContext;
    return (ctx != null && ctx.bookId == bookId) ? ctx : null;
  }

  /// Exact raw UTF-16 `[start, end)` range for this book when reattaching.
  ({int start, int end})? get currentBookRange =>
      isOwner ? _coordinator.currentBookRange : null;

  /// Exact raw UTF-16 offset for this book when reattaching.
  int? get currentBookOffset => isOwner ? _coordinator.currentBookOffset : null;

  /// Publishes chapter/page and normalization offset metadata so returning to
  /// this book after headless background playback restores exact highlights.
  void updatePlaybackContext({
    int sectionIndex = 0,
    int rawBaseOffset = 0,
    NormalizedTextMap? normalizationMap,
  }) {
    _coordinator._updatePlaybackContextForLease(
      this,
      TtsPlaybackContext(
        bookId: bookId,
        sectionIndex: sectionIndex,
        rawBaseOffset: rawBaseOffset,
        normalizationMap: normalizationMap,
      ),
    );
  }

  @override
  TtsState get state => _ownedEngine?.state ?? TtsState.stopped;

  @override
  int? get currentWordStart =>
      isOwner ? (_ownedEngine?.currentWordStart ?? _coordinator._lastKnownWordStart) : null;

  @override
  int? get currentWordEnd =>
      isOwner ? (_ownedEngine?.currentWordEnd ?? _coordinator._lastKnownWordEnd) : null;

  @override
  String? get currentWord =>
      isOwner ? (_ownedEngine?.currentWord ?? _coordinator._lastKnownWord) : null;

  @override
  String get fullText => _ownedEngine?.fullText ?? '';

  @override
  bool get canResume => _ownedEngine?.canResume ?? false;

  @override
  double get rate => _ownedEngine?.rate ?? _cachedRate;

  @override
  double get volume => _ownedEngine?.volume ?? TtsCoordinator.normalVolume;

  @override
  void setOnFinished(VoidCallback? callback) {
    _onFinished = callback;
  }

  @override
  Future<void> setRate(double rate, {bool immediateRestart = true}) {
    return _coordinator._setRateForLease(
      this,
      rate,
      immediateRestart: immediateRestart,
    );
  }

  @override
  Future<void> setVolume(double volume) {
    return _coordinator._setVolumeForLease(this, volume);
  }

  @override
  Future<void> speak(String text) {
    return _coordinator._speakForLease(this, text);
  }

  @override
  Future<void> stop() {
    return _coordinator._stopForLease(this);
  }

  @override
  Future<void> pause() {
    return _coordinator._pauseForLease(this);
  }

  @override
  Future<void> resume() {
    return _coordinator._resumeForLease(this);
  }

  void _notifyEngineChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _notifyOwnershipChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _invokeOnFinished() {
    if (_disposed) return;
    _onFinished?.call();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _onFinished = null;
    _coordinator._releaseLease(this);
    super.dispose();
  }
}
