import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:ferrous/core/utils/normalized_text_map.dart';
import 'package:ferrous/core/utils/performance.dart';
import 'package:ferrous/core/utils/sentence_utils.dart' as dart_sentences;
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/src/rust/api/tts_text.dart';

enum TtsState { stopped, playing, paused }

typedef TextHighlightPrecomputer = Future<TextHighlightData?> Function(String text);

/// Simplified word position for highlighting
class WordPosition {
  final int start;
  final int end;
  final String word;

  const WordPosition({
    required this.start,
    required this.end,
    required this.word,
  });
}

/// Optimized TTS Service with clean UTF-16 offset tracking and epoch-guarded callbacks.
class TtsService extends ChangeNotifier {
  static const int targetMaxChunkChars = 420;
  static const Duration _cancelSuppressionWindow = Duration(milliseconds: 250);
  static final RegExp _alphanumericWordRegex = RegExp(
    r"[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*",
    unicode: true,
  );

  final FlutterTts _flutterTts;
  final TextHighlightPrecomputer _precomputeHighlights;
  final Duration _fallbackInitialTimeout;
  final Duration _fallbackNativeWatchdogTimeout;
  final Duration _uiBatchInterval;
  final int? _maxChunkCharsOverride;

  late final Future<void> _ready;
  bool _isReady = false;
  VoidCallback? _onFinished;

  TtsState _state = TtsState.stopped;
  TtsState get state => _state;

  // Current word being spoken (relative to active chunk)
  int? _wordStart;
  int? _wordEnd;
  String? _word;

  // Chunk tracking
  int _chunkOffset = 0; // Where current chunk starts in _fullText (UTF-16 code units)
  String _fullText = '';
  List<String> _chunks = const [];
  List<int> _chunkOffsets = const [];
  int _chunkIndex = 0;

  // Session epoch & active utterance guards against stale async platform callbacks
  int _sessionEpoch = 0;
  int _activeUtteranceEpoch = -1;
  String? _activeUtteranceText;
  bool _disposed = false;
  bool _stopRequested = false;
  bool _isStoppingForRestart = false;
  bool _isRestartingForRateChange = false;
  int _rateRestartId = 0;
  Timer? _rateDebounceTimer;
  int _pendingSuppressedCancels = 0;
  DateTime? _suppressCancelUntil;

  // Precomputed Rust highlight data
  TextHighlightData? _highlightData;

  // Getters for current word (absolute UTF-16 offsets in _fullText)
  int? get currentWordStart =>
      _wordStart != null ? _chunkOffset + _wordStart! : null;
  int? get currentWordEnd => _wordEnd != null ? _chunkOffset + _wordEnd! : null;
  String? get currentWord => _word;
  String get fullText => _fullText;

  // Can resume if paused and has chunks to speak
  bool get canResume => _state == TtsState.paused && _chunks.isNotEmpty;

  // Rate and volume control
  double _rate;
  double? _appliedEngineRate;
  double _volume = 1.0;
  double get rate => _rate;
  double get volume => _volume;

  // Sticky device-level native progress support vs per-chunk progress reception
  bool _nativeProgressSupportedOnDevice = false;
  bool _chunkProgressReceived = false;
  Timer? _fallbackStartTimeout;
  Timer? _fallbackTimer;
  List<WordPosition> _wordPositions = const [];
  int _currentWordIndex = 0;

  // Fallback timing calibration for engines without onRangeStart
  DateTime? _chunkStartTime;
  double _predictedChunkDurationMs = 0.0;
  double _fallbackCalibrationFactor = 1.0;

  // UI debouncing
  Timer? _uiBatchTimer;
  bool _pendingNotify = false;

  TtsService({
    FlutterTts? flutterTts,
    TextHighlightPrecomputer? precomputeHighlights,
    double initialRate = 0.8,
    @visibleForTesting Duration fallbackInitialTimeout = const Duration(milliseconds: 500),
    @visibleForTesting Duration fallbackNativeWatchdogTimeout = const Duration(milliseconds: 2500),
    @visibleForTesting Duration uiBatchInterval = const Duration(milliseconds: 16),
    @visibleForTesting int? maxChunkCharsOverride,
  })  : _flutterTts = flutterTts ?? FlutterTts(),
        _precomputeHighlights = precomputeHighlights ??
            ((text) => precomputeTextHighlights(text: text)),
        _rate = initialRate.clamp(0.25, 4.0),
        _fallbackInitialTimeout = fallbackInitialTimeout,
        _fallbackNativeWatchdogTimeout = fallbackNativeWatchdogTimeout,
        _uiBatchInterval = uiBatchInterval,
        _maxChunkCharsOverride = maxChunkCharsOverride {
    _ready = _init();
  }

  void setOnFinished(VoidCallback? callback) => _onFinished = callback;

  Future<void> _ensureReady() async {
    if (_isReady) return;
    await _ready;
  }

  void _suppressNextCancel() {
    _pendingSuppressedCancels++;
    _suppressCancelUntil = DateTime.now().add(_cancelSuppressionWindow);
  }

  bool _consumeSuppressedCancel() {
    if (_pendingSuppressedCancels <= 0) return false;
    final until = _suppressCancelUntil;
    if (until != null && DateTime.now().isAfter(until)) {
      _pendingSuppressedCancels = 0;
      _suppressCancelUntil = null;
      return false;
    }
    _pendingSuppressedCancels--;
    if (_pendingSuppressedCancels == 0) {
      _suppressCancelUntil = null;
    }
    return true;
  }

  Future<void> _init() async {
    await _flutterTts.setLanguage('en-US');
    await _flutterTts.setSpeechRate(_engineRate());
    _appliedEngineRate = _engineRate();
    await _flutterTts.setVolume(_volume);
    await _flutterTts.setPitch(1.0);

    _flutterTts.setStartHandler(() {
      if (_disposed || _stopRequested || _isStoppingForRestart || _isRestartingForRateChange) {
        return;
      }
      if (_state == TtsState.paused) return;
      if (_activeUtteranceText == null || _activeUtteranceEpoch != _sessionEpoch) {
        return;
      }
      _chunkStartTime = DateTime.now();
      _setState(TtsState.playing);
      _startFallbackIfNeeded();
    });

    _flutterTts.setCompletionHandler(() {
      if (_disposed || _stopRequested || _isStoppingForRestart || _isRestartingForRateChange) {
        return;
      }
      if (_state != TtsState.playing) return;
      if (_activeUtteranceText == null || _activeUtteranceEpoch != _sessionEpoch) {
        return;
      }
      _recordChunkDurationForCalibration();
      unawaited(_onChunkComplete(_sessionEpoch));
    });

    _flutterTts.setCancelHandler(() {
      if (_disposed || _isRestartingForRateChange || _isStoppingForRestart) {
        _consumeSuppressedCancel();
        return;
      }
      if (_state == TtsState.paused) {
        _consumeSuppressedCancel();
        return;
      }
      if (_consumeSuppressedCancel()) {
        return;
      }
      if (_activeUtteranceEpoch != _sessionEpoch) {
        return;
      }
      _stopFallback();
      _clear();
      _setState(TtsState.stopped);
    });

    _flutterTts.setPauseHandler(() {
      if (_disposed || _isStoppingForRestart || _isRestartingForRateChange) {
        return;
      }
      _stopFallback();
      _setState(TtsState.paused);
    });

    _flutterTts.setContinueHandler(() {
      if (_disposed || _stopRequested || _isStoppingForRestart || _isRestartingForRateChange) {
        return;
      }
      _resumeFallback();
      _setState(TtsState.playing);
    });

    _flutterTts.setErrorHandler((_) {
      if (_disposed || _isRestartingForRateChange || _isStoppingForRestart) {
        return;
      }
      _stopFallback();
      _clear();
      _setState(TtsState.stopped);
    });

    _flutterTts
        .setProgressHandler((String text, int start, int end, String word) {
      if (_disposed || _stopRequested || _isRestartingForRateChange || _isStoppingForRestart) {
        return;
      }
      if (_state != TtsState.playing) return;
      final activeText = _activeUtteranceText;
      if (activeText == null || text != activeText) return;
      if (start < 0 || end <= start || end > text.length) return;

      // Native progress confirmed on this device; keep sticky across chunk boundaries
      _nativeProgressSupportedOnDevice = true;
      if (!_chunkProgressReceived) {
        _chunkProgressReceived = true;
        _stopFallback();
        debugPrint('TTS: Native progress working');
      }

      _wordStart = start;
      _wordEnd = end;
      _word = word;
      _scheduleNotify();
    });

    _isReady = true;
  }

  void _setState(TtsState next) {
    if (_disposed || _state == next) return;
    _state = next;
    notifyListeners();
  }

  void _clear() {
    _rateDebounceTimer?.cancel();
    _rateDebounceTimer = null;
    _activeUtteranceText = null;
    _activeUtteranceEpoch = -1;
    _chunks = const [];
    _chunkOffsets = const [];
    _chunkIndex = 0;
    _chunkOffset = 0;
    _fullText = '';
    _wordStart = null;
    _wordEnd = null;
    _word = null;
    _wordPositions = const [];
    _currentWordIndex = 0;
    _highlightData = null;
    _chunkProgressReceived = false;
    _chunkStartTime = null;
    _predictedChunkDurationMs = 0.0;
    _cancelBatchTimer();
  }

  // Engine rate: flutter_tts uses 0.0-1.0 range where 0.5 = normal
  double _engineRate() => 0.5 * _rate;

  /// Adjusts TTS output volume (`0.0` to `1.0`), used for Android AudioFocus ducking.
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    if ((_volume - clamped).abs() < 0.001) return;
    _volume = clamped;
    if (_disposed) return;
    await _ensureReady();
    if (_disposed) return;
    try {
      await _flutterTts.setVolume(_volume);
    } catch (_) {}
  }

  Future<void> setRate(double rate, {bool immediateRestart = true}) async {
    _rate = rate.clamp(0.25, 4.0);
    notifyListeners(); // Notify immediately for UI update

    if (!immediateRestart) {
      // Debounce restart while actively dragging without flooding setSpeechRate
      _rateDebounceTimer?.cancel();
      _rateDebounceTimer = Timer(const Duration(milliseconds: 400), () {
        if (!_disposed && _state == TtsState.playing) {
          setRate(_rate, immediateRestart: true);
        }
      });
      // Adjust fallback timing if fallback is actively driving progress
      if (!_chunkProgressReceived &&
          !_nativeProgressSupportedOnDevice &&
          _state == TtsState.playing) {
        _stopFallback();
        _startFallbackIfNeeded();
      }
      return;
    }

    _rateDebounceTimer?.cancel();
    _rateDebounceTimer = null;

    await _ensureReady();
    await _flutterTts.setSpeechRate(_engineRate());
    _appliedEngineRate = _engineRate();

    DiagnosticLogger.instance.log(
      'TTS::Speed',
      'Rate set to ${_rate.toStringAsFixed(2)}x (immediateRestart: $immediateRestart, state: $_state)',
    );

    if (_state == TtsState.playing) {
      final restartId = ++_rateRestartId;
      final restartEpoch = ++_sessionEpoch;
      _isRestartingForRateChange = true;
      _isStoppingForRestart = true;
      _activeUtteranceText = null;
      _stopFallback();
      _cancelBatchTimer();
      _suppressNextCancel();

      try {
        await _flutterTts.stop();
      } catch (_) {}

      if (_disposed ||
          _stopRequested ||
          restartId != _rateRestartId ||
          restartEpoch != _sessionEpoch) {
        if (restartId == _rateRestartId) {
          _isRestartingForRateChange = false;
          _isStoppingForRestart = false;
        }
        return;
      }

      if (_chunkIndex >= 0 && _chunkIndex < _chunks.length) {
        _sliceCurrentChunkAtCurrentWord();
      }

      _chunkProgressReceived = false;
      _isRestartingForRateChange = false;
      _isStoppingForRestart = false;

      if (_chunks.isNotEmpty && _chunkIndex < _chunks.length) {
        final ok = await _speakChunk(_chunks[_chunkIndex], restartEpoch);
        if (!ok && !_disposed && !_stopRequested && restartEpoch == _sessionEpoch) {
          _clear();
          _setState(TtsState.stopped);
        }
      }
    }
  }

  /// Trims the current chunk forward to `_wordStart` (skipping leading whitespace)
  /// while keeping `_chunkOffset` and `_chunkOffsets[_chunkIndex]` exact.
  /// Returns `false` if the chunk was already exhausted and no further chunks remain.
  bool _sliceCurrentChunkAtCurrentWord() {
    if (_chunkIndex < 0 || _chunkIndex >= _chunks.length) return false;
    final currentChunk = _chunks[_chunkIndex];
    var resumeOffset = (_wordStart ?? 0).clamp(0, currentChunk.length);
    while (resumeOffset < currentChunk.length &&
        currentChunk.codeUnitAt(resumeOffset) <= 0x20) {
      resumeOffset++;
    }

    if (resumeOffset > 0 && resumeOffset < currentChunk.length) {
      final remainingText = currentChunk.substring(resumeOffset);
      _chunkOffset += resumeOffset;
      final updatedChunks = List<String>.from(_chunks);
      updatedChunks[_chunkIndex] = remainingText;
      _chunks = updatedChunks;
      final updatedOffsets = List<int>.from(_chunkOffsets);
      if (_chunkIndex < updatedOffsets.length) {
        updatedOffsets[_chunkIndex] = _chunkOffset;
        _chunkOffsets = updatedOffsets;
      }
      _updateWordPositionsForCurrentChunk();
      _wordStart = 0;
      _wordEnd = _wordPositions.isNotEmpty ? _wordPositions.first.end : null;
      _word = _wordPositions.isNotEmpty ? _wordPositions.first.word : null;
      return true;
    }

    if (resumeOffset >= currentChunk.length) {
      _chunkIndex++;
      if (_chunkIndex >= _chunks.length) {
        return false;
      }
      _chunkOffset = _chunkOffsets[_chunkIndex];
      _wordStart = null;
      _wordEnd = null;
      _word = null;
      _updateWordPositionsForCurrentChunk();
      return true;
    }

    _wordStart = 0;
    _wordEnd = _wordPositions.isNotEmpty ? _wordPositions.first.end : null;
    _word = _wordPositions.isNotEmpty ? _wordPositions.first.word : null;
    return true;
  }

  // --- Fallback Timer ---

  double _rawEstimatedWordDurationMs(WordPosition pos, String chunkText) {
    const baseMs = 140.0;
    const msPerChar = 62.0;
    var pauseMs = 0.0;

    // Inspect trailing punctuation immediately after the word for prosody pause weighting
    var idx = pos.end;
    while (idx < chunkText.length && chunkText.codeUnitAt(idx) > 0x20) {
      final ch = chunkText[idx];
      if (ch == '.' || ch == '!' || ch == '?' || ch == '…') {
        pauseMs = math.max(pauseMs, 260.0);
      } else if (ch == ',' || ch == ';' || ch == ':' || ch == '—' || ch == '–') {
        pauseMs = math.max(pauseMs, 140.0);
      }
      idx++;
    }

    final scale = 1.0 / _rate;
    return (baseMs + (pos.word.length * msPerChar) + pauseMs) * scale;
  }

  void _computePredictedChunkDuration() {
    if (_chunkIndex < 0 || _chunkIndex >= _chunks.length || _wordPositions.isEmpty) {
      _predictedChunkDurationMs = 0.0;
      return;
    }
    final chunkText = _chunks[_chunkIndex];
    var total = 0.0;
    for (final pos in _wordPositions) {
      total += _rawEstimatedWordDurationMs(pos, chunkText);
    }
    _predictedChunkDurationMs = total;
  }

  void _recordChunkDurationForCalibration() {
    if (_nativeProgressSupportedOnDevice) return;
    final startedAt = _chunkStartTime;
    if (startedAt == null || _predictedChunkDurationMs < 200.0) return;
    final actualMs = DateTime.now().difference(startedAt).inMilliseconds.toDouble();
    if (actualMs < 150.0) return;
    final ratio = (actualMs / _predictedChunkDurationMs).clamp(0.5, 2.0);
    _fallbackCalibrationFactor = (_fallbackCalibrationFactor * 0.65) + (ratio * 0.35);
  }

  void _startFallbackIfNeeded() {
    if (_chunkProgressReceived ||
        _wordPositions.isEmpty ||
        _disposed ||
        _stopRequested ||
        _state != TtsState.playing) {
      return;
    }

    _stopFallback();
    _computePredictedChunkDuration();

    final expectedEpoch = _sessionEpoch;
    final delay = _nativeProgressSupportedOnDevice
        ? _fallbackNativeWatchdogTimeout
        : _fallbackInitialTimeout;

    _fallbackStartTimeout = Timer(delay, () {
      if (_chunkProgressReceived ||
          _disposed ||
          _stopRequested ||
          _state != TtsState.playing ||
          expectedEpoch != _sessionEpoch) {
        return;
      }
      debugPrint(
        'TTS: Starting calibrated fallback loop (deviceNativeSupported: $_nativeProgressSupportedOnDevice)',
      );
      _runFallbackLoop(expectedEpoch);
    });
  }

  void _runFallbackLoop(int expectedEpoch) {
    if (_disposed ||
        _stopRequested ||
        _chunkProgressReceived ||
        _state != TtsState.playing ||
        expectedEpoch != _sessionEpoch ||
        _currentWordIndex >= _wordPositions.length ||
        _chunkIndex < 0 ||
        _chunkIndex >= _chunks.length) {
      _stopFallback();
      return;
    }

    final chunkText = _chunks[_chunkIndex];
    final pos = _wordPositions[_currentWordIndex];
    _wordStart = pos.start;
    _wordEnd = pos.end;
    _word = pos.word;
    _currentWordIndex++;
    _scheduleNotify();

    final rawMs = _rawEstimatedWordDurationMs(pos, chunkText);
    final wordDurationMs =
        (rawMs * _fallbackCalibrationFactor).round().clamp(80, 3000);

    _fallbackTimer = Timer(
      Duration(milliseconds: wordDurationMs),
      () => _runFallbackLoop(expectedEpoch),
    );
  }

  void _stopFallback() {
    _fallbackStartTimeout?.cancel();
    _fallbackStartTimeout = null;
    _fallbackTimer?.cancel();
    _fallbackTimer = null;
  }

  void _resumeFallback() {
    if (!_chunkProgressReceived && _wordPositions.isNotEmpty) {
      _startFallbackIfNeeded();
    }
  }

  // --- UI Debouncing ---

  void _scheduleNotify() {
    if (_pendingNotify) return;
    _pendingNotify = true;

    _uiBatchTimer ??= Timer(_uiBatchInterval, () {
      _uiBatchTimer = null;
      _pendingNotify = false;
      if (!_disposed) notifyListeners();
    });
  }

  void _cancelBatchTimer() {
    _uiBatchTimer?.cancel();
    _uiBatchTimer = null;
    _pendingNotify = false;
  }

  // --- Text Splitting ---

  Future<int> _maxChunkSize() async {
    if (_maxChunkCharsOverride != null && _maxChunkCharsOverride > 16) {
      return _maxChunkCharsOverride;
    }
    try {
      final max = await _flutterTts.getMaxSpeechInputLength;
      if (max != null && max > 100) {
        return math.min(max - 50, targetMaxChunkChars);
      }
    } catch (_) {}
    return targetMaxChunkChars;
  }

  static bool _isLowSurrogate(int codeUnit) =>
      codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

  /// Splits [normalized] into sentence-bounded chunks of at most [maxChars] UTF-16 code units.
  /// Guarantees `normalized.substring(offsets[i], offsets[i] + chunks[i].length) == chunks[i]`
  /// for every chunk `i` with zero `.trim()` offset drift.
  static ({List<String> chunks, List<int> offsets}) splitNormalizedText(
    String normalized,
    int maxChars, {
    List<SentenceSpan>? sentences,
    List<WordSpan>? words,
  }) {
    if (normalized.trim().isEmpty) {
      return (chunks: const [], offsets: const []);
    }

    final safeMax = math.max(16, maxChars);
    final chunks = <String>[];
    final offsets = <int>[];

    int skipLeadingWs(int start, int limit) {
      var s = start.clamp(0, limit);
      while (s < limit && normalized.codeUnitAt(s) <= 0x20) {
        s++;
      }
      return s;
    }

    int skipTrailingWs(int start, int end) {
      var e = end.clamp(start, normalized.length);
      while (e > start && normalized.codeUnitAt(e - 1) <= 0x20) {
        e--;
      }
      return e;
    }

    void addTrimmedChunk(int rawStart, int rawEnd) {
      final s = skipLeadingWs(rawStart, normalized.length);
      final e = skipTrailingWs(s, rawEnd);
      if (e > s) {
        chunks.add(normalized.substring(s, e));
        offsets.add(s);
      }
    }

    void appendSplitRange(int rangeStart, int rangeEnd) {
      var segStart = skipLeadingWs(rangeStart, rangeEnd);
      final trimmedEnd = skipTrailingWs(segStart, rangeEnd);
      while (segStart < trimmedEnd) {
        if (trimmedEnd - segStart <= safeMax) {
          addTrimmedChunk(segStart, trimmedEnd);
          break;
        }
        var cut = segStart + safeMax;
        final spaceIdx = normalized.lastIndexOf(' ', cut);
        if (spaceIdx > segStart) {
          cut = spaceIdx;
        } else {
          int? wordCut;
          if (words != null) {
            for (final w in words) {
              if (w.end > segStart && w.end <= segStart + safeMax) {
                wordCut = w.end;
              } else if (w.start > segStart + safeMax) {
                break;
              }
            }
          }
          if (wordCut != null && wordCut > segStart) {
            cut = wordCut;
          } else {
            if (cut < trimmedEnd && _isLowSurrogate(normalized.codeUnitAt(cut))) {
              cut--;
            }
            if (cut <= segStart) {
              cut = math.min(trimmedEnd, segStart + safeMax);
            }
          }
        }
        addTrimmedChunk(segStart, cut);
        segStart = skipLeadingWs(cut, trimmedEnd);
      }
    }

    if (normalized.length <= safeMax) {
      addTrimmedChunk(0, normalized.length);
      return (chunks: chunks, offsets: offsets);
    }

    final effectiveSentences = (sentences != null && sentences.isNotEmpty)
        ? sentences
        : dart_sentences
            .splitIntoSentences(normalized)
            .map((s) => SentenceSpan(start: s.start, end: s.end))
            .toList();

    if (effectiveSentences.isEmpty) {
      appendSplitRange(0, normalized.length);
      return (chunks: chunks, offsets: offsets);
    }

    var currentChunkStart = 0;
    var currentSentenceIndex = 0;

    while (currentSentenceIndex < effectiveSentences.length) {
      final sentence = effectiveSentences[currentSentenceIndex];
      final sentenceStart = sentence.start.clamp(0, normalized.length);
      final sentenceEnd = sentence.end.clamp(sentenceStart, normalized.length);
      final sentenceLength = sentenceEnd - sentenceStart;

      currentChunkStart = skipLeadingWs(currentChunkStart, normalized.length);

      if (sentenceLength > safeMax) {
        if (sentenceStart > currentChunkStart) {
          appendSplitRange(currentChunkStart, sentenceStart);
        }
        appendSplitRange(sentenceStart, sentenceEnd);
        currentChunkStart = sentenceEnd;
        currentSentenceIndex++;
        continue;
      }

      if (sentenceEnd - currentChunkStart > safeMax && sentenceStart > currentChunkStart) {
        appendSplitRange(currentChunkStart, sentenceStart);
        currentChunkStart = skipLeadingWs(sentenceStart, normalized.length);
      }

      var nextSentenceIndex = currentSentenceIndex + 1;
      while (nextSentenceIndex < effectiveSentences.length) {
        final candidateEnd =
            effectiveSentences[nextSentenceIndex].end.clamp(0, normalized.length);
        if (candidateEnd - currentChunkStart <= safeMax) {
          nextSentenceIndex++;
        } else {
          break;
        }
      }

      final chunkEnd =
          effectiveSentences[nextSentenceIndex - 1].end.clamp(0, normalized.length);
      addTrimmedChunk(currentChunkStart, chunkEnd);
      currentChunkStart = chunkEnd;
      currentSentenceIndex = nextSentenceIndex;
    }

    if (currentChunkStart < normalized.length) {
      appendSplitRange(currentChunkStart, normalized.length);
    }

    return (chunks: chunks, offsets: offsets);
  }

  void _splitTextAndOffsets(String normalized, int maxChars) {
    final result = splitNormalizedText(
      normalized,
      maxChars,
      sentences: _highlightData?.sentences,
      words: _highlightData?.words,
    );
    _chunks = result.chunks;
    _chunkOffsets = result.offsets;
  }

  void _updateWordPositionsForCurrentChunk() {
    if (_chunkIndex < 0 || _chunkIndex >= _chunks.length) {
      _wordPositions = const [];
      _currentWordIndex = 0;
      return;
    }

    final chunkText = _chunks[_chunkIndex];
    final chunkStart = _chunkOffset;
    final chunkEnd = chunkStart + chunkText.length;

    if (_highlightData != null) {
      final spans = _highlightData!.words
          .where((w) => w.start >= chunkStart && w.end <= chunkEnd)
          .toList();

      _wordPositions = spans
          .map((w) => WordPosition(
                start: w.start - chunkStart,
                end: w.end - chunkStart,
                word: w.text,
              ))
          .toList();
    } else {
      _wordPositions = _parseWords(chunkText);
    }

    if (_wordPositions.isEmpty && chunkText.trim().isNotEmpty) {
      _wordPositions = _parseWords(chunkText);
    }

    _currentWordIndex = 0;
  }

  List<WordPosition> _parseWords(String text) {
    final words = <WordPosition>[];
    for (final m in _alphanumericWordRegex.allMatches(text)) {
      words.add(WordPosition(start: m.start, end: m.end, word: m.group(0)!));
    }
    return words;
  }

  String _normalize(String text) => buildNormalizedTextMap(text).normalized;

  // --- Public API ---

  Future<void> speak(String text) async {
    await measureAsync('tts_speak', () async {
      final myEpoch = ++_sessionEpoch;
      await _ensureReady();
      if (_disposed || myEpoch != _sessionEpoch) return;

      final normalized = _normalize(text);
      if (normalized.isEmpty) return;

      // Stop existing speech cleanly with epoch/restart guards (no blind delay)
      _stopFallback();
      _cancelBatchTimer();
      if (_state != TtsState.stopped || _activeUtteranceText != null) {
        _isStoppingForRestart = true;
        _activeUtteranceText = null;
        _suppressNextCancel();
        try {
          await _flutterTts.stop();
        } catch (_) {}
        _isStoppingForRestart = false;
      }

      if (_disposed || myEpoch != _sessionEpoch) return;

      _clear();
      _stopRequested = false;
      _chunkProgressReceived = false;

      // Compute word/sentence spans using Rust FFI (or fall back to Dart)
      try {
        final precomputed = await _precomputeHighlights(normalized);
        if (_disposed || _stopRequested || myEpoch != _sessionEpoch) return;
        _highlightData = precomputed;
        _fullText = precomputed?.normalizedText ?? normalized;
      } catch (e) {
        debugPrint('TTS: Rust precompute failed: $e');
        if (_disposed || _stopRequested || myEpoch != _sessionEpoch) return;
        _highlightData = null;
        _fullText = normalized;
      }

      final maxChars = await _maxChunkSize();
      if (_disposed || _stopRequested || myEpoch != _sessionEpoch) return;

      _splitTextAndOffsets(_fullText, maxChars);
      _chunkIndex = 0;
      _chunkOffset = _chunkOffsets.isNotEmpty ? _chunkOffsets[0] : 0;

      _updateWordPositionsForCurrentChunk();

      if (_chunks.isEmpty) {
        if (!_disposed && myEpoch == _sessionEpoch) {
          _clear();
          _setState(TtsState.stopped);
        }
        return;
      }

      _setState(TtsState.playing);

      if (_appliedEngineRate != _engineRate()) {
        await _flutterTts.setSpeechRate(_engineRate());
        _appliedEngineRate = _engineRate();
        if (_disposed || _stopRequested || myEpoch != _sessionEpoch) return;
      }

      if (!await _speakChunk(_chunks[0], myEpoch)) {
        if (!_disposed && myEpoch == _sessionEpoch) {
          _clear();
          _setState(TtsState.stopped);
        }
        return;
      }
    }, metadata: {'text_length': text.length});
  }

  Future<bool> _speakChunk(String chunk, int expectedEpoch) async {
    if (_disposed || _stopRequested || expectedEpoch != _sessionEpoch) {
      return false;
    }
    _activeUtteranceText = chunk;
    _activeUtteranceEpoch = expectedEpoch;
    _chunkStartTime = DateTime.now();
    try {
      final result = await _flutterTts
          .speak(chunk)
          .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      final ok = result == 1 || result == true;
      if (!ok && expectedEpoch == _sessionEpoch) {
        _activeUtteranceText = null;
      }
      return ok;
    } catch (_) {
      if (expectedEpoch == _sessionEpoch) {
        _activeUtteranceText = null;
      }
      return false;
    }
  }

  Future<void> _onChunkComplete(int expectedEpoch) async {
    if (_disposed || _stopRequested || expectedEpoch != _sessionEpoch) return;

    _stopFallback();
    _cancelBatchTimer();

    _chunkIndex++;
    if (_chunkIndex >= _chunks.length) {
      // All chunks complete
      _sessionEpoch++;
      _clear();
      _setState(TtsState.stopped);
      _onFinished?.call();
      return;
    }

    // Advance epoch and update chunk offset for next chunk
    final nextEpoch = ++_sessionEpoch;
    _chunkOffset = _chunkOffsets[_chunkIndex];
    _wordStart = null;
    _wordEnd = null;
    _word = null;
    _chunkProgressReceived = false;

    _updateWordPositionsForCurrentChunk();

    final ok = await _speakChunk(_chunks[_chunkIndex], nextEpoch);
    if (!ok && !_disposed && !_stopRequested && nextEpoch == _sessionEpoch) {
      _clear();
      _setState(TtsState.stopped);
    }
  }

  Future<void> stop() async {
    _sessionEpoch++;
    _rateDebounceTimer?.cancel();
    _rateDebounceTimer = null;
    _rateRestartId++;
    _isRestartingForRateChange = false;
    _isStoppingForRestart = false;
    await _ensureReady();
    _stopRequested = true;
    _stopFallback();
    _clear();
    _setState(TtsState.stopped);
    _suppressNextCancel();
    unawaited(_flutterTts.stop());
  }

  Future<void> pause() async {
    await _ensureReady();
    if (_state != TtsState.playing) return;
    _sessionEpoch++;
    _activeUtteranceText = null;
    _stopFallback();
    _cancelBatchTimer();
    _setState(TtsState.paused);
    // Use stop() rather than flutter_tts pause() to bypass Android FlutterTtsPlugin's
    // internal pauseText double-slicing; resume() slices _chunks[_chunkIndex] at _wordStart.
    _suppressNextCancel();
    _isStoppingForRestart = true;
    try {
      await _flutterTts.stop();
    } catch (_) {
    } finally {
      _isStoppingForRestart = false;
    }
  }

  Future<void> resume() async {
    await _ensureReady();
    if (_state != TtsState.paused) return;
    if (_chunks.isEmpty || _chunkIndex < 0 || _chunkIndex >= _chunks.length) {
      _setState(TtsState.stopped);
      return;
    }

    final myEpoch = ++_sessionEpoch;
    _stopRequested = false;

    final hasRemaining = _sliceCurrentChunkAtCurrentWord();
    if (!hasRemaining) {
      _clear();
      _setState(TtsState.stopped);
      _onFinished?.call();
      return;
    }

    _chunkProgressReceived = false;
    _setState(TtsState.playing);

    final ok = await _speakChunk(_chunks[_chunkIndex], myEpoch);
    if (!ok && !_disposed && !_stopRequested && myEpoch == _sessionEpoch) {
      _clear();
      _setState(TtsState.stopped);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionEpoch++;
    _rateDebounceTimer?.cancel();
    _stopFallback();
    _cancelBatchTimer();
    unawaited(_flutterTts.stop());
    super.dispose();
  }
}
