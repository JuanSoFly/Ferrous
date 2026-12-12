import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/utils/annotation_offset_resolver.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/data/services/book_file_resolver.dart';
import 'package:ferrous/core/utils/performance.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:ferrous/core/utils/dom_text_utils.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/core/utils/html_defragmenter.dart';
import 'package:ferrous/src/rust/api/txt.dart' as rust_txt;
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/utils/dom_chunker.dart';
import 'continuous_scroll_helper.dart';
import 'reader_mode_controller.dart';

class TxtChapterInfo {
  final String? title;
  TxtChapterInfo({this.title});
  // ignore: non_constant_identifier_names
  String? get Title => title;
}

class TxtRawChapter {
  final String title;
  final String htmlContent;
  final int rawCharLength;

  const TxtRawChapter({
    required this.title,
    required this.htmlContent,
    required this.rawCharLength,
  });

  factory TxtRawChapter.fromJson(Map<String, dynamic> json) {
    return TxtRawChapter(
      title: json['title'] as String? ?? 'Section',
      htmlContent: json['html_content'] as String? ?? json['htmlContent'] as String? ?? '',
      rawCharLength: (json['raw_char_length'] ?? json['rawCharLength'] ?? 0) as int,
    );
  }
}

class ParsedChapterArtifact {
  final String contentWithIndent;
  final String plainText;
  final List<SentenceSpan> sentenceSpans;
  final List<String> chunks;
  final List<int> chunkOffsets;

  const ParsedChapterArtifact({
    required this.contentWithIndent,
    required this.plainText,
    required this.sentenceSpans,
    required this.chunks,
    required this.chunkOffsets,
  });
}

class _DecodeStage1Payload {
  final String rawOutput;
  final int targetIndex;
  const _DecodeStage1Payload({
    required this.rawOutput,
    required this.targetIndex,
  });
}

class _DecodeStage1Result {
  final List<TxtRawChapter> rawChapters;
  final Map<int, ParsedChapterArtifact> initialParsed;
  const _DecodeStage1Result({
    required this.rawChapters,
    required this.initialParsed,
  });
}

class TxtChapterController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;
  final AnnotationPreviewJump? previewJump;

  TxtChapterController({
    required this.book,
    required this.repository,
    this.previewJump,
  }) : _scrollController = ScrollController(
         initialScrollOffset: (previewJump == null &&
                 book.readingMode == ReadingMode.verticalContinuous &&
                 book.scrollPosition.isFinite &&
                 book.scrollPosition > 0)
             ? book.scrollPosition
             : 0.0,
       );

  List<TxtChapterInfo>? _chapters;
  List<TxtRawChapter> _rawChapters = const [];
  List<int> _rawChapterLengths = const [];
  List<GlobalKey> _chapterKeys = const [];

  final Map<int, ParsedChapterArtifact> _parsedCache = {};
  static const int _maxCachedChapters = 35;

  List<String> _allChapterContents = const [];
  List<String> _allChapterPlainTexts = const [];
  List<List<SentenceSpan>> _allChapterSentenceSpans = const [];
  List<List<String>> _allChapterChunks = const [];
  List<List<int>> _allChapterChunkOffsets = const [];

  int _currentChapterIndex = 0;
  String? _currentContent;
  String _currentPlainText = '';
  List<SentenceSpan> _sentenceSpans = const [];
  bool _isLoading = true;
  String? _error;

  ScrollController _scrollController;
  int _scrollEpoch = 0;
  bool _isTransitioningMode = false;
  double _chapterProgress = 0.0;
  final Map<int, double> _chapterHeights = {};
  final Map<int, List<GlobalKey>> _chapterChunkKeys = {};
  ResolvedBookFile? _resolvedFile;

  double _activeChapterTop = 0.0;
  double _activeChapterBottom = -1.0;
  int _lastTrackedChapter = -1;

  void invalidateScrollBounds() {
    _activeChapterTop = 0.0;
    _activeChapterBottom = -1.0;
    _lastTrackedChapter = -1;
  }

  bool _isRestoringPosition = false;
  int _restoreGeneration = 0;
  int _scrollSeekGeneration = 0;
  bool _isProgrammaticScroll = false;
  DateTime _lastScrollCheckTime = DateTime.fromMillisecondsSinceEpoch(0);

  GlobalKey chunkKey(int chapterIndex, int chunkIndex) {
    final chunkCount = (chapterIndex >= 0 && chapterIndex < _allChapterChunks.length)
        ? _allChapterChunks[chapterIndex].length
        : 0;
    final list = _chapterChunkKeys.putIfAbsent(chapterIndex, () {
      return List.generate(math.max(chunkCount, chunkIndex + 1), (_) => GlobalKey());
    });
    while (list.length <= chunkIndex) {
      list.add(GlobalKey());
    }
    return list[chunkIndex];
  }

  double _topReadingAnchorOffset(double viewportHeight) =>
      ContinuousScrollHelper.topReadingAnchorOffset(viewportHeight);

  late int _lastReadingSentenceStart;
  late int _lastReadingSentenceEnd;
  late double _lastScrollPosition;

  // Getters
  List<TxtChapterInfo>? get chapters => _chapters;
  List<TxtRawChapter> get rawChapters => _rawChapters;
  List<int> get rawChapterLengths => _rawChapterLengths;
  List<String> get allChapterContents => _allChapterContents;
  List<String> get allChapterPlainTexts => _allChapterPlainTexts;
  List<List<String>> get allChapterChunks => _allChapterChunks;
  List<List<int>> get allChapterChunkOffsets => _allChapterChunkOffsets;
  List<GlobalKey> get chapterKeys => _chapterKeys;
  int get currentChapterIndex => _currentChapterIndex;
  String? get currentContent => _currentContent;
  String get currentPlainText => _currentPlainText;
  List<SentenceSpan> get sentenceSpans => _sentenceSpans;
  bool get isLoading => _isLoading;
  String? get error => _error;
  ScrollController get scrollController => _scrollController;
  int get scrollEpoch => _scrollEpoch;
  bool get isTransitioningMode => _isTransitioningMode;
  bool get isRestoringPosition => _isRestoringPosition;
  bool get isProgrammaticScroll => _isProgrammaticScroll;
  double get chapterProgress => _chapterProgress;
  ResolvedBookFile? get resolvedFile => _resolvedFile;
  int get lastReadingSentenceStart => _lastReadingSentenceStart;
  int get lastReadingSentenceEnd => _lastReadingSentenceEnd;
  double get lastScrollPosition => _lastScrollPosition;

  int _activePageStartCharOffset = -1;
  int _activePageEndCharOffset = -1;

  int get activePageStartCharOffset => _activePageStartCharOffset;
  int get activePageEndCharOffset => _activePageEndCharOffset;

  void setActivePageBounds(int start, int end) {
    _activePageStartCharOffset = start;
    _activePageEndCharOffset = end;
  }

  void resetActivePageBounds() {
    _activePageStartCharOffset = -1;
    _activePageEndCharOffset = -1;
  }

  ({int start, int end, int expected}) getReadingBoundsForTap({
    required double tapDy,
    required double viewportHeight,
    required ReaderModeController modeController,
    int? chapterLength,
    int? tappedChapterIndex,
  }) {
    final len = chapterLength ?? _currentPlainText.length;
    if (tappedChapterIndex != null && tappedChapterIndex != _currentChapterIndex) {
      return (start: 0, end: len, expected: 0);
    }
    final ratio = viewportHeight > 0 ? (tapDy / viewportHeight).clamp(0.0, 1.0) : 0.0;
    if (modeController.isPagedMode) {
      final rawStart = _activePageStartCharOffset >= 0
          ? _activePageStartCharOffset
          : (_lastReadingSentenceStart >= 0 ? _lastReadingSentenceStart : 0);
      final start = rawStart.clamp(0, len);
      final rawEnd = _activePageEndCharOffset > start
          ? _activePageEndCharOffset
          : (start + 3000);
      final end = rawEnd.clamp(start, len);
      final expected = start + ((end - start) * ratio).round();
      return (start: start, end: end, expected: expected);
    } else {
      final rawAnchor = _lastReadingSentenceStart >= 0 ? _lastReadingSentenceStart : 0;
      final anchor = rawAnchor.clamp(0, len);
      final start = (anchor - 2500).clamp(0, len);
      final end = (anchor + 3500).clamp(start, len);
      return (start: start, end: end, expected: anchor);
    }
  }

  void init() {
    _currentChapterIndex = book.sectionIndex;
    _lastReadingSentenceStart = book.lastReadingSentenceStart;
    _lastReadingSentenceEnd = book.lastReadingSentenceEnd;
    _lastScrollPosition = book.scrollPosition;
    _chapterProgress = 0.0;
    unawaited(_loadTxt());
  }

  Future<void> _loadTxt() async {
    await measureAsync('txt_load_document', () async {
      try {
        final resolver = BookFileResolver();
        final resolved = await resolver.resolve(book);
        _resolvedFile = resolved;

        final rawOutput = await rust_txt.readTxtToHtml(path: resolved.path);
        
        List<TxtRawChapter> rawChapters;
        Map<int, ParsedChapterArtifact> initialParsed;
        final targetChapter = _currentChapterIndex;

        if (rawOutput.length > 500000) {
          // Offload JSON decoding and Stage 1 parsing to background isolate to avoid UI jank
          final result = await compute(
            _decodeAndParseStage1Isolated,
            _DecodeStage1Payload(rawOutput: rawOutput, targetIndex: targetChapter),
          );
          rawChapters = result.rawChapters;
          initialParsed = result.initialParsed;
        } else {
          rawChapters = _decodeRawChapters(rawOutput);
          final priorityIndices = <int>{
            targetChapter,
            if (targetChapter > 0) targetChapter - 1,
            if (targetChapter + 1 < rawChapters.length) targetChapter + 1,
          };
          final initialPayload = <int, String>{
            for (final idx in priorityIndices)
              if (idx >= 0 && idx < rawChapters.length) idx: rawChapters[idx].htmlContent,
          };
          initialParsed = await compute(_parseBatchIsolated, initialPayload);
        }

        if (rawChapters.isEmpty) {
          DiagnosticLogger.instance.log('TXT', 'No content found in TXT file', level: LogLevel.error);
          _error = 'No content found in TXT file';
          _isLoading = false;
          notifyListeners();
          return;
        }

        _rawChapters = rawChapters;
        _rawChapterLengths = rawChapters.map((c) => c.rawCharLength).toList();
        _chapters = rawChapters.map((c) => TxtChapterInfo(title: c.title)).toList();
        _chapterKeys = List.generate(rawChapters.length, (_) => GlobalKey());
        _chapterChunkKeys.clear();

        // Initialize flat arrays with placeholders
        _allChapterContents = List.generate(rawChapters.length, (i) => rawChapters[i].htmlContent);
        _allChapterPlainTexts = List.generate(rawChapters.length, (_) => '');
        _allChapterSentenceSpans = List.generate(rawChapters.length, (_) => const []);
        _allChapterChunks = List.generate(rawChapters.length, (i) => [rawChapters[i].htmlContent]);
        _allChapterChunkOffsets = List.generate(rawChapters.length, (_) => [0]);

        if (_currentChapterIndex >= rawChapters.length) {
          _currentChapterIndex = 0;
        }

        for (final entry in initialParsed.entries) {
          _applyParsedArtifact(entry.key, entry.value);
        }

        final activeArtifact = _parsedCache[_currentChapterIndex];
        if (activeArtifact != null) {
          _currentContent = activeArtifact.contentWithIndent;
          _currentPlainText = activeArtifact.plainText;
          _sentenceSpans = activeArtifact.sentenceSpans;
        } else {
          _currentContent = rawChapters[_currentChapterIndex].htmlContent;
        }

        if (previewJump != null &&
            previewJump!.targetText.isNotEmpty &&
            _currentPlainText.isNotEmpty) {
          final resolved = resolveAnnotationOffset(
            _currentPlainText,
            previewJump!.targetOffset,
            previewJump!.targetText,
          );
          _lastReadingSentenceStart = resolved.start;
          _lastReadingSentenceEnd = resolved.end;
          _lastScrollPosition = 0.0;
          book.lastReadingSentenceStart = resolved.start;
          book.lastReadingSentenceEnd = resolved.end;
          book.scrollPosition = 0.0;
        }

        final anchor = _readingAnchorOffset();
        _chapterProgress = anchor >= 0 ? _fractionForTextOffset(_currentChapterIndex, anchor) : 0.0;

        // Stage 1 Done: Immediately render first frame (< 60ms)
        _isLoading = false;
        notifyListeners();

        // STAGE 2: Schedule sliding lookahead background parsing for surrounding chapters
        _scheduleBackgroundParsing();
      } catch (e, stack) {
        DiagnosticLogger.instance.logError('TXT', e, stack);
        _error = e.toString();
        _isLoading = false;
        notifyListeners();
      }
    }, metadata: {'book_id': book.id});
  }

  int _backgroundParsingEpoch = 0;

  void _scheduleBackgroundParsing() {
    final epoch = ++_backgroundParsingEpoch;
    final start = (_currentChapterIndex - 5).clamp(0, _rawChapters.length);
    final end = (_currentChapterIndex + 25).clamp(0, _rawChapters.length);
    bool hasUnparsed = false;
    for (int i = start; i < end; i++) {
      if (!_parsedCache.containsKey(i)) {
        hasUnparsed = true;
        break;
      }
    }
    if (!hasUnparsed) return;

    unawaited(() async {
      // Lookahead window: 5 chapters behind, 25 chapters ahead (max 30 chapters, always <= 35 LRU cap)
      for (int i = start; i < end; i += 4) {
        await Future.delayed(const Duration(milliseconds: 35));
        if (!hasListeners || epoch != _backgroundParsingEpoch) return;

        final batchIndices = <int>[];
        for (int j = i; j < (i + 4).clamp(0, end); j++) {
          if (!_parsedCache.containsKey(j)) {
            batchIndices.add(j);
          }
        }

        if (batchIndices.isEmpty) continue;

        final batchPayload = <int, String>{
          for (final idx in batchIndices) idx: _rawChapters[idx].htmlContent,
        };

        try {
          final batchResult = await compute(_parseBatchIsolated, batchPayload);
          if (epoch != _backgroundParsingEpoch) return;
          for (final entry in batchResult.entries) {
            _applyParsedArtifact(entry.key, entry.value);
          }
          _evictDistantCache();
        } catch (_) {}
      }
    }());
  }

  Future<void> ensureChapterParsed(int chapterIndex) async {
    if (chapterIndex < 0 || chapterIndex >= _rawChapters.length) return;
    if (_parsedCache.containsKey(chapterIndex)) {
      final cached = _parsedCache[chapterIndex]!;
      _applyParsedArtifact(chapterIndex, cached);
      return;
    }

    final batchPayload = <int, String>{
      chapterIndex: _rawChapters[chapterIndex].htmlContent,
    };

    try {
      final batchResult = await compute(_parseBatchIsolated, batchPayload);
      for (final entry in batchResult.entries) {
        _applyParsedArtifact(entry.key, entry.value);
      }
      _evictDistantCache();
    } catch (e) {
      DiagnosticLogger.instance.log(
        'TXT',
        'Failed to ensure chapter $chapterIndex parsed: $e',
        level: LogLevel.error,
      );
    }
  }

  void _applyParsedArtifact(int index, ParsedChapterArtifact artifact) {
    _parsedCache[index] = artifact;
    if (index >= 0 && index < _allChapterContents.length) {
      _allChapterContents[index] = artifact.contentWithIndent;
      _allChapterPlainTexts[index] = artifact.plainText;
      _allChapterSentenceSpans[index] = artifact.sentenceSpans;
      _allChapterChunks[index] = artifact.chunks;
      _allChapterChunkOffsets[index] = artifact.chunkOffsets;
    }
    if (index == _currentChapterIndex) {
      _currentContent = artifact.contentWithIndent;
      _currentPlainText = artifact.plainText;
      _sentenceSpans = artifact.sentenceSpans;
    }
  }

  void _evictDistantCache() {
    if (_parsedCache.length <= _maxCachedChapters) return;

    final sortedEntries = _parsedCache.keys.toList()
      ..sort((a, b) {
        final distA = (a - _currentChapterIndex).abs();
        final distB = (b - _currentChapterIndex).abs();
        return distB.compareTo(distA);
      });

    while (_parsedCache.length > _maxCachedChapters && sortedEntries.isNotEmpty) {
      final furthest = sortedEntries.removeAt(0);
      if ((furthest - _currentChapterIndex).abs() > 2) {
        _parsedCache.remove(furthest);
      }
    }
  }

  static _DecodeStage1Result _decodeAndParseStage1Isolated(_DecodeStage1Payload payload) {
    final rawChapters = _decodeRawChapters(payload.rawOutput);
    final targetIndex = payload.targetIndex.clamp(0, rawChapters.isEmpty ? 0 : rawChapters.length - 1);

    final priorityIndices = <int>{
      targetIndex,
      if (targetIndex > 0) targetIndex - 1,
      if (targetIndex + 1 < rawChapters.length) targetIndex + 1,
    };

    final batchPayload = <int, String>{
      for (final idx in priorityIndices)
        if (idx >= 0 && idx < rawChapters.length) idx: rawChapters[idx].htmlContent,
    };

    final initialParsed = _parseBatchIsolated(batchPayload);

    return _DecodeStage1Result(
      rawChapters: rawChapters,
      initialParsed: initialParsed,
    );
  }

  static List<TxtRawChapter> _decodeRawChapters(String rawOutput) {
    final trimmed = rawOutput.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      try {
        final List<dynamic> decoded = jsonDecode(trimmed);
        return decoded
            .map((item) => TxtRawChapter.fromJson(item as Map<String, dynamic>))
            .toList();
      } catch (_) {}
    }

    return [
      TxtRawChapter(
        title: 'Beginning',
        htmlContent: rawOutput,
        rawCharLength: rawOutput.length,
      ),
    ];
  }

  static Map<int, ParsedChapterArtifact> _parseBatchIsolated(Map<int, String> payload) {
    final result = <int, ParsedChapterArtifact>{};

    for (final entry in payload.entries) {
      final index = entry.key;
      final content = entry.value;

      final doc = html_parser.parse(content);
      HtmlDefragmenter.defragmentDocument(doc);
      final plainText = DomTextUtils.extractPlainText(doc.body ?? doc.documentElement);
      final spans = splitIntoSentences(plainText);
      final defragmentedHtml = doc.body?.innerHtml ?? content;
      final contentWithIndent = HyphenationHelper.injectIndentTags(defragmentedHtml);
      final chunkResult = DomChunker.split(contentWithIndent);

      result[index] = ParsedChapterArtifact(
        contentWithIndent: contentWithIndent,
        plainText: plainText,
        sentenceSpans: spans,
        chunks: chunkResult.chunks,
        chunkOffsets: chunkResult.chunkStartOffsets,
      );
    }

    return result;
  }

  void startModeTransition() {
    _isTransitioningMode = true;
    _isRestoringPosition = true;
    _restoreGeneration++;
    _scrollSeekGeneration++;
  }

  void endModeTransition() {
    _isTransitioningMode = false;
    _isRestoringPosition = false;
    _isProgrammaticScroll = false;
    notifyListeners();
  }

  void prepareForContinuousMode(int targetChapter, {double? progress}) {
    resetActivePageBounds();
    invalidateScrollBounds();
    startModeTransition();
    _isProgrammaticScroll = false;
    _currentChapterIndex = targetChapter;
    if (progress != null) {
      _chapterProgress = progress.clamp(0.0, 1.0);
    }

    final targetOffset = estimateScrollOffsetForChapter(targetChapter, _chapterProgress);
    _lastScrollPosition = targetOffset;
    book.sectionIndex = targetChapter;
    book.scrollPosition = targetOffset;

    if (_scrollController.hasClients) {
      _scrollController.dispose();
      _scrollController = ScrollController(initialScrollOffset: targetOffset);
      _scrollEpoch++;
      notifyListeners();
    } else {
      _scrollController.dispose();
      _scrollController = ScrollController(initialScrollOffset: targetOffset);
    }
  }

  void prepareForPagedMode(int targetChapter, {double? progress}) {
    resetActivePageBounds();
    invalidateScrollBounds();
    startModeTransition();
    _isProgrammaticScroll = false;
    _currentChapterIndex = targetChapter;
    if (progress != null) {
      _chapterProgress = progress.clamp(0.0, 1.0);
    }
    book.sectionIndex = targetChapter;
  }

  void recordChapterHeight(int index, double height) {
    if (height > 0) {
      _chapterHeights[index] = height;
    }
  }

  void clearRecordedChapterHeights() {
    _chapterHeights.clear();
    invalidateScrollBounds();
  }

  @visibleForTesting
  void setMockChapters({
    required List<String> contents,
    required List<String> plainTexts,
    List<List<SentenceSpan>>? sentenceSpans,
    List<List<String>>? chunks,
    List<List<int>>? chunkOffsets,
    List<int>? rawChapterLengths,
  }) {
    _chapters = List.generate(
      contents.length,
      (i) => TxtChapterInfo(title: 'Chapter ${i + 1}'),
    );
    _rawChapters = List.generate(
      contents.length,
      (i) => TxtRawChapter(
        title: 'Chapter ${i + 1}',
        htmlContent: contents[i],
        rawCharLength: rawChapterLengths != null && i < rawChapterLengths.length
            ? rawChapterLengths[i]
            : (i < plainTexts.length ? plainTexts[i].length : 0),
      ),
    );
    _rawChapterLengths = rawChapterLengths ?? plainTexts.map((p) => p.length).toList();
    _allChapterContents = contents;
    _allChapterPlainTexts = plainTexts;
    _allChapterSentenceSpans = sentenceSpans ?? List.generate(contents.length, (_) => const []);
    _allChapterChunks = chunks ?? List.generate(contents.length, (i) => [contents[i]]);
    _allChapterChunkOffsets = chunkOffsets ?? List.generate(contents.length, (_) => const [0]);
    _chapterKeys = List.generate(contents.length, (i) => GlobalKey(debugLabel: 'mock-txt-chapter-$i'));
    _chapterChunkKeys.clear();
    _parsedCache.clear();
    for (int i = 0; i < contents.length; i++) {
      _parsedCache[i] = ParsedChapterArtifact(
        contentWithIndent: contents[i],
        plainText: i < plainTexts.length ? plainTexts[i] : '',
        sentenceSpans: i < _allChapterSentenceSpans.length ? _allChapterSentenceSpans[i] : const [],
        chunks: i < _allChapterChunks.length ? _allChapterChunks[i] : [contents[i]],
        chunkOffsets: i < _allChapterChunkOffsets.length ? _allChapterChunkOffsets[i] : const [0],
      );
    }
    final activeIdx = contents.isEmpty ? 0 : _currentChapterIndex.clamp(0, contents.length - 1);
    _currentContent = contents.isNotEmpty ? contents[activeIdx] : '';
    _currentPlainText = plainTexts.isNotEmpty ? plainTexts[activeIdx] : '';
    _sentenceSpans = _allChapterSentenceSpans.isNotEmpty ? _allChapterSentenceSpans[activeIdx] : const [];
    _isLoading = false;
  }

  int _chapterTextLength(int chapterIndex) {
    if (chapterIndex >= 0 && chapterIndex < _allChapterPlainTexts.length) {
      final parsedLen = _allChapterPlainTexts[chapterIndex].length;
      if (parsedLen > 0) return parsedLen;
    }
    if (chapterIndex >= 0 && chapterIndex < _rawChapterLengths.length) {
      return _rawChapterLengths[chapterIndex];
    }
    return 0;
  }

  double estimateScrollOffsetForChapter(int chapterIndex, [double progress = 0.0]) {
    return ContinuousScrollHelper.estimateScrollOffsetForChapter(
      chapterIndex: chapterIndex,
      progress: progress,
      chapterHeights: _chapterHeights,
      chapterCount: _chapters?.length ?? _rawChapterLengths.length,
      charLengthAt: (i) =>
          (i >= 0 && i < _rawChapterLengths.length) ? _rawChapterLengths[i] : 0,
      htmlAt: (i) =>
          (i >= 0 && i < _allChapterContents.length) ? _allChapterContents[i] : '',
    );
  }

  void scrollToChapter(int index) {
    _scrollToChapter(index);
  }

  void _scrollToChapter(int index) {
    if (index < 0 || _chapters == null || index >= _chapters!.length) return;
    invalidateScrollBounds();
    _currentChapterIndex = index;
    _chapterProgress = 0.0;
    if (!_scrollController.hasClients || _chapterKeys.isEmpty) {
      return;
    }
    _seekToChapterInContinuousMode(
      targetIndex: index,
      targetFraction: 0.0,
      targetCharOffset: null,
      fromRestore: false,
    );
  }

  void _seekToChapterInContinuousMode({
    required int targetIndex,
    required double targetFraction,
    required int? targetCharOffset,
    required bool fromRestore,
  }) {
    final seekGen = ++_scrollSeekGeneration;
    final restoreGen = fromRestore ? _restoreGeneration : null;
    if (fromRestore) {
      _isRestoringPosition = true;
    } else {
      _isProgrammaticScroll = true;
    }

    double? lowerBound;
    double? upperBound;
    bool didOneFrameSettleCheck = false;

    void finishSeek({required bool updateChapterInfo}) {
      if (seekGen != _scrollSeekGeneration) return;
      if (restoreGen != null && restoreGen != _restoreGeneration) return;

      if (fromRestore) {
        if (_scrollController.hasClients) {
          _lastScrollPosition = _scrollController.offset;
          book.scrollPosition = _lastScrollPosition;
        }
        _markRestoringPosition();
      } else {
        _isProgrammaticScroll = false;
        if (updateChapterInfo) {
          _currentChapterIndex = targetIndex;
          _chapterProgress = targetFraction.clamp(0.0, 1.0);
          if (targetIndex < _allChapterContents.length) {
            _currentContent = _allChapterContents[targetIndex];
            _currentPlainText = _allChapterPlainTexts[targetIndex];
            _sentenceSpans = _allChapterSentenceSpans[targetIndex];
          }
          if (_scrollController.hasClients) {
            _lastScrollPosition = _scrollController.offset;
            book.scrollPosition = _lastScrollPosition;
          }
          book.sectionIndex = targetIndex;
          notifyListeners();
          _scheduleBackgroundParsing();
          unawaited(repository.updateReadingProgress(
            book.id,
            sectionIndex: targetIndex,
            totalPages: _chapters?.length ?? 0,
            scrollPosition: _scrollController.hasClients ? _scrollController.offset : _lastScrollPosition,
          ));
        }
      }
    }

    void step(int attempt) {
      WidgetsBinding.instance.ensureVisualUpdate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (seekGen != _scrollSeekGeneration) {
          if (!fromRestore) _isProgrammaticScroll = false;
          return;
        }
        if (restoreGen != null && restoreGen != _restoreGeneration) {
          return;
        }
        if (!_scrollController.hasClients || targetIndex < 0 || targetIndex >= _chapterKeys.length) {
          if (!fromRestore) _isProgrammaticScroll = false;
          if (fromRestore) endModeTransition();
          return;
        }

        final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
        final currentOffset = _scrollController.offset;
        final maxExtent = _scrollController.position.maxScrollExtent;
        final viewportHeight = _scrollController.position.viewportDimension;
        final anchorY = currentOffset + _topReadingAnchorOffset(viewportHeight);

        final scan = ContinuousScrollHelper.scanMountedChapters(
          chapterKeys: _chapterKeys,
          scrollableTop: scrollableTop,
          currentOffset: currentOffset,
          anchorY: anchorY,
          onMeasure: recordChapterHeight,
        );

        final targetBox = _chapterKeys[targetIndex].currentContext?.findRenderObject() as RenderBox?;
        if (targetBox != null && targetBox.attached && targetBox.hasSize && targetBox.size.height > 0) {
          final chapterHeight = targetBox.size.height;
          recordChapterHeight(targetIndex, chapterHeight);
          final chapterTop = (targetBox.localToGlobal(Offset.zero).dy - scrollableTop) + currentOffset;

          final plainLen = _chapterTextLength(targetIndex);
          final chunkOffsets = (targetIndex < _allChapterChunkOffsets.length)
              ? _allChapterChunkOffsets[targetIndex]
              : const <int>[];
          final chunkKeys = _chapterChunkKeys[targetIndex];

          final idealOffset = ContinuousScrollHelper.resolveTargetOffsetInMountedChapter(
            chapterTop: chapterTop,
            chapterHeight: chapterHeight,
            targetCharOffset: targetCharOffset,
            targetFraction: targetFraction,
            viewportHeight: viewportHeight,
            plainTextLength: plainLen,
            chunkOffsets: chunkOffsets,
            chunkKeys: chunkKeys,
            scrollableTop: scrollableTop,
            currentOffset: currentOffset,
          );
          final clampedTarget = idealOffset.clamp(0.0, maxExtent);
          final delta = (currentOffset - clampedTarget).abs();

          if (delta > 1.5 && attempt < 40) {
            _scrollController.jumpTo(clampedTarget);
            step(attempt + 1);
            return;
          }

          if (!didOneFrameSettleCheck && attempt < 40) {
            didOneFrameSettleCheck = true;
            step(attempt + 1);
            return;
          }

          if (fromRestore) {
            final fraction = targetFraction.clamp(0.0, 1.0);
            _chapterProgress = fraction;
            if (targetCharOffset != null && targetCharOffset >= 0) {
              final span = _sentenceSpanForFraction(targetIndex, fraction);
              _lastReadingSentenceStart = plainLen > 0 ? targetCharOffset.clamp(0, plainLen - 1) : 0;
              _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
                  ? span.end
                  : (_lastReadingSentenceStart + 1).clamp(0, plainLen);
            }
          }
          invalidateScrollBounds();
          finishSeek(updateChapterInfo: !fromRestore);
          return;
        }

        if (attempt >= 40) {
          finishSeek(updateChapterInfo: !fromRestore);
          return;
        }

        final jump = ContinuousScrollHelper.computeNextUnmountedJump(
          targetIndex: targetIndex,
          targetFraction: targetFraction,
          chapterCount: _chapterKeys.length,
          currentOffset: currentOffset,
          maxExtent: maxExtent,
          viewportHeight: viewportHeight,
          scan: scan,
          lowerBound: lowerBound,
          upperBound: upperBound,
          chapterHeights: _chapterHeights,
          charLengthAt: (i) =>
              (i >= 0 && i < _rawChapterLengths.length) ? _rawChapterLengths[i] : 0,
          htmlAt: (i) =>
              (i >= 0 && i < _allChapterContents.length) ? _allChapterContents[i] : '',
        );

        lowerBound = jump.newLower;
        upperBound = jump.newUpper;

        if (jump.reachedEnd) {
          finishSeek(updateChapterInfo: !fromRestore);
          return;
        }

        if ((currentOffset - jump.nextOffset).abs() > 0.5) {
          _scrollController.jumpTo(jump.nextOffset);
        }
        step(attempt + 1);
      });
    }

    step(0);
  }

  void updateCurrentChapterFromScroll(BuildContext context, {bool force = false}) {
    _syncCurrentChapterFromScroll(force: force);
  }

  void _syncCurrentChapterFromScroll({bool force = false}) {
    if (_isTransitioningMode || _isProgrammaticScroll || _isRestoringPosition) return;
    if (_chapterKeys.isEmpty || !_scrollController.hasClients) return;

    final now = DateTime.now();
    if (!force && now.difference(_lastScrollCheckTime).inMilliseconds < 100) return;
    _lastScrollCheckTime = now;

    if (force) {
      invalidateScrollBounds();
    }

    final viewportTop = _scrollController.offset;
    final viewportHeight = _scrollController.position.viewportDimension;
    final anchorY = viewportTop + _topReadingAnchorOffset(viewportHeight);
    final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);

    if (_activeChapterBottom > _activeChapterTop &&
        anchorY >= _activeChapterTop &&
        anchorY < _activeChapterBottom &&
        _lastTrackedChapter == _currentChapterIndex) {
      final chapterHeight = _activeChapterBottom - _activeChapterTop;
      final textLen = _chapterTextLength(_currentChapterIndex);
      final chunkOffsets = (_currentChapterIndex >= 0 && _currentChapterIndex < _allChapterChunkOffsets.length)
          ? _allChapterChunkOffsets[_currentChapterIndex]
          : const <int>[];
      final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
        chapterIndex: _currentChapterIndex,
        chapterTop: _activeChapterTop,
        chapterHeight: chapterHeight,
        anchorY: anchorY,
        plainTextLength: textLen,
        chunkOffsets: chunkOffsets,
        chunkKeys: _chapterChunkKeys[_currentChapterIndex],
        scrollableTop: scrollableTop,
        currentOffset: viewportTop,
      );

      _chapterProgress = resolved.fraction;
      _lastScrollPosition = viewportTop;
      if (textLen > 0) {
        final span = _sentenceSpanForFraction(_currentChapterIndex, resolved.fraction);
        final isParsed = _currentChapterIndex < _allChapterPlainTexts.length &&
            _allChapterPlainTexts[_currentChapterIndex].isNotEmpty;
        final rawChar = resolved.charOffset >= 0
            ? resolved.charOffset
            : (isParsed ? span.start : (resolved.fraction * (textLen - 1)).round());
        _lastReadingSentenceStart = rawChar.clamp(0, textLen - 1);
        _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
            ? span.end
            : (_lastReadingSentenceStart + 1).clamp(0, textLen);
      } else {
        _lastReadingSentenceStart = -1;
        _lastReadingSentenceEnd = -1;
      }
      book.scrollPosition = _lastScrollPosition;
      book.lastReadingSentenceStart = _lastReadingSentenceStart;
      book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
      return;
    }

    final scan = ContinuousScrollHelper.scanMountedChapters(
      chapterKeys: _chapterKeys,
      scrollableTop: scrollableTop,
      currentOffset: viewportTop,
      anchorY: anchorY,
      onMeasure: recordChapterHeight,
    );

    final visibleChapter = scan.chapterAtAnchor;
    if (visibleChapter == null ||
        visibleChapter < 0 ||
        visibleChapter >= _allChapterContents.length) {
      return;
    }

    if (scan.anchorChapterHeight > 0) {
      _activeChapterTop = scan.anchorChapterTop;
      _activeChapterBottom = scan.anchorChapterTop + scan.anchorChapterHeight;
      _lastTrackedChapter = visibleChapter;
    }

    final textLen = _chapterTextLength(visibleChapter);
    final chunkOffsets = (visibleChapter < _allChapterChunkOffsets.length)
        ? _allChapterChunkOffsets[visibleChapter]
        : const <int>[];
    final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
      chapterIndex: visibleChapter,
      chapterTop: scan.anchorChapterTop,
      chapterHeight: scan.anchorChapterHeight,
      anchorY: anchorY,
      plainTextLength: textLen,
      chunkOffsets: chunkOffsets,
      chunkKeys: _chapterChunkKeys[visibleChapter],
      scrollableTop: scrollableTop,
      currentOffset: viewportTop,
    );

    _chapterProgress = resolved.fraction;
    if (textLen > 0) {
      final span = _sentenceSpanForFraction(visibleChapter, resolved.fraction);
      final isParsed = visibleChapter < _allChapterPlainTexts.length &&
          _allChapterPlainTexts[visibleChapter].isNotEmpty;
      final rawChar = resolved.charOffset >= 0
          ? resolved.charOffset
          : (isParsed ? span.start : (resolved.fraction * (textLen - 1)).round());
      _lastReadingSentenceStart = rawChar.clamp(0, textLen - 1);
      _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
          ? span.end
          : (_lastReadingSentenceStart + 1).clamp(0, textLen);
    } else {
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
    }
    _lastScrollPosition = viewportTop;
    book.sectionIndex = visibleChapter;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    if (visibleChapter != _currentChapterIndex) {
      _currentChapterIndex = visibleChapter;
      _currentContent = _allChapterContents[visibleChapter];
      _currentPlainText = _allChapterPlainTexts[visibleChapter];
      _sentenceSpans = _allChapterSentenceSpans[visibleChapter];
      notifyListeners();
      _scheduleBackgroundParsing();

      unawaited(repository.updateReadingProgress(
        book.id,
        sectionIndex: visibleChapter,
        totalPages: _chapters?.length ?? 0,
        scrollPosition: _lastScrollPosition,
        lastReadingSentenceStart: _lastReadingSentenceStart,
        lastReadingSentenceEnd: _lastReadingSentenceEnd,
      ));
    }
  }

  ({int charOffset, double fraction})? _resolveAnchorInChapter(int chapterIndex) {
    if (!_scrollController.hasClients) return null;
    if (chapterIndex < 0 || chapterIndex >= _chapterKeys.length) return null;

    final key = _chapterKeys[chapterIndex];
    final renderBox = key.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.attached || !renderBox.hasSize || renderBox.size.height <= 0) {
      return null;
    }

    try {
      recordChapterHeight(chapterIndex, renderBox.size.height);
      final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
      final viewportHeight = _scrollController.position.viewportDimension;
      final currentOffset = _scrollController.offset;
      final anchorY = currentOffset + _topReadingAnchorOffset(viewportHeight);
      final chapterTop = currentOffset + (renderBox.localToGlobal(Offset.zero).dy - scrollableTop);
      final textLen = _chapterTextLength(chapterIndex);
      final chunkOffsets = (chapterIndex < _allChapterChunkOffsets.length)
          ? _allChapterChunkOffsets[chapterIndex]
          : const <int>[];
      return ContinuousScrollHelper.resolveAnchorPositionInChapter(
        chapterIndex: chapterIndex,
        chapterTop: chapterTop,
        chapterHeight: renderBox.size.height,
        anchorY: anchorY,
        plainTextLength: textLen,
        chunkOffsets: chunkOffsets,
        chunkKeys: _chapterChunkKeys[chapterIndex],
        scrollableTop: scrollableTop,
        currentOffset: currentOffset,
      );
    } catch (_) {
      return null;
    }
  }

  SentenceSpan _sentenceSpanForFraction(int chapterIndex, double fraction) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterPlainTexts.length) return const SentenceSpan(0, 0);
    final text = _allChapterPlainTexts[chapterIndex];
    if (text.trim().isEmpty) return SentenceSpan(0, text.length);
    final maxIndex = text.length - 1;
    final approxIndex = maxIndex <= 0 ? 0 : (fraction * maxIndex).round().clamp(0, maxIndex);
    final spans = (chapterIndex < _allChapterSentenceSpans.length)
        ? _allChapterSentenceSpans[chapterIndex]
        : const <SentenceSpan>[];
    return sentenceForOffset(spans, approxIndex) ?? SentenceSpan(0, text.length);
  }

  void _markRestoringPosition() {
    _isRestoringPosition = true;
    final generation = ++_restoreGeneration;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_restoreGeneration == generation) {
        _isRestoringPosition = false;
        _isTransitioningMode = false;
        notifyListeners();
      }
    });
  }

  void restoreReadingPosition(ReadingMode mode) {
    final isPaged = mode == ReadingMode.vertical || mode == ReadingMode.leftToRight;
    if (isPaged) {
      endModeTransition();
    } else {
      _restoreContinuousPosition();
    }
  }

  void _restoreContinuousPosition() {
    if (!_scrollController.hasClients || _chapterKeys.isEmpty) {
      endModeTransition();
      return;
    }

    final chapterIndex = _currentChapterIndex.clamp(0, _chapterKeys.length - 1);
    final rawAnchor = _lastReadingSentenceStart;
    final targetCharOffset = rawAnchor >= 0 ? rawAnchor : null;
    final fraction = targetCharOffset != null
        ? _fractionForTextOffset(chapterIndex, targetCharOffset)
        : _chapterProgress.clamp(0.0, 1.0);

    if (chapterIndex == 0 && (targetCharOffset == null || targetCharOffset <= 0) && fraction <= 0.0) {
      invalidateScrollBounds();
      _isRestoringPosition = true;
      _restoreGeneration++;
      if (_scrollController.offset > 0.0) {
        _scrollController.jumpTo(0.0);
      }
      _lastScrollPosition = _scrollController.offset;
      book.scrollPosition = _lastScrollPosition;
      _markRestoringPosition();
      return;
    }

    _restoreGeneration++;
    _seekToChapterInContinuousMode(
      targetIndex: chapterIndex,
      targetFraction: fraction,
      targetCharOffset: targetCharOffset,
      fromRestore: true,
    );
  }

  void saveReadingPositionForMode(ReadingMode mode, {bool refreshChapter = true, BuildContext? context}) {
    final isPaged = mode == ReadingMode.vertical || mode == ReadingMode.leftToRight;
    if (isPaged) {
      if (_currentChapterIndex < 0 || _currentChapterIndex >= (_chapters?.length ?? 0)) {
        return;
      }
      final anchor = _activePageStartCharOffset >= 0
          ? _activePageStartCharOffset
          : _lastReadingSentenceStart;
      final textLen = _chapterTextLength(_currentChapterIndex);
      if (anchor >= 0) {
        // Clamp strictly < textLen so TxtPagedViewer's savedStart < endCharOffset matches reliably
        _lastReadingSentenceStart = textLen > 0 ? anchor.clamp(0, textLen - 1) : 0;
        _chapterProgress = _fractionForTextOffset(_currentChapterIndex, _lastReadingSentenceStart);
        final span = _sentenceSpanForFraction(_currentChapterIndex, _chapterProgress);
        _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
            ? span.end
            : (_lastReadingSentenceStart + 1).clamp(0, textLen);
      } else {
        _chapterProgress = _chapterProgress.clamp(0.0, 1.0);
        if (textLen <= 0) {
          _lastReadingSentenceStart = -1;
          _lastReadingSentenceEnd = -1;
        }
      }
      _lastScrollPosition = estimateScrollOffsetForChapter(_currentChapterIndex, _chapterProgress);
      book.sectionIndex = _currentChapterIndex;
      book.scrollPosition = _lastScrollPosition;
      book.lastReadingSentenceStart = _lastReadingSentenceStart;
      book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

      unawaited(repository.updateReadingProgress(
        book.id,
        sectionIndex: _currentChapterIndex,
        totalPages: _chapters?.length ?? 0,
        scrollPosition: _lastScrollPosition,
        lastReadingSentenceStart: _lastReadingSentenceStart,
        lastReadingSentenceEnd: _lastReadingSentenceEnd,
      ));
      return;
    }

    if (!_scrollController.hasClients) return;
    if (refreshChapter) {
      _syncCurrentChapterFromScroll(force: true);
    }
    if (_isTransitioningMode || _isRestoringPosition || _isProgrammaticScroll) return;
    if (_currentChapterIndex < 0 || _currentChapterIndex >= (_chapters?.length ?? 0)) {
      return;
    }

    final resolved = _resolveAnchorInChapter(_currentChapterIndex);
    final fraction = resolved?.fraction ?? _chapterProgress.clamp(0.0, 1.0);
    _chapterProgress = fraction;
    _lastScrollPosition = _scrollController.offset;

    final textLen = _chapterTextLength(_currentChapterIndex);
    if (textLen <= 0) {
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
    } else {
      final span = _sentenceSpanForFraction(_currentChapterIndex, fraction);
      final isParsed = _currentChapterIndex < _allChapterPlainTexts.length &&
          _allChapterPlainTexts[_currentChapterIndex].isNotEmpty;
      final rawChar = (resolved != null && resolved.charOffset >= 0)
          ? resolved.charOffset
          : (isParsed ? span.start : (fraction * (textLen - 1)).round());
      _lastReadingSentenceStart = rawChar.clamp(0, textLen - 1);
      _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
          ? span.end
          : (_lastReadingSentenceStart + 1).clamp(0, textLen);
    }

    book.sectionIndex = _currentChapterIndex;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: _currentChapterIndex,
      totalPages: _chapters?.length ?? 0,
      scrollPosition: _lastScrollPosition,
      lastReadingSentenceStart: _lastReadingSentenceStart,
      lastReadingSentenceEnd: _lastReadingSentenceEnd,
    ));
  }

  int _readingAnchorOffset() {
    return _lastReadingSentenceStart >= 0 ? _lastReadingSentenceStart : -1;
  }

  double _fractionForTextOffset(int chapterIndex, int textOffset) {
    final total = _chapterTextLength(chapterIndex);
    if (total <= 0) return 0.0;
    final maxIndex = total - 1;
    if (maxIndex <= 0) return 0.0;
    return textOffset.clamp(0, maxIndex) / maxIndex;
  }

  void setChapterIndex(int index, {bool userInitiated = false}) {
    if (index < 0 || _chapters == null || index >= _chapters!.length) return;
    final changed = _currentChapterIndex != index;
    _currentChapterIndex = index;
    if (index < _allChapterContents.length) {
      _currentContent = _allChapterContents[index];
      _currentPlainText = _allChapterPlainTexts[index];
      _sentenceSpans = _allChapterSentenceSpans[index];
    }
    notifyListeners();
    if (changed) {
      _scheduleBackgroundParsing();
    }
  }

  Future<void> loadChapter(int index, {bool userInitiated = false}) async {
    if (index < 0 || _chapters == null || index >= _chapters!.length) return;
    resetActivePageBounds();
    invalidateScrollBounds();

    if (userInitiated) {
      _scrollSeekGeneration++;
    }
    _chapterProgress = 0.0;
    _currentChapterIndex = index;
    if (index < _allChapterContents.length) {
      _currentContent = _allChapterContents[index];
      _currentPlainText = _allChapterPlainTexts[index];
      _sentenceSpans = _allChapterSentenceSpans[index];
    }

    final textLen = _chapterTextLength(index);
    if (_currentPlainText.trim().isNotEmpty) {
      final firstSpan = _sentenceSpans.isNotEmpty
          ? _sentenceSpans.first
          : SentenceSpan(0, _currentPlainText.length);
      _lastReadingSentenceStart = firstSpan.start;
      _lastReadingSentenceEnd = firstSpan.end;
    } else if (textLen > 0) {
      _lastReadingSentenceStart = 0;
      _lastReadingSentenceEnd = 1.clamp(0, textLen);
    } else {
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
    }

    _lastScrollPosition = estimateScrollOffsetForChapter(index, 0.0);
    book.sectionIndex = index;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    notifyListeners();
    _scheduleBackgroundParsing();

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: index,
      totalPages: _chapters!.length,
      scrollPosition: _lastScrollPosition,
      lastReadingSentenceStart: _lastReadingSentenceStart,
      lastReadingSentenceEnd: _lastReadingSentenceEnd,
    ));

    if (userInitiated && _chapterKeys.isNotEmpty && _scrollController.hasClients) {
      _scrollToChapter(index);
    }

    if (!_parsedCache.containsKey(index)) {
      await ensureChapterParsed(index);
      if (_currentChapterIndex == index) {
        if (index < _allChapterContents.length) {
          _currentContent = _allChapterContents[index];
          _currentPlainText = _allChapterPlainTexts[index];
          _sentenceSpans = _allChapterSentenceSpans[index];
        }
        if (_chapterProgress == 0.0 && _currentPlainText.trim().isNotEmpty) {
          final firstSpan = _sentenceSpans.isNotEmpty
              ? _sentenceSpans.first
              : SentenceSpan(0, _currentPlainText.length);
          _lastReadingSentenceStart = firstSpan.start;
          _lastReadingSentenceEnd = firstSpan.end;
          book.lastReadingSentenceStart = _lastReadingSentenceStart;
          book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
        }
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _backgroundParsingEpoch++;
    _scrollSeekGeneration++;
    _chapterChunkKeys.clear();
    _chapterHeights.clear();
    _scrollController.dispose();
    final resolved = _resolvedFile;
    if (resolved != null) {
      _resolvedFile = null;
      unawaited(BookFileResolver().release(resolved));
    }
    super.dispose();
  }
}
