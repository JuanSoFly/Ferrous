import 'dart:async';
import 'dart:io';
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
import 'package:html/dom.dart' as dom;
import 'package:path_provider/path_provider.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/core/utils/html_defragmenter.dart';
import 'package:ferrous/core/utils/xml_html_normalizer.dart';
import 'package:ferrous/src/rust/api/covers.dart' as covers_api;
import 'package:ferrous/src/rust/api/mobi.dart' as rust_mobi;
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/core/utils/dom_chunker.dart';
import 'package:ferrous/core/utils/css_rule_resolver.dart';
import 'package:ferrous/core/utils/table_dom_normalizer.dart';
import 'continuous_scroll_helper.dart';
import 'reader_mode_controller.dart';

class MobiChapterInfo {
  final String? title;
  MobiChapterInfo({this.title});
  // ignore: non_constant_identifier_names
  String? get Title => title;
}

class ParsedMobiBook {
  final List<MobiChapterInfo> chapters;
  final List<String> contents;
  final List<String> plainTexts;
  final List<List<SentenceSpan>> sentenceSpans;
  final List<List<String>> chapterChunks;
  final List<List<int>> chapterChunkOffsets;
  final List<String> chapterCss;
  final List<Map<String, ResolvedCssRule>> chapterCssRules;

  ParsedMobiBook({
    required this.chapters,
    required this.contents,
    required this.plainTexts,
    required this.sentenceSpans,
    this.chapterChunks = const [],
    this.chapterChunkOffsets = const [],
    this.chapterCss = const [],
    this.chapterCssRules = const [],
  });
}

class _ParsedMobiChapterArtifact {
  final String title;
  final String fullDocumentHtml;
  final String plainText;
  final List<SentenceSpan> sentenceSpans;
  final List<String> chunks;
  final List<int> chunkOffsets;
  final String cssStr;
  final Map<String, ResolvedCssRule> cssRules;

  const _ParsedMobiChapterArtifact({
    required this.title,
    required this.fullDocumentHtml,
    required this.plainText,
    required this.sentenceSpans,
    required this.chunks,
    required this.chunkOffsets,
    required this.cssStr,
    required this.cssRules,
  });
}

class _MobiStage1Params {
  final List<rust_mobi.MobiChapter> rawChapters;
  final int targetChapter;
  const _MobiStage1Params({
    required this.rawChapters,
    required this.targetChapter,
  });
}

class _MobiStage1Result {
  final List<MobiChapterInfo> chapters;
  final List<String> rawHtmls;
  final int parsedTargetIndex;
  final _ParsedMobiChapterArtifact parsedTarget;

  const _MobiStage1Result({
    required this.chapters,
    required this.rawHtmls,
    required this.parsedTargetIndex,
    required this.parsedTarget,
  });
}

class _MobiBatchParseParams {
  final Map<int, ({String rawHtml, String title})> items;
  final bool computeSentences;
  const _MobiBatchParseParams({
    required this.items,
    this.computeSentences = false,
  });
}

class MobiChapterController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;
  final AnnotationPreviewJump? previewJump;

  MobiChapterController({
    required this.book,
    required this.repository,
    this.previewJump,
  }) : _scrollController = ScrollController(initialScrollOffset: 0.0),
       _lastReadingSentenceStart = book.lastReadingSentenceStart,
       _lastReadingSentenceEnd = book.lastReadingSentenceEnd,
       _lastScrollPosition = book.scrollPosition;

  List<MobiChapterInfo>? _chapters;
  List<String> _rawChapterHtmls = const [];
  List<bool> _parsedChapterFlags = const [];
  final Set<int> _inFlightChapterParses = {};
  int _backgroundParseEpoch = 0;
  Directory? _retainedMediaDir;
  String? _retainedMediaKey;
  bool _isExtractingMedia = false;
  bool _pendingCleanupAfterExtraction = false;
  bool _isDisposed = false;

  List<String> _allChapterContents = const [];
  List<String> _allChapterPlainTexts = const [];
  List<List<SentenceSpan>> _allChapterSentenceSpans = const [];
  List<List<String>> _allChapterChunks = const [];
  List<List<int>> _allChapterChunkOffsets = const [];
  List<String> _allChapterCss = const [];
  List<Map<String, ResolvedCssRule>> _allChapterCssRules = const [];
  List<GlobalKey> _chapterKeys = const [];
  int _currentChapterIndex = 0;
  String? _currentContent;
  String _currentPlainText = '';
  List<SentenceSpan> _sentenceSpans = const [];
  bool _isLoading = true;
  String? _error;

  ScrollController _scrollController;
  int _scrollEpoch = 0;
  int _continuousAnchorChapter = 0;
  int _continuousAnchorChunk = 0;
  bool _isCenteredContinuousActive = false;
  ContinuousChunkPlan? _cachedChunkPlan;
  bool _isTransitioningMode = false;
  double _chapterProgress = 0.0;
  final Map<int, double> _chapterHeights = {};
  final Map<int, List<GlobalKey>> _chapterChunkKeys = {};
  final Map<int, ScrollController> _chapterScrollControllers = {};
  final Map<int, double> _chapterScrollOffsets = {};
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

  // Trackers from book model
  int _lastReadingSentenceStart;
  int _lastReadingSentenceEnd;
  double _lastScrollPosition;

  // Getters
  Directory? get mediaCacheDirectory => _retainedMediaDir;
  List<MobiChapterInfo>? get chapters => _chapters;
  List<String> get allChapterContents => _allChapterContents;
  List<String> get allChapterPlainTexts => _allChapterPlainTexts;
  List<List<String>> get allChapterChunks => _allChapterChunks;
  List<List<int>> get allChapterChunkOffsets => _allChapterChunkOffsets;
  List<String> get allChapterCss => _allChapterCss;
  List<Map<String, ResolvedCssRule>> get allChapterCssRules => _allChapterCssRules;

  Map<String, ResolvedCssRule> getCssRulesForChapter(int chapterIndex) {
    if (chapterIndex >= 0 && chapterIndex < _allChapterCssRules.length) {
      return _allChapterCssRules[chapterIndex];
    }
    return const <String, ResolvedCssRule>{};
  }
  List<GlobalKey> get chapterKeys => _chapterKeys;
  int get currentChapterIndex => _currentChapterIndex;
  String? get currentContent => _currentContent;
  String get currentPlainText => _currentPlainText;
  List<SentenceSpan> get sentenceSpans {
    if (_sentenceSpans.isEmpty && _currentPlainText.isNotEmpty) {
      return getSentenceSpansForChapter(_currentChapterIndex);
    }
    return _sentenceSpans;
  }
  bool get isLoading => _isLoading;
  String? get error => _error;
  ScrollController get scrollController => _scrollController;
  int get scrollEpoch => _scrollEpoch;
  int get continuousAnchorChapter => _continuousAnchorChapter;
  int get continuousAnchorChunk => _continuousAnchorChunk;
  bool get isCenteredContinuousActive => _isCenteredContinuousActive;

  void setCenteredContinuousActive(bool active) {
    _isCenteredContinuousActive = active;
  }

  void _invalidateChunkPlan() {
    _cachedChunkPlan = null;
  }

  ContinuousChunkPlan get continuousChunkPlan {
    final existing = _cachedChunkPlan;
    if (existing != null) return existing;
    final chapterCount = _chapters?.length ?? _allChapterContents.length;
    final counts = List<int>.generate(chapterCount, (i) {
      if (i < _allChapterChunks.length && _allChapterChunks[i].isNotEmpty) {
        return _allChapterChunks[i].length;
      }
      return 1;
    }, growable: false);
    final plan = ContinuousChunkPlan(
      chapterChunkCounts: counts,
      anchorChapter: _continuousAnchorChapter,
      anchorChunk: _continuousAnchorChunk,
    );
    _cachedChunkPlan = plan;
    return plan;
  }

  bool isChapterParsed(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= _parsedChapterFlags.length) {
      return true;
    }
    return _parsedChapterFlags[chapterIndex];
  }

  List<SentenceSpan> getSentenceSpansForChapter(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterSentenceSpans.length) {
      return const [];
    }
    var spans = _allChapterSentenceSpans[chapterIndex];
    if (spans.isEmpty &&
        chapterIndex < _allChapterPlainTexts.length &&
        _allChapterPlainTexts[chapterIndex].isNotEmpty) {
      spans = splitIntoSentences(_allChapterPlainTexts[chapterIndex]);
      _allChapterSentenceSpans[chapterIndex] = spans;
      if (chapterIndex == _currentChapterIndex) {
        _sentenceSpans = spans;
      }
    }
    return spans;
  }

  int? findMountedChunkChapterAtGlobalPosition(Offset globalPosition) {
    for (final entry in _chapterChunkKeys.entries) {
      for (final key in entry.value) {
        final box = key.currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (rect.contains(globalPosition)) {
          return entry.key;
        }
      }
    }
    return null;
  }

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
    unawaited(loadMobi());
  }

  /// Resolves the MOBI media cache directory mirroring Rust `get_app_media_dir`,
  /// ensuring `mediaCacheDirectory` matches the extracted path even when a legacy
  /// `<systemTemp>/ferrous_mobi_media/<hash>` folder exists.
  @visibleForTesting
  static Future<Directory?> resolveMobiMediaDirectory(
    String bookPath, {
    String? cacheDir,
  }) async {
    final trimmedCacheDir = cacheDir?.trim();
    if (trimmedCacheDir != null && trimmedCacheDir.isNotEmpty) {
      final mobiMediaHash = AppCacheService.mobiHash(bookPath);
      return Directory('$trimmedCacheDir/mobi_media/$mobiMediaHash');
    }
    return AppCacheService.getMobiMediaDirForPath(bookPath);
  }

  Future<void> loadMobi() async {
    await measureAsync('mobi_load_document', () async {
      try {
        final resolver = BookFileResolver();
        final resolved = await resolver.resolve(book);
        _resolvedFile = resolved;
        if (_isDisposed) {
          _releaseResolvedAndMedia();
          return;
        }
        final mobiMediaHash = AppCacheService.mobiHash(resolved.path);
        String? cacheDir;
        try {
          final tempDir = await getTemporaryDirectory();
          cacheDir = tempDir.path;
        } catch (_) {}
        final mediaDir = await resolveMobiMediaDirectory(
          resolved.path,
          cacheDir: cacheDir,
        );
        _retainedMediaKey = 'mobi_$mobiMediaHash';
        _retainedMediaDir = mediaDir;
        BookFileResolver.retainMedia(_retainedMediaKey!, dir: mediaDir);

        if (_isDisposed) {
          _releaseResolvedAndMedia();
          return;
        }

        // Fetch chapters from Rust backend using platform temp cache directory
        _isExtractingMedia = true;
        final List<rust_mobi.MobiChapter> rustChapters;
        try {
          rustChapters = await rust_mobi.getMobiChapters(
            path: resolved.path,
            cacheDir: cacheDir,
          );
        } finally {
          _isExtractingMedia = false;
          if (_pendingCleanupAfterExtraction || _isDisposed) {
            _pendingCleanupAfterExtraction = false;
            _releaseResolvedAndMedia();
          }
        }
        if (_isDisposed) return;

        // Defer metadata healing to post-frame background (avoids 2 blocking full-file reads before Frame 1)
        if (book.author == 'Unknown Author' || book.title.isEmpty) {
          unawaited(() async {
            try {
              final realTitle = await rust_mobi.getMobiTitle(path: resolved.path);
              final realAuthor = await rust_mobi.getMobiAuthor(path: resolved.path);
              final updatedTitle = (realTitle.isNotEmpty && realTitle != 'Unknown Title') ? realTitle : book.title;
              final updatedAuthor = (realAuthor.isNotEmpty && realAuthor != 'Unknown Author') ? realAuthor : book.author;
              if (updatedTitle != book.title || updatedAuthor != book.author) {
                await repository.updateBook(book.copyWith(title: updatedTitle, author: updatedAuthor));
              }
            } catch (_) {}
          }());
        }

        // If the book does not have an existing cover file, extract in background
        final currentCover = book.coverPath;
        if (currentCover == null || currentCover.isEmpty || !File(currentCover).existsSync()) {
          unawaited(() async {
            try {
              final appDir = await getApplicationDocumentsDirectory();
              final coversDir = Directory('${appDir.path}/covers');
              if (!await coversDir.exists()) {
                await coversDir.create(recursive: true);
              }
              final coverPath = '${coversDir.path}/${book.id}.png';
              await covers_api.extractCover(bookPath: resolved.path, savePath: coverPath);
              if (await File(coverPath).exists()) {
                await repository.updateCoverPath(book.id, coverPath);
                if (!_isDisposed) {
                  notifyListeners();
                }
              }
            } catch (_) {}
          }());
        }

        if (rustChapters.isEmpty) {
          DiagnosticLogger.instance.log('MOBI', 'No sections found in MOBI', level: LogLevel.error);
          _error = "No sections found in MOBI";
          _isLoading = false;
          notifyListeners();
          return;
        }

        // Stage 1: Parse ONLY targetChapter in background isolate for fast Frame 1
        final stage1 = await compute(
          _parseMobiStage1Isolated,
          _MobiStage1Params(
            rawChapters: rustChapters,
            targetChapter: _currentChapterIndex,
          ),
        );

        final total = stage1.chapters.length;
        final safeIndex = stage1.parsedTargetIndex.clamp(0, total - 1);
        _currentChapterIndex = safeIndex;

        _chapters = List<MobiChapterInfo>.from(stage1.chapters);
        _rawChapterHtmls = List<String>.from(stage1.rawHtmls);
        _parsedChapterFlags = List<bool>.filled(total, false);
        _inFlightChapterParses.clear();

        _allChapterContents = List<String>.from(stage1.rawHtmls);
        _allChapterPlainTexts = List<String>.filled(total, '');
        _allChapterSentenceSpans = List<List<SentenceSpan>>.filled(total, const []);
        _allChapterChunks = List<List<String>>.generate(total, (i) => [stage1.rawHtmls[i]]);
        _allChapterChunkOffsets = List<List<int>>.generate(total, (_) => const [0]);
        _allChapterCss = List<String>.filled(total, _mobiCss);
        _allChapterCssRules = List<Map<String, ResolvedCssRule>>.filled(
          total,
          stage1.parsedTarget.cssRules,
        );
        _chapterKeys = List.generate(total, (_) => GlobalKey());
        _chapterChunkKeys.clear();

        _applyParsedMobiChapter(safeIndex, stage1.parsedTarget);
        _currentContent = _allChapterContents[safeIndex];
        _currentPlainText = _allChapterPlainTexts[safeIndex];
        _sentenceSpans = getSentenceSpansForChapter(safeIndex);

        if (previewJump != null && previewJump!.targetText.isNotEmpty) {
          final resolvedJump = resolveAnnotationOffset(
            _currentPlainText,
            previewJump!.targetOffset,
            previewJump!.targetText,
          );
          _lastReadingSentenceStart = resolvedJump.start;
          _lastReadingSentenceEnd = resolvedJump.end;
          _lastScrollPosition = 0.0;
          book.lastReadingSentenceStart = resolvedJump.start;
          book.lastReadingSentenceEnd = resolvedJump.end;
          book.scrollPosition = 0.0;
        }
        final anchor = _readingAnchorOffset();
        _chapterProgress = anchor >= 0 ? _fractionForTextOffset(_currentChapterIndex, anchor) : 0.0;

        _continuousAnchorChapter = safeIndex;
        _continuousAnchorChunk = ContinuousChunkPlan.findChunkIndexForCharOffset(
          _allChapterChunkOffsets[safeIndex],
          anchor >= 0 ? anchor : 0,
        );
        _invalidateChunkPlan();

        _isLoading = false;
        notifyListeners();

        // Stage 2: warm adjacent chapters first, then remaining chapters in background batches
        _scheduleBackgroundMobiParsing(safeIndex);
      } catch (e, stack) {
        DiagnosticLogger.instance.logError('MOBI', e, stack);
        if (_isDisposed) {
          _releaseResolvedAndMedia();
          return;
        }
        _error = e.toString();
        _isLoading = false;
        notifyListeners();
      }
    }, metadata: {'book_id': book.id});
  }

  static const String _mobiCss =
      '.ferrous-attribution { text-align: right; font-style: italic; margin-right: 2em; margin-bottom: 1em; }\n'
      '.ferrous-blockquote { margin-left: 2em; margin-right: 2em; font-style: italic; }';

  void _applyParsedMobiChapter(int index, _ParsedMobiChapterArtifact artifact) {
    if (index < 0 || index >= _allChapterContents.length) return;
    if (_chapters != null && index < _chapters!.length && artifact.title.isNotEmpty) {
      _chapters![index] = MobiChapterInfo(title: artifact.title);
    }
    _parsedChapterFlags[index] = true;
    _allChapterContents[index] = artifact.fullDocumentHtml;
    _allChapterPlainTexts[index] = artifact.plainText;
    _allChapterSentenceSpans[index] = artifact.sentenceSpans;
    _allChapterChunks[index] = artifact.chunks;
    _allChapterChunkOffsets[index] = artifact.chunkOffsets;
    _allChapterCss[index] = artifact.cssStr;
    _allChapterCssRules[index] = artifact.cssRules;
    _invalidateChunkPlan();

    if (index == _currentChapterIndex) {
      _currentContent = artifact.fullDocumentHtml;
      _currentPlainText = artifact.plainText;
      if (artifact.sentenceSpans.isNotEmpty) {
        _sentenceSpans = artifact.sentenceSpans;
      }
    }
  }

  void ensureChapterPrefetched(int chapterIndex) {
    final total = _rawChapterHtmls.length;
    if (total == 0) return;
    final candidates = <int>[
      chapterIndex,
      if (chapterIndex - 1 >= 0) chapterIndex - 1,
      if (chapterIndex + 1 < total) chapterIndex + 1,
    ];
    for (final idx in candidates) {
      if (!isChapterParsed(idx) && !_inFlightChapterParses.contains(idx)) {
        unawaited(ensureChapterParsed(idx));
      }
    }
  }

  Future<void> ensureChapterParsed(int index) async {
    if (_isDisposed) return;
    final total = _rawChapterHtmls.length;
    if (index < 0 || index >= total) return;
    if (isChapterParsed(index) || _inFlightChapterParses.contains(index)) return;
    _inFlightChapterParses.add(index);

    try {
      final parsedMap = await compute(
        _parseMobiChapterBatchIsolated,
        _MobiBatchParseParams(
          items: {
            index: (
              rawHtml: _rawChapterHtmls[index],
              title: (_chapters != null && index < _chapters!.length)
                  ? (_chapters![index].title ?? '')
                  : '',
            ),
          },
          computeSentences: index == _currentChapterIndex,
        ),
      );
      if (_isDisposed) return;
      final artifact = parsedMap[index];
      if (artifact != null) {
        _applyParsedMobiChapter(index, artifact);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Failed on-demand MOBI parse for chapter $index: $e');
    } finally {
      _inFlightChapterParses.remove(index);
    }
  }

  void _scheduleBackgroundMobiParsing(int targetIndex) {
    final epoch = ++_backgroundParseEpoch;
    final total = _rawChapterHtmls.length;
    if (total <= 1) return;

    unawaited(() async {
      final order = <int>[];
      if (targetIndex + 1 < total) order.add(targetIndex + 1);
      if (targetIndex - 1 >= 0) order.add(targetIndex - 1);
      for (int delta = 2; delta < total; delta++) {
        if (targetIndex + delta < total) order.add(targetIndex + delta);
        if (targetIndex - delta >= 0) order.add(targetIndex - delta);
      }

      const batchSize = 5;
      for (int i = 0; i < order.length; i += batchSize) {
        if (i > 0) {
          await Future.delayed(const Duration(milliseconds: 24));
        }
        if (epoch != _backgroundParseEpoch) return;

        final batchItems = <int, ({String rawHtml, String title})>{};
        final end = math.min(i + batchSize, order.length);
        for (int j = i; j < end; j++) {
          final idx = order[j];
          if (!isChapterParsed(idx) && !_inFlightChapterParses.contains(idx)) {
            _inFlightChapterParses.add(idx);
            batchItems[idx] = (
              rawHtml: _rawChapterHtmls[idx],
              title: (_chapters != null && idx < _chapters!.length)
                  ? (_chapters![idx].title ?? '')
                  : '',
            );
          }
        }
        if (batchItems.isEmpty) continue;

        try {
          final parsedBatch = await compute(
            _parseMobiChapterBatchIsolated,
            _MobiBatchParseParams(items: batchItems, computeSentences: false),
          );
          for (final idx in batchItems.keys) {
            _inFlightChapterParses.remove(idx);
          }
          if (epoch != _backgroundParseEpoch) return;
          if (parsedBatch.isNotEmpty) {
            for (final entry in parsedBatch.entries) {
              _applyParsedMobiChapter(entry.key, entry.value);
            }
            notifyListeners();
          }
        } catch (_) {
          for (final idx in batchItems.keys) {
            _inFlightChapterParses.remove(idx);
          }
        }
      }
    }());
  }

  static _ParsedMobiChapterArtifact _parseSingleMobiChapter({
    required int chapterIndex,
    required String rawHtml,
    required String initialTitle,
    required Map<String, ResolvedCssRule> mobiRules,
    required bool computeSentences,
  }) {
    var title = initialTitle.trim();
    var cleanContent = sanitizeMobiSpecialTags(rawHtml);
    cleanContent = XmlHtmlNormalizer.normalizeXmlSelfClosingTags(cleanContent);

    final doc = html_parser.parse(cleanContent);
    TableDomNormalizer.normalize(doc.body ?? doc.documentElement, mobiRules);
    HtmlDefragmenter.defragmentDocument(doc);
    if (title.isEmpty) {
      final heading = doc.querySelector('h1, h2, h3, h4, title')?.text.trim();
      if (heading != null && heading.isNotEmpty) {
        title = heading;
      } else {
        title = 'Section ${chapterIndex + 1}';
      }
    }

    final body = doc.body ?? doc.documentElement;
    if (body != null) {
      for (final el in body.querySelectorAll('p, div, blockquote')) {
        if (TableDomNormalizer.isInsideTable(el)) continue;
        final tag = el.localName?.toLowerCase() ?? '';
        if (tag == 'blockquote' || (el.attributes['style'] ?? '').contains('margin-left')) {
          el.classes.add('ferrous-blockquote');
        }

        final txt = el.text.trim();
        if (txt.startsWith('—') || txt.startsWith('–') || txt.startsWith('--')) {
          final hasQuotes = txt.contains('"') ||
              txt.contains('”') ||
              txt.contains('“') ||
              txt.contains('‘') ||
              txt.contains('’');
          final isShort = txt.length <= 80;
          final endsWithPeriod = txt.endsWith('.');
          if (!hasQuotes && isShort && !endsWithPeriod) {
            el.classes.add('ferrous-attribution');
          }
        }
      }
      _stampProseMarkers(body, mobiRules);
    }

    HyphenationHelper.injectIndentTagsInDom(doc.body ?? doc.documentElement, cssRules: mobiRules);
    final contentWithIndent = doc.body?.innerHtml ?? rawHtml;
    final bodyAttrs = (doc.body != null && doc.body!.attributes.isNotEmpty)
        ? ' ${doc.body!.attributes.entries.map((e) => '${e.key}="${e.value}"').join(' ')}'
        : '';
    const headContent =
        '<head><meta charset="utf-8"><style type="text/css" id="epub-publisher-styles">$_mobiCss</style></head>';
    final fullDocumentHtml = '<!DOCTYPE html><html>$headContent<body$bodyAttrs>$contentWithIndent</body></html>';

    // Single-DOM-pass chunking + plainText extraction (eliminates 2nd DOM parse)
    final chunkResult = DomChunker.splitDocument(
      doc,
      headContent: headContent,
      bodyAttrs: bodyAttrs,
      fallbackFullHtml: fullDocumentHtml,
    );
    final plainText = chunkResult.plainText;
    final spans = computeSentences ? splitIntoSentences(plainText) : const <SentenceSpan>[];

    return _ParsedMobiChapterArtifact(
      title: title,
      fullDocumentHtml: fullDocumentHtml,
      plainText: plainText,
      sentenceSpans: spans,
      chunks: chunkResult.chunks,
      chunkOffsets: chunkResult.chunkStartOffsets,
      cssStr: _mobiCss,
      cssRules: mobiRules,
    );
  }

  static Map<int, _ParsedMobiChapterArtifact> _parseMobiChapterBatchIsolated(
    _MobiBatchParseParams params,
  ) {
    final mobiRules = CssRuleResolver.parse(_mobiCss, baseFontSize: 12.0);
    final out = <int, _ParsedMobiChapterArtifact>{};
    for (final entry in params.items.entries) {
      out[entry.key] = _parseSingleMobiChapter(
        chapterIndex: entry.key,
        rawHtml: entry.value.rawHtml,
        initialTitle: entry.value.title,
        mobiRules: mobiRules,
        computeSentences: params.computeSentences,
      );
    }
    return out;
  }

  static _MobiStage1Result _parseMobiStage1Isolated(_MobiStage1Params params) {
    final mobiRules = CssRuleResolver.parse(_mobiCss, baseFontSize: 12.0);
    final chapters = <MobiChapterInfo>[];
    final rawHtmls = <String>[];
    String? previousContent;

    for (var i = 0; i < params.rawChapters.length; i++) {
      final rawChapter = params.rawChapters[i];
      final content = rawChapter.htmlContent;
      final trimmed = content.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed == previousContent) continue;
      previousContent = trimmed;

      final title = rawChapter.title.trim();
      chapters.add(MobiChapterInfo(
        title: title.isNotEmpty ? title : 'Section ${chapters.length + 1}',
      ));
      rawHtmls.add(content);
    }

    if (chapters.isEmpty && params.rawChapters.isNotEmpty) {
      final first = params.rawChapters.first;
      chapters.add(MobiChapterInfo(title: first.title));
      rawHtmls.add(first.htmlContent);
    }

    final safeTarget = params.targetChapter.clamp(0, chapters.length - 1);
    final parsedTarget = _parseSingleMobiChapter(
      chapterIndex: safeTarget,
      rawHtml: rawHtmls[safeTarget],
      initialTitle: chapters[safeTarget].title ?? '',
      mobiRules: mobiRules,
      computeSentences: true,
    );

    return _MobiStage1Result(
      chapters: chapters,
      rawHtmls: rawHtmls,
      parsedTargetIndex: safeTarget,
      parsedTarget: parsedTarget,
    );
  }

  static final RegExp _mobiPagebreakHint = RegExp(
    r'pagebreak|</?pb\b',
    caseSensitive: false,
  );
  static final RegExp _mobiPagebreakRegex = RegExp(
    r'<(?:(?:mbp:)?pagebreak|pb)\b[^>]*>(?:\s*</(?:(?:mbp:)?pagebreak|pb)\s*>)?',
    caseSensitive: false,
  );
  static final RegExp _mobiPagebreakOrphanCloseRegex = RegExp(
    r'</(?:(?:mbp:)?pagebreak|pb)\s*>',
    caseSensitive: false,
  );

  static String sanitizeMobiSpecialTags(String html) {
    if (!_mobiPagebreakHint.hasMatch(html)) return html;
    final replaced = html.replaceAll(
      _mobiPagebreakRegex,
      '<div class="ferrous-pagebreak" data-pagebreak="true"></div>',
    );
    return replaced.replaceAll(_mobiPagebreakOrphanCloseRegex, '');
  }

  static void _stampProseMarkers(dom.Element? body, Map<String, ResolvedCssRule> rules) {
    if (body == null) return;

    bool isNarrativeProse(dom.Element el) {
      final tag = el.localName?.toLowerCase() ?? '';
      if ({'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'table', 'blockquote', 'hr', 'img', 'svg'}.contains(tag)) {
        return false;
      }
      if (TableDomNormalizer.isInsideTable(el)) return false;
      if (el.classes.contains('ceps') || el.classes.contains('ferrous-attribution')) return false;
      if (el.classes.contains('atx1') || el.classes.contains('ctag1') || el.classes.contains('ferrous-epigraph')) return false;
      if (el.classes.contains('cepiv') || el.classes.contains('ferrous-blockquote')) return false;

      final rule = CssRuleResolver.resolveRule(el, rules);
      if (rule != null) {
        if (rule.textAlign == 'right' || rule.textAlign == 'center') return false;
        if ((rule.marginLeft != null && rule.marginLeft! > 24) ||
            rule.isMarginLeftPercentage ||
            (rule.marginRight != null && rule.marginRight! > 24) ||
            rule.isMarginRightPercentage) {
          return false;
        }
      }

      if (tag == 'p') {
        final hasOnlyMedia = el.nodes.every((n) =>
            (n is dom.Element && {'img', 'svg', 'image', 'picture'}.contains(n.localName?.toLowerCase())) ||
            (n is dom.Text && n.text.trim().isEmpty));
        return !hasOnlyMedia;
      }

      if (tag == 'div' || tag == 'section') {
        final hasBlockChildren = el.children.any((c) {
          final cTag = c.localName?.toLowerCase() ?? '';
          return {'p', 'div', 'blockquote', 'table', 'ul', 'ol', 'section', 'article'}.contains(cTag);
        });
        if (hasBlockChildren) return false;

        final text = el.text.trim();
        if (text.isEmpty) return false;

        final hasOnlyMedia = el.nodes.every((n) =>
            (n is dom.Element && {'img', 'svg', 'image', 'picture'}.contains(n.localName?.toLowerCase())) ||
            (n is dom.Text && n.text.trim().isEmpty));
        return !hasOnlyMedia;
      }

      return false;
    }

    for (final el in body.querySelectorAll('p, div, section')) {
      if (isNarrativeProse(el)) {
        el.classes.add('ferrous-prose');
      }
    }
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

  void setChapterProgress(double progress) {
    _chapterProgress = progress.clamp(0.0, 1.0);
    final span = _sentenceSpanForFraction(_currentChapterIndex, _chapterProgress);
    _lastReadingSentenceStart = span.start;
    _lastReadingSentenceEnd = span.end;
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

  double estimateScrollOffsetForChapter(int chapterIndex, [double progress = 0.0]) {
    return ContinuousScrollHelper.estimateScrollOffsetForChapter(
      chapterIndex: chapterIndex,
      progress: progress,
      chapterHeights: _chapterHeights,
      chapterCount: _chapters?.length ?? _allChapterPlainTexts.length,
      charLengthAt: (i) =>
          (i >= 0 && i < _allChapterPlainTexts.length) ? _allChapterPlainTexts[i].length : 0,
      htmlAt: (i) => (i >= 0 && i < _allChapterContents.length) ? _allChapterContents[i] : '',
    );
  }

  void prepareForContinuousMode(int targetChapter, {double? progress}) {
    resetActivePageBounds();
    invalidateScrollBounds();
    _isTransitioningMode = true;
    _isRestoringPosition = true;
    _restoreGeneration++;
    _scrollSeekGeneration++;
    _isProgrammaticScroll = false;
    final maxIdx = (_chapters?.length ?? _allChapterContents.length) - 1;
    final safeTarget = maxIdx >= 0
        ? targetChapter.clamp(0, maxIdx)
        : (targetChapter < 0 ? 0 : targetChapter);
    _currentChapterIndex = safeTarget;
    if (progress != null) {
      _chapterProgress = progress.clamp(0.0, 1.0);
    }

    if (!isChapterParsed(safeTarget)) {
      unawaited(ensureChapterParsed(safeTarget));
    }

    final chunkOffsets = safeTarget < _allChapterChunkOffsets.length
        ? _allChapterChunkOffsets[safeTarget]
        : const <int>[0];
    final anchorChar = _lastReadingSentenceStart >= 0 ? _lastReadingSentenceStart : 0;
    _continuousAnchorChapter = safeTarget;
    _continuousAnchorChunk = ContinuousChunkPlan.findChunkIndexForCharOffset(
      chunkOffsets,
      anchorChar,
    );
    _invalidateChunkPlan();

    final targetOffset = estimateScrollOffsetForChapter(safeTarget, _chapterProgress);
    _lastScrollPosition = 0.0;
    book.sectionIndex = safeTarget;
    book.scrollPosition = targetOffset;

    _scrollController.dispose();
    _scrollController = ScrollController(initialScrollOffset: 0.0);
    _scrollEpoch++;
    notifyListeners();
  }

  /// Re-anchors the centered continuous scroll view directly to `(chapterIndex, charOffset)`
  /// in O(1) so Find in Chapter can jump to matches in off-screen chunks.
  void jumpToCharOffsetInContinuousMode(int chapterIndex, int charOffset) {
    final total = _chapters?.length ?? _allChapterContents.length;
    if (total == 0) return;
    final safeTarget = chapterIndex.clamp(0, total - 1);
    _currentChapterIndex = safeTarget;

    if (!isChapterParsed(safeTarget)) {
      unawaited(ensureChapterParsed(safeTarget));
    }

    final chunkOffsets = safeTarget < _allChapterChunkOffsets.length
        ? _allChapterChunkOffsets[safeTarget]
        : const <int>[0];
    final safeOffset = charOffset < 0 ? 0 : charOffset;
    _continuousAnchorChapter = safeTarget;
    _continuousAnchorChunk = ContinuousChunkPlan.findChunkIndexForCharOffset(
      chunkOffsets,
      safeOffset,
    );
    _invalidateChunkPlan();

    _lastReadingSentenceStart = safeOffset;
    _lastScrollPosition = 0.0;
    _scrollController.dispose();
    _scrollController = ScrollController(initialScrollOffset: 0.0);
    _scrollEpoch++;
    notifyListeners();
  }

  void prepareForPagedMode(int targetChapter, {double? progress}) {
    resetActivePageBounds();
    invalidateScrollBounds();
    _isTransitioningMode = true;
    _isRestoringPosition = true;
    _restoreGeneration++;
    _scrollSeekGeneration++;
    _isProgrammaticScroll = false;
    _currentChapterIndex = targetChapter;
    if (progress != null) {
      _chapterProgress = progress.clamp(0.0, 1.0);
    }

    final controller = _chapterScrollControllers[targetChapter];
    if (controller != null && controller.hasClients && controller.position.maxScrollExtent > 0) {
      final target = controller.position.maxScrollExtent * _chapterProgress;
      _chapterScrollOffsets[targetChapter] = target;
      controller.jumpTo(target);
    }
  }

  Future<void> loadChapter(int index, {bool userInitiated = false, VoidCallback? onBeforeLoad}) async {
    resetActivePageBounds();
    if (_chapters == null || index < 0 || index >= _chapters!.length) return;
    if (_allChapterContents.isEmpty) return;

    onBeforeLoad?.call();

    if (!isChapterParsed(index)) {
      await ensureChapterParsed(index);
    }

    _currentChapterIndex = index;
    _currentContent = _allChapterContents[index];
    _currentPlainText = _allChapterPlainTexts[index];
    _sentenceSpans = getSentenceSpansForChapter(index);

    SentenceSpan? resetSpan;
    if (_currentPlainText.trim().isNotEmpty) {
      resetSpan = _sentenceSpans.isNotEmpty
          ? _sentenceSpans.first
          : SentenceSpan(0, _currentPlainText.length);
      _lastReadingSentenceStart = resetSpan.start;
      _lastReadingSentenceEnd = resetSpan.end;
    } else {
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
    }

    invalidateScrollBounds();
    _chapterProgress = 0.0;
    if (userInitiated) {
      _scrollSeekGeneration++;
      _chapterScrollOffsets[index] = 0.0;
      final pagedController = _chapterScrollControllers[index];
      if (pagedController != null && pagedController.hasClients) {
        pagedController.jumpTo(0.0);
      }

      if (_isCenteredContinuousActive && _scrollController.hasClients) {
        _restoreGeneration++;
        _continuousAnchorChapter = index;
        _continuousAnchorChunk = 0;
        _invalidateChunkPlan();
        _scrollController.dispose();
        _scrollController = ScrollController(initialScrollOffset: 0.0);
        _scrollEpoch++;
        _isProgrammaticScroll = false;
        _isRestoringPosition = false;
        _isTransitioningMode = false;
        _lastScrollPosition = 0.0;
        book.sectionIndex = index;
        book.scrollPosition = 0.0;
        book.lastReadingSentenceStart = _lastReadingSentenceStart;
        book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
        notifyListeners();
        ensureChapterPrefetched(index);
        unawaited(repository.updateReadingProgress(
          book.id,
          sectionIndex: index,
          totalPages: _chapters!.length,
          scrollPosition: 0.0,
          lastReadingSentenceStart: resetSpan?.start ?? -1,
          lastReadingSentenceEnd: resetSpan?.end ?? -1,
        ));
        return;
      }
    }
    _lastScrollPosition = estimateScrollOffsetForChapter(index, 0.0);
    book.sectionIndex = index;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    notifyListeners();
    ensureChapterPrefetched(index);

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: index,
      totalPages: _chapters!.length,
      scrollPosition: _lastScrollPosition,
      lastReadingSentenceStart: resetSpan?.start ?? -1,
      lastReadingSentenceEnd: resetSpan?.end ?? -1,
    ));

    if (userInitiated && _chapterKeys.isNotEmpty && _scrollController.hasClients) {
      _scrollToChapter(index);
    }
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
            _sentenceSpans = getSentenceSpansForChapter(targetIndex);
          }
          if (_scrollController.hasClients) {
            _lastScrollPosition = _scrollController.offset;
            book.scrollPosition = _lastScrollPosition;
          }
          book.sectionIndex = targetIndex;
          notifyListeners();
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
        final minExtent = _scrollController.position.minScrollExtent;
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

          final plainLen = (targetIndex < _allChapterPlainTexts.length)
              ? _allChapterPlainTexts[targetIndex].length
              : 0;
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
          final clampedTarget = idealOffset.clamp(minExtent, maxExtent);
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
              _lastReadingSentenceStart = targetCharOffset;
              _lastReadingSentenceEnd = span.end > targetCharOffset ? span.end : targetCharOffset + 1;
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
              (i >= 0 && i < _allChapterPlainTexts.length) ? _allChapterPlainTexts[i].length : 0,
          htmlAt: (i) => (i >= 0 && i < _allChapterContents.length) ? _allChapterContents[i] : '',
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
    if (!force && now.difference(_lastScrollCheckTime).inMilliseconds < 150) {
      return;
    }
    _lastScrollCheckTime = now;

    if (force) {
      invalidateScrollBounds();
    }

    final viewportTop = _scrollController.offset;
    final viewportHeight = _scrollController.position.viewportDimension;
    final anchorY = viewportTop + _topReadingAnchorOffset(viewportHeight);
    final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);

    // Chunk-first coordinate-agnostic resolution (works across negative centered scroll offsets
    // and deep inside multi-chunk chapters).
    if (_chapterChunkKeys.isNotEmpty) {
      final chunkAnchor = ContinuousScrollHelper.resolveAnchorPositionFromMountedChunks(
        chapterChunkKeys: _chapterChunkKeys,
        scrollableTop: scrollableTop,
        viewportHeight: viewportHeight,
        plainTextLengthAt: (i) =>
            (i >= 0 && i < _allChapterPlainTexts.length) ? _allChapterPlainTexts[i].length : 0,
        chunkOffsetsAt: (i) =>
            (i >= 0 && i < _allChapterChunkOffsets.length) ? _allChapterChunkOffsets[i] : const [0],
      );
      if (chunkAnchor != null &&
          chunkAnchor.chapterIndex >= 0 &&
          chunkAnchor.chapterIndex < _allChapterContents.length) {
        final visibleChapter = chunkAnchor.chapterIndex;
        final plainLen = (visibleChapter < _allChapterPlainTexts.length)
            ? _allChapterPlainTexts[visibleChapter].length
            : 0;
        _chapterProgress = chunkAnchor.fraction;
        if (plainLen > 0 && chunkAnchor.charOffset >= 0) {
          final span = _sentenceSpanForFraction(visibleChapter, chunkAnchor.fraction);
          final charPos = chunkAnchor.charOffset.clamp(0, plainLen - 1);
          _lastReadingSentenceStart = charPos;
          _lastReadingSentenceEnd = span.end > charPos ? span.end : charPos + 1;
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
          _sentenceSpans = getSentenceSpansForChapter(visibleChapter);
          notifyListeners();
          ensureChapterPrefetched(visibleChapter);
          unawaited(repository.updateReadingProgress(
            book.id,
            sectionIndex: visibleChapter,
            totalPages: _chapters?.length ?? 0,
            scrollPosition: _lastScrollPosition,
            lastReadingSentenceStart: _lastReadingSentenceStart,
            lastReadingSentenceEnd: _lastReadingSentenceEnd,
          ));
        }
        return;
      }
    }

    // Fast Path (O(1)): Reading anchor is still inside the tracked chapter bounds.
    if (_lastTrackedChapter == _currentChapterIndex &&
        _activeChapterBottom > _activeChapterTop &&
        anchorY >= _activeChapterTop &&
        anchorY < _activeChapterBottom) {
      final chapterHeight = _activeChapterBottom - _activeChapterTop;
      final plainLen = (_currentChapterIndex >= 0 && _currentChapterIndex < _allChapterPlainTexts.length)
          ? _allChapterPlainTexts[_currentChapterIndex].length
          : 0;
      final chunkOffsets = (_currentChapterIndex >= 0 && _currentChapterIndex < _allChapterChunkOffsets.length)
          ? _allChapterChunkOffsets[_currentChapterIndex]
          : const <int>[];
      final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
        chapterIndex: _currentChapterIndex,
        chapterTop: _activeChapterTop,
        chapterHeight: chapterHeight,
        anchorY: anchorY,
        plainTextLength: plainLen,
        chunkOffsets: chunkOffsets,
        chunkKeys: _chapterChunkKeys[_currentChapterIndex],
        scrollableTop: scrollableTop,
        currentOffset: viewportTop,
      );

      _chapterProgress = resolved.fraction;
      _lastScrollPosition = viewportTop;
      if (plainLen > 0) {
        final span = _sentenceSpanForFraction(_currentChapterIndex, resolved.fraction);
        final charPos = resolved.charOffset >= 0 ? resolved.charOffset : span.start;
        _lastReadingSentenceStart = charPos;
        _lastReadingSentenceEnd = span.end > charPos ? span.end : charPos + 1;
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

    final plainLen = (visibleChapter < _allChapterPlainTexts.length)
        ? _allChapterPlainTexts[visibleChapter].length
        : 0;
    final chunkOffsets = (visibleChapter < _allChapterChunkOffsets.length)
        ? _allChapterChunkOffsets[visibleChapter]
        : const <int>[];
    final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
      chapterIndex: visibleChapter,
      chapterTop: scan.anchorChapterTop,
      chapterHeight: scan.anchorChapterHeight,
      anchorY: anchorY,
      plainTextLength: plainLen,
      chunkOffsets: chunkOffsets,
      chunkKeys: _chapterChunkKeys[visibleChapter],
      scrollableTop: scrollableTop,
      currentOffset: viewportTop,
    );

    _chapterProgress = resolved.fraction;
    if (plainLen > 0) {
      final span = _sentenceSpanForFraction(visibleChapter, resolved.fraction);
      final charPos = resolved.charOffset >= 0 ? resolved.charOffset : span.start;
      _lastReadingSentenceStart = charPos;
      _lastReadingSentenceEnd = span.end > charPos ? span.end : charPos + 1;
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
      _sentenceSpans = getSentenceSpansForChapter(visibleChapter);
      notifyListeners();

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

  double getChapterScrollOffset(int index) => _chapterScrollOffsets[index] ?? 0.0;

  void setChapterScrollOffset(int index, double offset) {
    _chapterScrollOffsets[index] = offset;
  }

  ScrollController chapterScrollController(int index) {
    final existing = _chapterScrollControllers[index];
    if (existing != null) {
      return existing;
    }
    final initialOffset = _chapterScrollOffsets[index] ?? 0.0;
    final controller = ScrollController(initialScrollOffset: initialOffset);
    controller.addListener(() {
      if (controller.hasClients) {
        _chapterScrollOffsets[index] = controller.offset;
        final maxScroll = controller.position.maxScrollExtent;
        if (maxScroll > 0) {
          recordChapterHeight(index, maxScroll + controller.position.viewportDimension);
          if (index == _currentChapterIndex && !_isTransitioningMode && !_isRestoringPosition) {
            _chapterProgress = (controller.offset / maxScroll).clamp(0.0, 1.0);
            final span = _sentenceSpanForFraction(index, _chapterProgress);
            _lastReadingSentenceStart = span.start;
            _lastReadingSentenceEnd = span.end;
          }
        }
      }
    });
    _chapterScrollControllers[index] = controller;
    return controller;
  }

  void saveReadingPositionForMode(ReadingMode mode, {bool refreshChapter = false, BuildContext? context}) {
    final isPaged = mode == ReadingMode.vertical || mode == ReadingMode.leftToRight;
    if (isPaged) {
      _saveReadingPositionFromPagedController(_currentChapterIndex);
    } else {
      if (refreshChapter) {
        _syncCurrentChapterFromScroll(force: true);
      }
      _saveReadingPositionFromScroll();
    }
  }

  void _saveReadingPositionFromScroll() {
    if (_isTransitioningMode || _isRestoringPosition || _isProgrammaticScroll) return;
    if (!_scrollController.hasClients) return;
    if (_currentChapterIndex < 0 || _currentChapterIndex >= _allChapterPlainTexts.length) return;

    if (_chapterChunkKeys.isNotEmpty) {
      final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
      final chunkAnchor = ContinuousScrollHelper.resolveAnchorPositionFromMountedChunks(
        chapterChunkKeys: _chapterChunkKeys,
        scrollableTop: scrollableTop,
        viewportHeight: _scrollController.position.viewportDimension,
        plainTextLengthAt: (i) =>
            (i >= 0 && i < _allChapterPlainTexts.length) ? _allChapterPlainTexts[i].length : 0,
        chunkOffsetsAt: (i) =>
            (i >= 0 && i < _allChapterChunkOffsets.length) ? _allChapterChunkOffsets[i] : const [0],
      );
      if (chunkAnchor != null &&
          chunkAnchor.chapterIndex >= 0 &&
          chunkAnchor.chapterIndex < _allChapterPlainTexts.length) {
        final activeIdx = chunkAnchor.chapterIndex;
        if (activeIdx != _currentChapterIndex) {
          _currentChapterIndex = activeIdx;
          _currentContent = _allChapterContents[activeIdx];
          _currentPlainText = _allChapterPlainTexts[activeIdx];
          _sentenceSpans = getSentenceSpansForChapter(activeIdx);
          notifyListeners();
        }
        final text = _allChapterPlainTexts[activeIdx];
        _chapterProgress = chunkAnchor.fraction;
        _lastScrollPosition = _scrollController.offset;
        if (text.trim().isEmpty || chunkAnchor.charOffset < 0) {
          _lastReadingSentenceStart = -1;
          _lastReadingSentenceEnd = -1;
        } else {
          final span = _sentenceSpanForFraction(activeIdx, chunkAnchor.fraction);
          final charPos = chunkAnchor.charOffset.clamp(0, text.length - 1);
          _lastReadingSentenceStart = charPos;
          _lastReadingSentenceEnd = span.end > charPos
              ? span.end
              : (charPos + 1).clamp(0, text.length);
        }
        book.sectionIndex = activeIdx;
        book.scrollPosition = _lastScrollPosition;
        book.lastReadingSentenceStart = _lastReadingSentenceStart;
        book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
        unawaited(repository.updateReadingProgress(
          book.id,
          sectionIndex: activeIdx,
          totalPages: _chapters?.length ?? 0,
          scrollPosition: _lastScrollPosition,
          lastReadingSentenceStart: _lastReadingSentenceStart,
          lastReadingSentenceEnd: _lastReadingSentenceEnd,
        ));
        return;
      }
    }

    final text = _allChapterPlainTexts[_currentChapterIndex];
    final resolved = _resolveAnchorInChapter(_currentChapterIndex);
    final fraction = resolved?.fraction ?? _chapterProgress.clamp(0.0, 1.0);
    _chapterProgress = fraction;
    _lastScrollPosition = _scrollController.offset;

    if (text.trim().isEmpty) {
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
    } else {
      final span = _sentenceSpanForFraction(_currentChapterIndex, fraction);
      final charPos = (resolved != null && resolved.charOffset >= 0) ? resolved.charOffset : span.start;
      _lastReadingSentenceStart = charPos.clamp(0, text.length - 1);
      _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
          ? span.end
          : (_lastReadingSentenceStart + 1).clamp(0, text.length);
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

  void onNavigatedToCover() {
    _currentChapterIndex = 0;
    _chapterProgress = 0.0;
    _lastReadingSentenceStart = -1;
    _lastReadingSentenceEnd = -1;
    _lastScrollPosition = 0.0;
    book.sectionIndex = 0;
    book.lastReadingSentenceStart = -1;
    book.lastReadingSentenceEnd = -1;
    book.scrollPosition = 0.0;
    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: 0,
      scrollPosition: 0.0,
      lastReadingSentenceStart: -1,
      lastReadingSentenceEnd: -1,
    ));
    notifyListeners();
  }

  void savePagedReadingPosition(int chapterIndex, int startCharOffset, double fraction) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterPlainTexts.length) return;
    final span = _sentenceSpanForFraction(chapterIndex, fraction);
    _lastReadingSentenceStart = startCharOffset;
    _lastReadingSentenceEnd = span.end > startCharOffset ? span.end : startCharOffset + 1;
    _currentChapterIndex = chapterIndex;
    _chapterProgress = fraction.clamp(0.0, 1.0);
    _lastScrollPosition = estimateScrollOffsetForChapter(chapterIndex, fraction);

    book.sectionIndex = chapterIndex;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: chapterIndex,
      totalPages: _chapters?.length ?? 0,
      scrollPosition: _lastScrollPosition,
      lastReadingSentenceStart: _lastReadingSentenceStart,
      lastReadingSentenceEnd: _lastReadingSentenceEnd,
    ));
  }

  void _saveReadingPositionFromPagedController(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterPlainTexts.length) return;
    final controller = _chapterScrollControllers[chapterIndex];

    double fraction = _chapterProgress.clamp(0.0, 1.0);
    if (controller != null && controller.hasClients) {
      final metrics = controller.position;
      recordChapterHeight(chapterIndex, metrics.maxScrollExtent + metrics.viewportDimension);
      if (metrics.maxScrollExtent > 0) {
        fraction = (metrics.pixels / metrics.maxScrollExtent).clamp(0.0, 1.0);
      } else {
        fraction = 0.0;
      }
      final span = _sentenceSpanForFraction(chapterIndex, fraction);
      _lastReadingSentenceStart = span.start;
      _lastReadingSentenceEnd = span.end;
    } else {
      final anchor = _activePageStartCharOffset >= 0
          ? _activePageStartCharOffset
          : _lastReadingSentenceStart;
      if (anchor >= 0) {
        final textLen = _allChapterPlainTexts[chapterIndex].length;
        _lastReadingSentenceStart = textLen > 0 ? anchor.clamp(0, textLen - 1) : 0;
        fraction = _fractionForTextOffset(chapterIndex, _lastReadingSentenceStart);
        final span = _sentenceSpanForFraction(chapterIndex, fraction);
        _lastReadingSentenceEnd = span.end > _lastReadingSentenceStart
            ? span.end
            : (_lastReadingSentenceStart + 1).clamp(0, textLen);
      } else if (_allChapterPlainTexts[chapterIndex].trim().isEmpty) {
        fraction = _chapterProgress.clamp(0.0, 1.0);
        _lastReadingSentenceStart = -1;
        _lastReadingSentenceEnd = -1;
      }
    }

    _currentChapterIndex = chapterIndex;
    _chapterProgress = fraction;

    // Estimate continuous scroll position corresponding to this chapter and fraction
    _lastScrollPosition = estimateScrollOffsetForChapter(chapterIndex, fraction);

    // Keep in-memory book instance synchronized
    book.sectionIndex = chapterIndex;
    book.scrollPosition = _lastScrollPosition;
    book.lastReadingSentenceStart = _lastReadingSentenceStart;
    book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

    unawaited(repository.updateReadingProgress(
      book.id,
      sectionIndex: chapterIndex,
      totalPages: _chapters?.length ?? 0,
      scrollPosition: _lastScrollPosition,
      lastReadingSentenceStart: _lastReadingSentenceStart,
      lastReadingSentenceEnd: _lastReadingSentenceEnd,
    ));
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
      final scrollableBox = _scrollController.position.context.notificationContext?.findRenderObject() as RenderBox?;
      final scrollableTop = (scrollableBox != null && scrollableBox.attached && scrollableBox.hasSize)
          ? scrollableBox.localToGlobal(Offset.zero).dy
          : 0.0;

      final viewportHeight = _scrollController.position.viewportDimension;
      final currentOffset = _scrollController.offset;
      final anchorY = currentOffset + _topReadingAnchorOffset(viewportHeight);
      final chapterTop = currentOffset + (renderBox.localToGlobal(Offset.zero).dy - scrollableTop);
      final plainLen = (chapterIndex < _allChapterPlainTexts.length)
          ? _allChapterPlainTexts[chapterIndex].length
          : 0;
      final chunkOffsets = (chapterIndex < _allChapterChunkOffsets.length)
          ? _allChapterChunkOffsets[chapterIndex]
          : const <int>[];
      return ContinuousScrollHelper.resolveAnchorPositionInChapter(
        chapterIndex: chapterIndex,
        chapterTop: chapterTop,
        chapterHeight: renderBox.size.height,
        anchorY: anchorY,
        plainTextLength: plainLen,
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
    final spans = getSentenceSpansForChapter(chapterIndex);
    return sentenceForOffset(spans, approxIndex) ?? SentenceSpan(0, text.length);
  }

  void restoreReadingPosition(ReadingMode mode) {
    final isPaged = mode == ReadingMode.vertical || mode == ReadingMode.leftToRight;
    if (isPaged) {
      _restorePagedPosition();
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
    final rawAnchor = _readingAnchorOffset();
    final targetCharOffset = rawAnchor >= 0 ? rawAnchor : null;
    final fraction = targetCharOffset != null
        ? _fractionForTextOffset(chapterIndex, targetCharOffset)
        : _chapterProgress.clamp(0.0, 1.0);

    if (chapterIndex == 0 && (targetCharOffset == null || targetCharOffset <= 0) && fraction <= 0.0) {
      invalidateScrollBounds();
      _isRestoringPosition = true;
      _restoreGeneration++;
      if (_scrollController.offset != 0.0) {
        final pos = _scrollController.position;
        _scrollController.jumpTo(0.0.clamp(pos.minScrollExtent, pos.maxScrollExtent));
      }
      _lastScrollPosition = _scrollController.offset;
      book.scrollPosition = _lastScrollPosition;
      _markRestoringPosition();
      return;
    }

    // Fast 1-frame smart-position alignment when centered continuous viewer is active
    if (_isCenteredContinuousActive) {
      final gen = ++_scrollSeekGeneration;
      _restoreGeneration++;
      _isProgrammaticScroll = true;
      _isRestoringPosition = true;
      final anchorChunk = _continuousAnchorChunk;

      void alignMountedAnchor(int attempt) {
        WidgetsBinding.instance.ensureVisualUpdate();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (gen != _scrollSeekGeneration) return;
          if (!_scrollController.hasClients) {
            if (attempt < 5) {
              alignMountedAnchor(attempt + 1);
            } else {
              _isProgrammaticScroll = false;
              _isRestoringPosition = false;
              _isTransitioningMode = false;
              notifyListeners();
            }
            return;
          }

          final targetKey = chunkKey(chapterIndex, anchorChunk);
          final chunkOffsets = chapterIndex < _allChapterChunkOffsets.length
              ? _allChapterChunkOffsets[chapterIndex]
              : const <int>[0];
          final plainLen = chapterIndex < _allChapterPlainTexts.length
              ? _allChapterPlainTexts[chapterIndex].length
              : 0;
          final chunkStart = anchorChunk < chunkOffsets.length ? chunkOffsets[anchorChunk] : 0;
          final chunkEnd = (anchorChunk + 1 < chunkOffsets.length)
              ? chunkOffsets[anchorChunk + 1]
              : plainLen;

          final pos = _scrollController.position;
          final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
          final targetOffset = ContinuousScrollHelper.resolveTargetOffsetInMountedChunk(
            chunkKey: targetKey,
            chunkIndex: anchorChunk,
            targetCharOffset: targetCharOffset,
            chunkStart: chunkStart,
            chunkEnd: chunkEnd,
            viewportHeight: pos.viewportDimension,
            scrollableTop: scrollableTop,
            currentOffset: _scrollController.offset,
            minScrollExtent: pos.minScrollExtent,
            maxScrollExtent: pos.maxScrollExtent,
          );

          if (targetOffset != null) {
            if ((_scrollController.offset - targetOffset).abs() > 1.5) {
              _scrollController.jumpTo(targetOffset);
            }
            _lastScrollPosition = _scrollController.offset;
            book.sectionIndex = chapterIndex;
            book.scrollPosition = _lastScrollPosition;
            _isProgrammaticScroll = false;
            _isRestoringPosition = false;
            _isTransitioningMode = false;
            notifyListeners();
            return;
          }

          if (attempt < 4) {
            alignMountedAnchor(attempt + 1);
          } else {
            _isProgrammaticScroll = false;
            _isRestoringPosition = false;
            _isTransitioningMode = false;
            notifyListeners();
          }
        });
      }

      alignMountedAnchor(0);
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

  void _restorePagedPosition() {
    if (_allChapterContents.isEmpty) {
      endModeTransition();
      return;
    }
    final chapterIndex = _currentChapterIndex.clamp(0, _allChapterContents.length - 1);

    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = chapterScrollController(chapterIndex);
      if (!controller.hasClients) {
        // In screen-fitted paged mode, position is restored directly via PageSlice in MobiPagedViewer
        _markRestoringPosition();
        endModeTransition();
        return;
      }

      final anchorOffset = _readingAnchorOffset();
      final fraction = anchorOffset >= 0 ? _fractionForTextOffset(chapterIndex, anchorOffset) : _chapterProgress;
      final viewportHeight = controller.position.viewportDimension;
      final contentHeight = controller.position.maxScrollExtent + viewportHeight;
      recordChapterHeight(chapterIndex, contentHeight);

      final target = fraction == 0.0
          ? 0.0
          : (contentHeight <= 0
              ? 0.0
              : (contentHeight * fraction - viewportHeight * 0.5).clamp(0.0, controller.position.maxScrollExtent));
      
      controller.jumpTo(target);
      _chapterScrollOffsets[chapterIndex] = target;
      _markRestoringPosition();
    });
  }

  int _readingAnchorOffset() {
    if (_lastReadingSentenceStart >= 0) return _lastReadingSentenceStart;
    if (_lastReadingSentenceEnd >= 0) return _lastReadingSentenceEnd;
    return -1;
  }

  double _fractionForTextOffset(int chapterIndex, int offset) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterPlainTexts.length) return 0.0;
    final text = _allChapterPlainTexts[chapterIndex];
    if (text.trim().isEmpty) return 0.0;
    final maxIndex = text.length - 1;
    if (maxIndex <= 0) return 0.0;
    return offset.clamp(0, maxIndex) / maxIndex;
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

  void _releaseResolvedAndMedia() {
    if (_isExtractingMedia) {
      _pendingCleanupAfterExtraction = true;
      return;
    }
    final resolved = _resolvedFile;
    final mediaDir = _retainedMediaDir;
    final mediaKey = _retainedMediaKey;
    _resolvedFile = null;
    _retainedMediaDir = null;
    _retainedMediaKey = null;

    if (resolved != null) {
      unawaited(BookFileResolver().release(resolved));
    }
    if (mediaDir != null && mediaKey != null) {
      unawaited(BookFileResolver.releaseMedia(
        key: mediaKey,
        dir: mediaDir,
      ));
    }
  }

  void cleanup() {
    _isDisposed = true;
    _backgroundParseEpoch++;
    _releaseResolvedAndMedia();
    if (!_scrollController.hasClients) {
      _scrollController.dispose();
    }
    for (final controller in _chapterScrollControllers.values) {
      if (!controller.hasClients) {
        controller.dispose();
      }
    }
    _chapterScrollControllers.clear();
    _chapterScrollOffsets.clear();
    _chapterHeights.clear();
    _chapterChunkKeys.clear();
    _scrollSeekGeneration++;
    invalidateScrollBounds();
  }

  @override
  void dispose() {
    cleanup();
    super.dispose();
  }
}
