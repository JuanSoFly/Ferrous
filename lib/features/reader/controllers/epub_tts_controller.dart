import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:ferrous/core/utils/normalized_text_map.dart';
import 'package:ferrous/core/utils/text_offset_resolver.dart';
import 'package:ferrous/features/reader/html_tts_highlight_helper.dart';
import 'epub_chapter_controller.dart';
import 'reader_mode_controller.dart';
import 'tts_html_highlight_session.dart';

class EpubTtsController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;
  final TtsService _ttsService;
  final EpubChapterController chapterController;
  final bool stopTtsOnDispose;

  EpubTtsController({
    required this.book,
    required this.repository,
    required TtsService ttsService,
    required this.chapterController,
    this.stopTtsOnDispose = true,
  }) : _ttsService = ttsService {
    _ttsService.setOnFinished(_handleTtsFinished);
    _ttsService.addListener(_handleTtsProgress);

    _lastTtsSentenceStart = book.lastTtsSentenceStart;
    _lastTtsSentenceEnd = book.lastTtsSentenceEnd;
    _lastTtsSection = book.lastTtsSection;
    _reattachIfActiveLease();
  }

  void _reattachIfActiveLease() {
    final service = _ttsService;
    if (service is! TtsBookLease || !service.isOwner || service.state == TtsState.stopped) {
      return;
    }
    final ctx = service.playbackContext;
    if (ctx != null) {
      _speakingChapterIndex = ctx.sectionIndex;
      _ttsRawBaseOffset = ctx.rawBaseOffset;
      _ttsNormalizationMap = ctx.normalizationMap;
      _lastTtsSection = ctx.sectionIndex;
    }
    _showTtsControls = true;
    final range = service.currentBookRange;
    if (range != null) {
      _lastTtsSentenceStart = range.start;
      _lastTtsSentenceEnd = range.end;
      _setHighlightRange(range.start, range.end, chapterIndex: _speakingChapterIndex);
    }
  }

  void _publishPlaybackContext() {
    final service = _ttsService;
    if (service is TtsBookLease) {
      service.updatePlaybackContext(
        sectionIndex: _speakingChapterIndex ?? chapterController.currentChapterIndex,
        rawBaseOffset: _ttsRawBaseOffset,
        normalizationMap: _ttsNormalizationMap,
      );
    }
  }

  static const Duration _progressSaveInterval = Duration(seconds: 3);

  bool _disposed = false;
  bool _showTtsControls = false;
  bool _ttsContinuous = true;
  bool _ttsFollowMode = true;
  bool _tapToStartEnabled = true;

  int _ttsAdvanceRequestId = 0;
  bool _isStartingSpeech = false;
  // Raw text offset where TTS text starts in currentPlainText
  int _ttsRawBaseOffset = 0;
  // Map to convert TTS normalized UTF-16 positions back to raw text positions
  NormalizedTextMap? _ttsNormalizationMap;
  final GlobalKey _ttsHighlightKey = GlobalKey();
  bool highlightKeyAssigned = false;

  final TtsHtmlHighlightSession _highlightSession = TtsHtmlHighlightSession();
  final ValueNotifier<TtsHighlightRange?> highlightNotifier =
      ValueNotifier<TtsHighlightRange?>(null);

  int? _speakingChapterIndex;
  int? _lastHighlightStart;
  int? _lastHighlightEnd;
  int? _lastEnsuredStart;
  int? _lastEnsuredEnd;

  Timer? _progressSaveTimer;
  Timer? _ensureVisibleRetryTimer;
  bool _hasUnsavedTtsProgress = false;

  late int _lastTtsSentenceStart;
  late int _lastTtsSentenceEnd;
  late int _lastTtsSection;

  // Getters
  TtsService get ttsService => _ttsService;
  bool get showTtsControls => _showTtsControls;
  bool get ttsContinuous => _ttsContinuous;
  bool get ttsFollowMode => _ttsFollowMode;
  bool get tapToStartEnabled => _tapToStartEnabled;
  GlobalKey get ttsHighlightKey => _ttsHighlightKey;
  int? get speakingChapterIndex => _speakingChapterIndex;
  int? get lastHighlightStart => _lastHighlightStart;
  int? get lastHighlightEnd => _lastHighlightEnd;
  int? get lastMatchedDomOffset => _highlightSession.lastMatchedDomOffset;

  void resetDomCursor() {
    _highlightSession.resetCursor();
  }

  void _setHighlightRange(int? start, int? end, {int? chapterIndex}) {
    _lastHighlightStart = start;
    _lastHighlightEnd = end;
    _highlightSession.invalidateCache();
    highlightNotifier.value = (start != null && end != null)
        ? TtsHighlightRange(
            chapterIndex: chapterIndex ?? _speakingChapterIndex,
            start: start,
            end: end,
          )
        : null;
  }

  void _scheduleProgressSave() {
    if (_progressSaveTimer != null || _disposed) return;
    _progressSaveTimer = Timer(_progressSaveInterval, () {
      _progressSaveTimer = null;
      flushPendingTtsProgress();
    });
  }

  void flushPendingTtsProgress() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = null;
    if (!_hasUnsavedTtsProgress) return;
    _hasUnsavedTtsProgress = false;

    final targetSection = _speakingChapterIndex ??
        (_lastTtsSection >= 0 ? _lastTtsSection : chapterController.currentChapterIndex);
    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: chapterController.currentChapterIndex,
      totalPages: chapterController.chapters?.length ?? 0,
      lastTtsSentenceStart: _lastTtsSentenceStart,
      lastTtsSentenceEnd: _lastTtsSentenceEnd,
      lastTtsSection: targetSection,
    ));
  }

  void setTtsContinuous(bool value) {
    _ttsContinuous = value;
    notifyListeners();
  }

  void setTtsFollowMode(bool value) {
    _ttsFollowMode = value;
    notifyListeners();
  }

  void setTapToStartEnabled(bool value) {
    _tapToStartEnabled = value;
    notifyListeners();
  }

  /// Set TTS controls visibility without stopping playback.
  /// Use this for hiding UI while TTS continues in background.
  void setTtsControlsVisible(bool visible) {
    if (_showTtsControls == visible) return;
    _showTtsControls = visible;
    notifyListeners();
  }

  Future<void> toggleTts({required ReaderModeController modeController}) async {
    final next = !_showTtsControls;
    _showTtsControls = next;
    notifyListeners();

    if (!next) {
      saveCurrentTtsSentence();
      _isStartingSpeech = false;
      _ttsAdvanceRequestId++;
      _speakingChapterIndex = null;
      _highlightSession.clear();
      _setHighlightRange(null, null);
      unawaited(_ttsService.stop());
      return;
    }

    // Jump to saved TTS position if available (only when starting from stopped)
    if (_ttsService.state == TtsState.stopped &&
        _lastTtsSentenceStart >= 0 &&
        _lastTtsSection >= 0 &&
        _lastTtsSection != chapterController.currentChapterIndex) {
      await chapterController.loadChapter(_lastTtsSection, userInitiated: false);
    }
  }

  void _handleTtsFinished() {
    flushPendingTtsProgress();
    if (!_ttsContinuous) return;
    unawaited(advanceToNextReadableChapterAndSpeak());
  }

  void _handleTtsProgress() {
    if (_disposed) return;

    if (_ttsService.state == TtsState.stopped) {
      // Ignore transient stop events while a new speech session is initializing
      if (_isStartingSpeech) return;
      flushPendingTtsProgress();
      _speakingChapterIndex = null;
      _highlightSession.clear();
      _setHighlightRange(null, null);
      notifyListeners();
      return;
    }

    if (_ttsService.state == TtsState.paused) {
      flushPendingTtsProgress();
      return;
    }

    if (_ttsService.state == TtsState.playing) {
      _isStartingSpeech = false;
    }

    if (_ttsService.state != TtsState.playing) {
      return;
    }

    final wordStart = _ttsService.currentWordStart;
    final wordEnd = _ttsService.currentWordEnd;
    if (wordStart == null || wordEnd == null) return;
    _isStartingSpeech = false;

    // Convert TTS normalized UTF-16 positions to raw text positions for highlighting
    final map = _ttsNormalizationMap;
    if (map == null || map.normalizedToRaw.isEmpty) return;

    final maxIdx = map.normalizedToRaw.length;
    final clampedStart = wordStart.clamp(0, maxIdx - 1);
    final clampedEnd = wordEnd.clamp(0, maxIdx);
    if (clampedEnd <= clampedStart) return;

    final rawWordStart = map.normalizedToRaw[clampedStart];
    final rawWordEnd = clampedEnd < map.normalizedToRaw.length
        ? map.normalizedToRaw[clampedEnd]
        : map.normalizedToRaw[clampedEnd - 1] + 1;

    final highlightStart = _ttsRawBaseOffset + rawWordStart;
    final highlightEnd = _ttsRawBaseOffset + rawWordEnd;

    if (highlightStart == _lastHighlightStart && highlightEnd == _lastHighlightEnd) {
      return;
    }

    // Update in-memory progress immediately and throttle Hive disk writes to every 3 seconds
    final savedSection = _speakingChapterIndex ?? chapterController.currentChapterIndex;
    _lastTtsSentenceStart = highlightStart;
    _lastTtsSentenceEnd = highlightEnd;
    _lastTtsSection = savedSection;
    _hasUnsavedTtsProgress = true;
    _scheduleProgressSave();

    // Notify only highlight listeners (viewers/paged auto-turn), avoiding chrome/HUD rebuilds
    _setHighlightRange(highlightStart, highlightEnd, chapterIndex: savedSection);
  }

  Future<void> advanceToNextReadableChapterAndSpeak() async {
    flushPendingTtsProgress();
    if (chapterController.chapters == null) return;

    final startIndex = (_speakingChapterIndex ?? chapterController.currentChapterIndex) + 1;
    if (startIndex >= chapterController.chapters!.length) return;

    final requestId = ++_ttsAdvanceRequestId;

    for (var index = startIndex; index < chapterController.chapters!.length; index++) {
      await chapterController.loadChapter(index, userInitiated: false);
      if (requestId != _ttsAdvanceRequestId || _disposed) return;

      final rawText = chapterController.currentPlainText;
      if (rawText.trim().isEmpty) continue;

      _speakingChapterIndex = index;
      _ttsRawBaseOffset = 0;
      _highlightSession.clear();
      _ttsNormalizationMap = buildNormalizedTextMap(rawText);
      _publishPlaybackContext();

      await _ttsService.speak(_ttsNormalizationMap!.normalized);
      return;
    }
  }

  String buildTtsHighlightedHtml(
    String html, {
    int? overrideStart,
    int? overrideEnd,
    int? chapterRawStart,
    int? chapterRawEnd,
    TtsHighlightMode highlightMode = TtsHighlightMode.word,
  }) {
    final highlightStart = overrideStart ?? _lastHighlightStart;
    final highlightEnd = overrideEnd ?? _lastHighlightEnd;
    if (highlightStart == null || highlightEnd == null) return html;

    final effectiveChapter = _speakingChapterIndex ?? chapterController.currentChapterIndex;
    final chapterText =
        (effectiveChapter >= 0 && effectiveChapter < chapterController.allChapterPlainTexts.length)
            ? chapterController.allChapterPlainTexts[effectiveChapter]
            : chapterController.currentPlainText;

    final rawWordStart = chapterRawStart ?? _lastHighlightStart ?? highlightStart;
    final rawWordEnd = chapterRawEnd ?? _lastHighlightEnd ?? highlightEnd;

    final sliceStartOffset = (chapterRawStart != null && overrideStart != null)
        ? (chapterRawStart - overrideStart)
        : 0;

    return _highlightSession.buildHighlightedHtml(
      html: html,
      chapterIndex: effectiveChapter,
      chapterText: chapterText,
      highlightStart: highlightStart,
      highlightEnd: highlightEnd,
      chapterRawStart: rawWordStart,
      chapterRawEnd: rawWordEnd,
      sliceStartOffset: sliceStartOffset,
      ttsServiceWord: _ttsService.currentWord,
      highlightMode: highlightMode,
    );
  }

  String resolveTtsText({required ReaderModeController modeController}) {
    final rawText = chapterController.currentPlainText;
    if (rawText.trim().isEmpty) return '';

    // Check if we have a saved position in raw text space
    if (_lastTtsSentenceStart >= 0 &&
        _lastTtsSentenceEnd > _lastTtsSentenceStart &&
        _lastTtsSection == chapterController.currentChapterIndex) {
      final start = _lastTtsSentenceStart.clamp(0, rawText.length);
      _ttsRawBaseOffset = start;

      final textToSpeak = rawText.substring(start);
      _ttsNormalizationMap = buildNormalizedTextMap(textToSpeak);
      return _ttsNormalizationMap!.normalized;
    }

    return _ttsTextFromScrollPosition(modeController: modeController);
  }

  String _ttsTextFromScrollPosition({required ReaderModeController modeController}) {
    final rawText = chapterController.currentPlainText;
    if (rawText.trim().isEmpty) return '';

    if (modeController.isPagedMode) {
      final rawStart = chapterController.activePageStartCharOffset >= 0
          ? chapterController.activePageStartCharOffset
          : (chapterController.lastReadingSentenceStart >= 0
              ? chapterController.lastReadingSentenceStart
              : 0);
      final start = rawStart.clamp(0, rawText.length);
      _ttsRawBaseOffset = start;
      final textToSpeak = rawText.substring(start);
      _ttsNormalizationMap = buildNormalizedTextMap(textToSpeak);
      return _ttsNormalizationMap!.normalized;
    }

    final scrollController = chapterController.scrollController;
    if (!scrollController.hasClients) {
      _ttsRawBaseOffset = 0;
      _ttsNormalizationMap = buildNormalizedTextMap(rawText);
      return _ttsNormalizationMap!.normalized;
    }

    final maxExtent = scrollController.position.maxScrollExtent;
    final offset = scrollController.offset.clamp(0.0, maxExtent);
    final fraction = maxExtent <= 0 ? 0.0 : (offset / maxExtent);
    final maxIndex = rawText.length - 1;
    final approxIndex = maxIndex <= 0 ? 0 : (fraction * maxIndex).floor().clamp(0, maxIndex);

    final start = findSentenceStart(rawText, approxIndex);
    _ttsRawBaseOffset = start;

    final textToSpeak = rawText.substring(start);
    _ttsNormalizationMap = buildNormalizedTextMap(textToSpeak);
    return _ttsNormalizationMap!.normalized;
  }

  /// Result of detecting a word at a tap position.
  /// Used for the tap-to-start confirmation flow.
  TapDetectionResult? detectWordAtTap({
    TapUpDetails? details,
    Offset? position,
    required ReaderModeController modeController,
    required BuildContext context,
  }) {
    if (!_tapToStartEnabled) return null;
    if (chapterController.allChapterPlainTexts.isEmpty) return null;

    final tap = position ?? details?.globalPosition;
    if (tap == null) return null;

    final chapterIndex =
        _findChapterIndexAtTap(tap, modeController: modeController, context: context) ??
            chapterController.currentChapterIndex
                .clamp(0, chapterController.allChapterPlainTexts.length - 1);

    final chapterText = chapterController.allChapterPlainTexts[chapterIndex];
    if (chapterText.trim().isEmpty) return null;

    final hit = _hitTestTextAt(tap, context: context);
    if (hit == null || hit.rawText.trim().isEmpty) return null;

    final renderBox = context.findRenderObject() as RenderBox?;
    final localTap = (renderBox != null && renderBox.hasSize)
        ? renderBox.globalToLocal(tap)
        : tap;
    final viewportHeight = (renderBox != null && renderBox.hasSize)
        ? renderBox.size.height
        : MediaQuery.sizeOf(context).height;

    final bounds = chapterController.getReadingBoundsForTap(
      tapDy: localTap.dy,
      viewportHeight: viewportHeight,
      modeController: modeController,
      chapterLength: chapterText.length,
      tappedChapterIndex: chapterIndex,
    );

    final resolved = TextOffsetResolver.resolveExactOffset(
      chapterText: chapterText,
      rawParagraphFragment: hit.rawText,
      rawHitOffset: hit.rawOffset,
      windowStart: bounds.start,
      windowEnd: bounds.end,
      expectedOffset: bounds.expected,
      strictWindow: modeController.isPagedMode,
    );

    if (resolved != null) {
      return TapDetectionResult(
        word: resolved.word,
        chapterIndex: chapterIndex,
        offset: resolved.offset,
        tapPosition: localTap,
      );
    }
    return null;
  }

  int _findWordEnd(String text, int start) {
    return HtmlTtsHighlightHelper.findWordEnd(text, start);
  }

  /// Speak from a confirmed location (called after user confirms tap selection).
  Future<void> speakFromLocation({
    required int chapterIndex,
    required int offset,
  }) async {
    _speakingChapterIndex = chapterIndex;
    _highlightSession.clear();
    if (chapterIndex != chapterController.currentChapterIndex) {
      await chapterController.loadChapter(chapterIndex, userInitiated: false);
    }

    final chapterText = chapterController.allChapterPlainTexts[chapterIndex];
    if (offset >= 0 && offset < chapterText.length) {
      final startText = chapterText.substring(offset);
      await _speakFromHere(startText, baseOffset: offset);
    }
  }

  /// Legacy method for backward compatibility - immediately starts TTS from tap.
  Future<void> startTtsFromTap(
    TapUpDetails details, {
    required ReaderModeController modeController,
    required BuildContext context,
  }) async {
    final result = detectWordAtTap(
      details: details,
      modeController: modeController,
      context: context,
    );
    if (result != null) {
      await speakFromLocation(chapterIndex: result.chapterIndex, offset: result.offset);
    } else {
      final text = resolveTtsText(modeController: modeController);
      await _speakFromHere(text);
    }
  }

  Future<void> startPlayback({required ReaderModeController modeController}) async {
    _speakingChapterIndex = chapterController.currentChapterIndex;
    _highlightSession.clear();
    final text = resolveTtsText(modeController: modeController);
    if (text.trim().isEmpty) return;

    final wordEnd = _findWordEnd(chapterController.currentPlainText, _ttsRawBaseOffset);
    final initEnd = wordEnd > _ttsRawBaseOffset ? wordEnd : _ttsRawBaseOffset + 1;

    _isStartingSpeech = true;
    _showTtsControls = true;
    _setHighlightRange(_ttsRawBaseOffset, initEnd, chapterIndex: _speakingChapterIndex);
    _publishPlaybackContext();
    notifyListeners();

    await _ttsService.speak(text);
  }

  Future<void> _speakFromHere(String startText, {int? baseOffset}) async {
    if (startText.trim().isEmpty) return;
    _speakingChapterIndex ??= chapterController.currentChapterIndex;
    _highlightSession.clear();

    final map = buildNormalizedTextMap(startText);
    if (map.normalized.isEmpty) return;

    if (baseOffset != null && baseOffset >= 0) {
      _ttsRawBaseOffset = baseOffset;
    } else {
      final fullRaw = chapterController.currentPlainText;
      final index = fullRaw.indexOf(startText);
      _ttsRawBaseOffset = index >= 0 ? index : 0;
    }

    _ttsNormalizationMap = map;
    _ttsAdvanceRequestId++;

    final wordEnd = _findWordEnd(chapterController.currentPlainText, _ttsRawBaseOffset);
    final initEnd = wordEnd > _ttsRawBaseOffset ? wordEnd : _ttsRawBaseOffset + 1;

    _isStartingSpeech = true;
    _showTtsControls = true;
    _setHighlightRange(_ttsRawBaseOffset, initEnd, chapterIndex: _speakingChapterIndex);
    _publishPlaybackContext();
    notifyListeners();

    await _ttsService.speak(map.normalized);
  }

  int? _findChapterIndexAtTap(
    Offset globalPosition, {
    required ReaderModeController modeController,
    required BuildContext context,
  }) {
    if (modeController.isPagedMode) return chapterController.currentChapterIndex;
    if (chapterController.chapterKeys.isEmpty) return null;

    for (var i = 0; i < chapterController.chapterKeys.length; i++) {
      final ctx = chapterController.chapterKeys[i].currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      final rect = topLeft & box.size;
      if (rect.contains(globalPosition)) return i;
    }
    return null;
  }

  ({String rawText, int rawOffset})? _hitTestTextAt(
    Offset globalPosition, {
    required BuildContext context,
  }) {
    final viewId = View.of(context).viewId;
    const offsets = [
      Offset.zero,
      Offset(0, -6),
      Offset(0, 6),
      Offset(-6, 0),
      Offset(6, 0),
      Offset(0, -12),
      Offset(0, 12),
    ];

    for (final delta in offsets) {
      final result = HitTestResult();
      WidgetsBinding.instance.hitTestInView(result, globalPosition + delta, viewId);

      for (final entry in result.path) {
        final target = entry.target;
        if (target is RenderParagraph) {
          final local = target.globalToLocal(globalPosition + delta);
          final position = target.getPositionForOffset(local);
          return (rawText: target.text.toPlainText(), rawOffset: position.offset);
        }
      }
    }
    return null;
  }

  void maybeEnsureHighlightVisible() {
    if (_disposed || !_ttsFollowMode) return;
    if (_lastHighlightStart == null || _lastHighlightEnd == null) return;
    if (_lastEnsuredStart == _lastHighlightStart && _lastEnsuredEnd == _lastHighlightEnd) return;

    _ensureVisibleRetryTimer?.cancel();
    final context = _ttsHighlightKey.currentContext;
    if (context == null) {
      _ensureVisibleRetryTimer = Timer(const Duration(milliseconds: 50), _retryEnsureVisible);
      return;
    }

    _performEnsureVisible(context);
  }

  void _retryEnsureVisible() {
    _ensureVisibleRetryTimer = null;
    if (_disposed || !_ttsFollowMode) return;
    final retryContext = _ttsHighlightKey.currentContext;
    if (retryContext == null) return;
    _performEnsureVisible(retryContext);
  }

  void _performEnsureVisible(BuildContext context) {
    _lastEnsuredStart = _lastHighlightStart;
    _lastEnsuredEnd = _lastHighlightEnd;
    TtsHtmlHighlightSession.ensureHighlightVisibleIfOutsideBand(context);
  }

  void saveCurrentTtsSentence() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = null;

    final targetSection = _speakingChapterIndex ??
        (_lastTtsSection >= 0 ? _lastTtsSection : chapterController.currentChapterIndex);
    final wordStart = _ttsService.currentWordStart;
    final wordEnd = _ttsService.currentWordEnd;
    final map = _ttsNormalizationMap;

    if (wordStart != null &&
        wordEnd != null &&
        map != null &&
        map.normalizedToRaw.isNotEmpty) {
      final maxIdx = map.normalizedToRaw.length;
      final clampedStart = wordStart.clamp(0, maxIdx - 1);
      final clampedEnd = wordEnd.clamp(0, maxIdx);
      if (clampedEnd > clampedStart) {
        final rawWordStart = map.normalizedToRaw[clampedStart];
        final rawWordEnd = map.normalizedToRaw[clampedEnd - 1] + 1;

        _lastTtsSentenceStart = _ttsRawBaseOffset + rawWordStart;
        _lastTtsSentenceEnd = _ttsRawBaseOffset + rawWordEnd;
        _lastTtsSection = targetSection;
        _hasUnsavedTtsProgress = true;
      }
    }

    if (!_hasUnsavedTtsProgress) return;
    _hasUnsavedTtsProgress = false;

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: chapterController.currentChapterIndex,
      totalPages: chapterController.chapters?.length ?? 0,
      lastTtsSentenceStart: _lastTtsSentenceStart,
      lastTtsSentenceEnd: _lastTtsSentenceEnd,
      lastTtsSection: _lastTtsSection >= 0 ? _lastTtsSection : targetSection,
    ));
  }

  void clearHighlight() {
    flushPendingTtsProgress();
    _speakingChapterIndex = null;
    _highlightSession.clear();
    _setHighlightRange(null, null);
    notifyListeners();
  }

  void closeTtsControls() {
    saveCurrentTtsSentence();
    _ttsAdvanceRequestId++;
    _isStartingSpeech = false;
    _showTtsControls = false;
    _speakingChapterIndex = null;
    _highlightSession.clear();
    _setHighlightRange(null, null);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _ensureVisibleRetryTimer?.cancel();
    flushPendingTtsProgress();
    _progressSaveTimer?.cancel();
    _ttsService.setOnFinished(null);
    _ttsService.removeListener(_handleTtsProgress);
    // CRITICAL: Stop TTS when leaving full-screen reader (skipped when detaching in bubble mode)
    if (stopTtsOnDispose) {
      unawaited(_ttsService.stop());
    }
    highlightNotifier.dispose();
    super.dispose();
  }
}

/// Result of tap detection for confirmation flow.
class TapDetectionResult {
  final String word;
  final int chapterIndex;
  final int offset;
  final Offset tapPosition;

  const TapDetectionResult({
    required this.word,
    required this.chapterIndex,
    required this.offset,
    required this.tapPosition,
  });
}
