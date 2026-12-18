import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:ferrous/core/utils/normalized_text_map.dart';
import 'package:ferrous/features/reader/html_tts_highlight_helper.dart';
import 'tts_html_highlight_session.dart';

class HtmlTtsController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;
  final TtsService _ttsService;
  final ScrollController scrollController;
  final String Function() getPlainText;
  final bool stopTtsOnDispose;

  HtmlTtsController({
    required this.book,
    required this.repository,
    required TtsService ttsService,
    required this.scrollController,
    required this.getPlainText,
    this.stopTtsOnDispose = true,
  }) : _ttsService = ttsService {
    _ttsService.setOnFinished(_handleTtsFinished);
    _ttsService.addListener(_handleTtsProgress);

    _lastTtsSentenceStart = book.lastTtsSentenceStart;
    _lastTtsSentenceEnd = book.lastTtsSentenceEnd;
    _reattachIfActiveLease();
  }

  void _reattachIfActiveLease() {
    final service = _ttsService;
    if (service is! TtsBookLease || !service.isOwner || service.state == TtsState.stopped) {
      return;
    }
    final ctx = service.playbackContext;
    if (ctx != null) {
      _ttsRawBaseOffset = ctx.rawBaseOffset;
      _ttsNormalizationMap = ctx.normalizationMap;
    }
    _showTtsControls = true;
    final range = service.currentBookRange;
    if (range != null) {
      _lastTtsSentenceStart = range.start;
      _lastTtsSentenceEnd = range.end;
      _setHighlightRange(range.start, range.end);
    }
  }

  void _publishPlaybackContext() {
    final service = _ttsService;
    if (service is TtsBookLease) {
      service.updatePlaybackContext(
        sectionIndex: 0,
        rawBaseOffset: _ttsRawBaseOffset,
        normalizationMap: _ttsNormalizationMap,
      );
    }
  }

  static const Duration _progressSaveInterval = Duration(seconds: 3);

  bool _disposed = false;
  bool _showTtsControls = false;
  bool _isStartingSpeech = false;
  bool _ttsContinuous = true;
  bool _ttsFollowMode = true;
  bool _tapToStartEnabled = true;

  int _ttsRawBaseOffset = 0;
  NormalizedTextMap? _ttsNormalizationMap;
  final GlobalKey _ttsHighlightKey = GlobalKey();
  bool highlightKeyAssigned = false;

  final TtsHtmlHighlightSession _highlightSession = TtsHtmlHighlightSession();
  final ValueNotifier<TtsHighlightRange?> highlightNotifier =
      ValueNotifier<TtsHighlightRange?>(null);

  int? _lastHighlightStart;
  int? _lastHighlightEnd;
  int? _lastEnsuredStart;
  int? _lastEnsuredEnd;

  Timer? _progressSaveTimer;
  Timer? _ensureVisibleRetryTimer;
  bool _hasUnsavedTtsProgress = false;

  late int _lastTtsSentenceStart;
  late int _lastTtsSentenceEnd;

  TtsService get ttsService => _ttsService;
  bool get showTtsControls => _showTtsControls;
  bool get ttsContinuous => _ttsContinuous;
  bool get ttsFollowMode => _ttsFollowMode;
  bool get tapToStartEnabled => _tapToStartEnabled;
  GlobalKey get ttsHighlightKey => _ttsHighlightKey;
  int? get lastHighlightStart => _lastHighlightStart;
  int? get lastHighlightEnd => _lastHighlightEnd;
  int? get lastMatchedDomOffset => _highlightSession.lastMatchedDomOffset;

  void resetDomCursor() {
    _highlightSession.resetCursor();
  }

  void _setHighlightRange(int? start, int? end) {
    _lastHighlightStart = start;
    _lastHighlightEnd = end;
    _highlightSession.invalidateCache();
    highlightNotifier.value = (start != null && end != null)
        ? TtsHighlightRange(chapterIndex: 0, start: start, end: end)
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

    unawaited(repository.updateReadingProgress(
      book.id,
      lastTtsSentenceStart: _lastTtsSentenceStart,
      lastTtsSentenceEnd: _lastTtsSentenceEnd,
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

  void setTtsControlsVisible(bool visible) {
    if (_showTtsControls == visible) return;
    _showTtsControls = visible;
    notifyListeners();
  }

  Future<void> toggleTts() async {
    final next = !_showTtsControls;
    _showTtsControls = next;
    notifyListeners();

    if (!next) {
      saveCurrentTtsSentence();
      _isStartingSpeech = false;
      _highlightSession.clear();
      _setHighlightRange(null, null);
      unawaited(_ttsService.stop());
      return;
    }
  }

  void _handleTtsFinished() {
    flushPendingTtsProgress();
    closeTtsControls();
  }

  void _handleTtsProgress() {
    if (_disposed) return;

    if (_ttsService.state == TtsState.stopped) {
      if (_isStartingSpeech) return;
      flushPendingTtsProgress();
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

    _lastTtsSentenceStart = highlightStart;
    _lastTtsSentenceEnd = highlightEnd;
    _hasUnsavedTtsProgress = true;
    _scheduleProgressSave();

    _setHighlightRange(highlightStart, highlightEnd);
  }

  String buildTtsHighlightedHtml(
    String html, {
    TtsHighlightMode highlightMode = TtsHighlightMode.word,
    int sliceStartOffset = 0,
  }) {
    final highlightStart = _lastHighlightStart;
    final highlightEnd = _lastHighlightEnd;
    if (highlightStart == null || highlightEnd == null) return html;

    final localStart = (highlightStart - sliceStartOffset).clamp(0, highlightEnd);
    final localEnd = (highlightEnd - sliceStartOffset).clamp(localStart, highlightEnd);

    return _highlightSession.buildHighlightedHtml(
      html: html,
      chapterIndex: 0,
      chapterText: getPlainText(),
      highlightStart: localStart,
      highlightEnd: localEnd,
      chapterRawStart: highlightStart,
      chapterRawEnd: highlightEnd,
      sliceStartOffset: sliceStartOffset,
      ttsServiceWord: _ttsService.currentWord,
      highlightMode: highlightMode,
    );
  }

  String resolveTtsText() {
    final rawText = getPlainText();
    if (rawText.trim().isEmpty) return '';

    if (_lastTtsSentenceStart >= 0 &&
        _lastTtsSentenceEnd > _lastTtsSentenceStart) {
      final start = _lastTtsSentenceStart.clamp(0, rawText.length);
      _ttsRawBaseOffset = start;

      final textToSpeak = rawText.substring(start);
      _ttsNormalizationMap = buildNormalizedTextMap(textToSpeak);
      return _ttsNormalizationMap!.normalized;
    }

    return _ttsTextFromScrollPosition();
  }

  String _ttsTextFromScrollPosition() {
    final rawText = getPlainText();
    if (rawText.trim().isEmpty) return '';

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
        _hasUnsavedTtsProgress = true;
      }
    }

    if (!_hasUnsavedTtsProgress) return;
    _hasUnsavedTtsProgress = false;

    unawaited(repository.updateReadingProgress(
      book.id,
      lastTtsSentenceStart: _lastTtsSentenceStart,
      lastTtsSentenceEnd: _lastTtsSentenceEnd,
    ));
  }

  Future<void> startPlayback() async {
    _highlightSession.clear();
    final text = resolveTtsText();
    if (text.trim().isEmpty) return;

    final plainText = getPlainText();
    final wordEnd = HtmlTtsHighlightHelper.findWordEnd(plainText, _ttsRawBaseOffset);
    final initEnd = wordEnd > _ttsRawBaseOffset ? wordEnd : _ttsRawBaseOffset + 1;

    _isStartingSpeech = true;
    _showTtsControls = true;
    _setHighlightRange(_ttsRawBaseOffset, initEnd);
    _publishPlaybackContext();
    notifyListeners();

    await _ttsService.speak(text);
  }

  void closeTtsControls() {
    saveCurrentTtsSentence();
    _isStartingSpeech = false;
    _showTtsControls = false;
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
    if (stopTtsOnDispose) {
      unawaited(_ttsService.stop());
    }
    highlightNotifier.dispose();
    super.dispose();
  }
}
