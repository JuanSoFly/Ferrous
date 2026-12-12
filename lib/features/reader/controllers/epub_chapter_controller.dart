import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:epubx/epubx.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/utils/annotation_offset_resolver.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/data/services/book_file_resolver.dart';
import 'package:ferrous/features/reader/epub_fallback_parser.dart';
import 'package:ferrous/core/utils/performance.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart' as dom;
import 'package:path_provider/path_provider.dart';
import 'package:ferrous/core/utils/dom_text_utils.dart';
import 'package:ferrous/data/services/epub_cover_extractor.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/core/utils/html_defragmenter.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/utils/dom_chunker.dart';
import 'package:ferrous/core/utils/xml_html_normalizer.dart';
import 'package:ferrous/core/utils/css_rule_resolver.dart';
import 'continuous_scroll_helper.dart';
import 'reader_mode_controller.dart';

class EpubChapterInfo {
  final String? title;
  EpubChapterInfo({this.title});
  // ignore: non_constant_identifier_names
  String? get Title => title;
}

class ParsedEpubBook {
  final List<EpubChapterInfo> chapters;
  final List<String> contents;
  final List<String> plainTexts;
  final List<List<SentenceSpan>> sentenceSpans;
  final Map<String, int> anchorToChapterIndex;
  final List<String> chapterSourceFiles;
  final List<List<String>> chapterChunks;
  final List<List<int>> chapterChunkOffsets;
  final List<String> chapterCss;
  final List<Map<String, ResolvedCssRule>> chapterCssRules;

  ParsedEpubBook({
    required this.chapters,
    required this.contents,
    required this.plainTexts,
    required this.sentenceSpans,
    this.anchorToChapterIndex = const {},
    this.chapterSourceFiles = const [],
    this.chapterChunks = const [],
    this.chapterChunkOffsets = const [],
    this.chapterCss = const [],
    this.chapterCssRules = const [],
  });
}

class _EpubParseParams {
  final List<int> bytes;
  final String? cacheDir;
  const _EpubParseParams({required this.bytes, this.cacheDir});
}

class EpubChapterController extends ChangeNotifier {
  final Book book;
  final BookRepository repository;
  final AnnotationPreviewJump? previewJump;

  EpubChapterController({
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

  List<EpubChapterInfo>? _chapters;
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

  Map<String, int> _anchorToChapterIndex = const {};
  List<String> _chapterSourceFiles = const [];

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
  late int _lastReadingSentenceStart;
  late int _lastReadingSentenceEnd;
  late double _lastScrollPosition;

  // Getters
  List<EpubChapterInfo>? get chapters => _chapters;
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
  Map<String, int> get anchorToChapterIndex => _anchorToChapterIndex;
  List<String> get chapterSourceFiles => _chapterSourceFiles;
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
    unawaited(loadEpub());
  }

  Future<void> loadEpub() async {
    await measureAsync('epub_load_document', () async {
      try {
        final resolver = BookFileResolver();
        final resolved = await resolver.resolve(book);
        _resolvedFile = resolved;
        final bytes = await File(resolved.path).readAsBytes();

        String? cacheDir;
        try {
          final tempDir = await getTemporaryDirectory();
          cacheDir = '${tempDir.path}/epub_media/${book.id}';
          BookFileResolver.retainMedia('epub_${book.id}');
        } catch (_) {}

        final parsedBook = await _readChaptersWithFallback(bytes, cacheDir);

        if (parsedBook.chapters.isEmpty) {
          _error = "No chapters found in EPUB";
          _isLoading = false;
          notifyListeners();
          return;
        }

        final allKeys = List.generate(parsedBook.chapters.length, (_) => GlobalKey());

        final safeIndex = _currentChapterIndex.clamp(0, parsedBook.chapters.length - 1);
        _currentChapterIndex = safeIndex;

        _chapters = parsedBook.chapters;
        _allChapterContents = parsedBook.contents;
        _allChapterPlainTexts = parsedBook.plainTexts;
        _allChapterSentenceSpans = parsedBook.sentenceSpans;
        _allChapterChunks = parsedBook.chapterChunks;
        _allChapterChunkOffsets = parsedBook.chapterChunkOffsets;
        _allChapterCss = parsedBook.chapterCss;
        _allChapterCssRules = parsedBook.chapterCssRules;
        _anchorToChapterIndex = parsedBook.anchorToChapterIndex;
        _chapterSourceFiles = parsedBook.chapterSourceFiles;
        _chapterChunkKeys.clear();
        _chapterKeys = allKeys;
        _currentContent = parsedBook.contents[safeIndex];
        _currentPlainText = parsedBook.plainTexts[safeIndex];
        _sentenceSpans = parsedBook.sentenceSpans[safeIndex];

        if (previewJump != null && previewJump!.targetText.isNotEmpty) {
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

        // Safe bounds checking on reading sentence offsets (Guardrail 5)
        final textLen = _currentPlainText.length;
        if (_lastReadingSentenceStart > textLen) {
          _lastReadingSentenceStart = -1;
          _lastReadingSentenceEnd = -1;
        } else if (_lastReadingSentenceEnd > textLen) {
          _lastReadingSentenceEnd = textLen;
        }

        final anchor = _readingAnchorOffset();
        _chapterProgress = anchor >= 0 ? _fractionForTextOffset(_currentChapterIndex, anchor) : 0.0;
        _isLoading = false;
        notifyListeners();

        // If the book does not have an existing cover file, extract in background
        final currentCover = book.coverPath;
        if (currentCover == null || currentCover.isEmpty || !File(currentCover).existsSync()) {
          unawaited(() async {
            try {
              final appDir = await getApplicationDocumentsDirectory();
              final coverPath = '${appDir.path}/covers/${book.id}.png';
              final extracted = await EpubCoverExtractor.extractCover(resolved.path, coverPath);
              if (extracted != null && File(extracted).existsSync()) {
                await repository.updateCoverPath(book.id, extracted);
                notifyListeners();
              }
            } catch (_) {}
          }());
        }
      } catch (e, stack) {
        DiagnosticLogger.instance.logError('EPUB', e, stack);
        _error = e.toString();
        _isLoading = false;
        notifyListeners();
      }
    }, metadata: {'book_id': book.id});
  }

  static Future<ParsedEpubBook> _readChaptersWithFallback(
    List<int> bytes, [
    String? cacheDir,
  ]) async {
    return compute(
      _parseEpubIsolated,
      _EpubParseParams(bytes: bytes, cacheDir: cacheDir),
    );
  }

  static Future<ParsedEpubBook> _parseEpubIsolated(dynamic params) async {
    final List<int> bytes;
    final String? cacheDir;
    if (params is _EpubParseParams) {
      bytes = params.bytes;
      cacheDir = params.cacheDir;
    } else if (params is Map) {
      bytes = params['bytes'] as List<int>;
      cacheDir = params['cacheDir'] as String?;
    } else {
      bytes = params as List<int>;
      cacheDir = null;
    }

    List<EpubChapter> rawChapters = [];
    Map<String, int> anchorMap = {};
    List<String> sourceFiles = [];
    List<String> rawChapterCssList = [];

    // 1. Primary: Use the spine-based parser which strictly follows the EPUB
    // reading order and eliminates duplicate chapters from TOC subchapters.
    try {
      final parseResult = EpubFallbackParser.parseBookResult(
        bytes,
        cacheDirectory: cacheDir,
      );
      rawChapters = parseResult.chapters;
      anchorMap = parseResult.anchorToChapterIndex;
      sourceFiles = parseResult.chapterSourceFiles;
      rawChapterCssList = parseResult.chapterCss;
    } catch (e) {
      debugPrint('Spine parser failed: $e. Falling back to epubx...');
    }

    // 2. Fallback: If spine parsing failed or produced no chapters, try epubx with deduplication.
    if (rawChapters.isEmpty) {
      try {
        final book = await EpubReader.readBook(bytes);
        rawChapters = _flattenAndDeduplicateChapters(book.Chapters ?? []);
        if (book.Content?.Images != null && book.Content!.Images!.isNotEmpty) {
          final images = book.Content!.Images!;
          for (final ch in rawChapters) {
            var html = ch.HtmlContent ?? '';
            if (html.contains('<img') || html.contains('<image')) {
              for (final entry in images.entries) {
                final key = entry.key;
                final fileName = key.split('/').last;
                final imgBytes = entry.value.Content;
                if (imgBytes != null && imgBytes.isNotEmpty) {
                  final mime = fileName.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
                  final b64 = 'data:$mime;base64,${base64Encode(imgBytes)}';
                  html = html.replaceAll(key, b64);
                  html = html.replaceAll('../$key', b64);
                  html = html.replaceAll(fileName, b64);
                }
              }
              ch.HtmlContent = html;
            }
          }
        }
      } catch (fallbackError) {
        throw Exception('EPUB parsing failed. Fallback also failed: $fallbackError');
      }
    }

    if (rawChapters.isEmpty) {
      throw Exception('No chapters found in EPUB');
    }

    final chapterToCss = <EpubChapter, String>{};
    for (var i = 0; i < rawChapters.length; i++) {
      chapterToCss[rawChapters[i]] = i < rawChapterCssList.length ? rawChapterCssList[i] : '';
    }

    // 3. Final deduplication safety pass: ensure no consecutive chapters have identical content (never drop image chapters).
    final deduplicatedChapters = <EpubChapter>[];
    String? lastContent;
    for (final ch in rawChapters) {
      final content = ch.HtmlContent?.trim() ?? '';
      if (content.isEmpty) continue;
      final hasImage = content.toLowerCase().contains('<img') ||
          content.toLowerCase().contains('<image') ||
          content.toLowerCase().contains('<svg') ||
          content.toLowerCase().contains('<object');
      if (!hasImage && content == lastContent) continue;
      lastContent = content;
      deduplicatedChapters.add(ch);
    }

    final finalChapters = deduplicatedChapters.isNotEmpty ? deduplicatedChapters : rawChapters;

    final chapters = <EpubChapterInfo>[];
    final contents = <String>[];
    final plainTexts = <String>[];
    final sentenceSpans = <List<SentenceSpan>>[];
    final chapterChunks = <List<String>>[];
    final chapterChunkOffsets = <List<int>>[];
    final chapterCss = <String>[];
    final chapterCssRules = <Map<String, ResolvedCssRule>>[];

    for (var i = 0; i < finalChapters.length; i++) {
      final rawChapter = finalChapters[i];
      var title = rawChapter.Title?.trim();
      final rawContent = rawChapter.HtmlContent ?? '';
      final content = XmlHtmlNormalizer.normalizeXmlSelfClosingTags(rawContent);
      final cssStr = chapterToCss[rawChapter] ?? '';
      final rules = CssRuleResolver.parse(cssStr, baseFontSize: 12.0);
      
      final doc = html_parser.parse(content);
      HtmlDefragmenter.defragmentDocument(doc);
      if (title == null || title.isEmpty) {
        final heading = doc.querySelector('h1, h2, h3, h4, title')?.text.trim();
        if (heading != null && heading.isNotEmpty) {
          title = heading;
        } else {
          title = 'Chapter ${i + 1}';
        }
      }

      _stampProseMarkers(doc.body, rules);

      final plainText = DomTextUtils.extractPlainText(doc.body ?? doc.documentElement);
      final spans = splitIntoSentences(plainText);
      final defragmentedHtml = doc.body?.innerHtml ?? content;
      final contentWithIndent = HyphenationHelper.injectIndentTags(defragmentedHtml, cssRules: rules);

      final bodyAttrs = (doc.body != null && doc.body!.attributes.isNotEmpty)
          ? ' ${doc.body!.attributes.entries.map((e) => '${e.key}="${e.value}"').join(' ')}'
          : '';
      final headContent = (cssStr.isNotEmpty)
          ? '<head><meta charset="utf-8"><style type="text/css" id="epub-publisher-styles">$cssStr</style></head>'
          : '<head><meta charset="utf-8"></head>';
      final fullDocumentHtml = '<!DOCTYPE html><html>$headContent<body$bodyAttrs>$contentWithIndent</body></html>';

      // DOM-Level Chunking to keep GPU textures bounded (<4,096px)
      final chunkResult = DomChunker.split(fullDocumentHtml);

      chapters.add(EpubChapterInfo(title: title));
      contents.add(fullDocumentHtml);
      plainTexts.add(plainText);
      sentenceSpans.add(spans);
      chapterChunks.add(chunkResult.chunks);
      chapterChunkOffsets.add(chunkResult.chunkStartOffsets);
      chapterCss.add(cssStr);
      chapterCssRules.add(rules);
    }

    return ParsedEpubBook(
      chapters: chapters,
      contents: contents,
      plainTexts: plainTexts,
      sentenceSpans: sentenceSpans,
      anchorToChapterIndex: anchorMap,
      chapterSourceFiles: sourceFiles,
      chapterChunks: chapterChunks,
      chapterChunkOffsets: chapterChunkOffsets,
      chapterCss: chapterCss,
      chapterCssRules: chapterCssRules,
    );
  }

  static void _stampProseMarkers(dom.Element? body, Map<String, ResolvedCssRule> rules) {
    if (body == null) return;

    bool isNarrativeProse(dom.Element el) {
      final tag = el.localName?.toLowerCase() ?? '';
      if ({'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'table', 'blockquote', 'hr', 'img', 'svg'}.contains(tag)) {
        return false;
      }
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

  static List<EpubChapter> _flattenChaptersStatic(List<EpubChapter> chapters) {
    List<EpubChapter> result = [];
    for (var chapter in chapters) {
      result.add(chapter);
      if (chapter.SubChapters != null && chapter.SubChapters!.isNotEmpty) {
        result.addAll(_flattenChaptersStatic(chapter.SubChapters!));
      }
    }
    return result;
  }

  static List<EpubChapter> _flattenAndDeduplicateChapters(List<EpubChapter> chapters) {
    final flattened = _flattenChaptersStatic(chapters);
    final result = <EpubChapter>[];
    final seenKeys = <String>{};
    final seenContents = <String>{};

    for (final chapter in flattened) {
      final key = '${(chapter.ContentFileName ?? '').toLowerCase()}#${chapter.Anchor ?? ''}';
      final content = chapter.HtmlContent?.trim() ?? '';
      if (content.isEmpty) continue;

      if (seenKeys.contains(key)) {
        continue;
      }
      final hasImage = content.toLowerCase().contains('<img') ||
          content.toLowerCase().contains('<image') ||
          content.toLowerCase().contains('<svg') ||
          content.toLowerCase().contains('<object');
      if (!hasImage && seenContents.contains(content)) {
        continue;
      }

      seenKeys.add(key);
      seenContents.add(content);
      result.add(chapter);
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

  @visibleForTesting
  void setMockChapters({
    required List<String> contents,
    required List<String> plainTexts,
    List<List<SentenceSpan>>? sentenceSpans,
  }) {
    _chapters = List.generate(
      contents.length,
      (i) => EpubChapterInfo(title: 'Chapter ${i + 1}'),
    );
    _allChapterContents = contents;
    _allChapterPlainTexts = plainTexts;
    _allChapterSentenceSpans = sentenceSpans ?? List.generate(contents.length, (_) => []);
    _chapterChunkKeys.clear();
    _chapterKeys = List.generate(contents.length, (i) => GlobalKey(debugLabel: 'mock-chapter-$i'));
    _currentContent = contents.isNotEmpty ? contents[_currentChapterIndex.clamp(0, contents.length - 1)] : '';
    _currentPlainText = plainTexts.isNotEmpty ? plainTexts[_currentChapterIndex.clamp(0, plainTexts.length - 1)] : '';
  }

  double estimateScrollOffsetForChapter(int chapterIndex, [double progress = 0.0]) {
    return ContinuousScrollHelper.estimateScrollOffsetForChapter(
      chapterIndex: chapterIndex,
      progress: progress,
      chapterHeights: _chapterHeights,
      chapterCount: _allChapterPlainTexts.length,
      charLengthAt: (i) => _allChapterPlainTexts[i].length,
      htmlAt: (i) => i < _allChapterContents.length ? _allChapterContents[i] : '',
    );
  }

  void prepareForContinuousMode(int targetChapter, {double? progress}) {
    resetActivePageBounds();
    invalidateScrollBounds();
    _isTransitioningMode = true;
    _isRestoringPosition = true;
    _restoreGeneration++;
    _scrollSeekGeneration++;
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
    _isTransitioningMode = true;
    _isRestoringPosition = true;
    _restoreGeneration++;
    _scrollSeekGeneration++;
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

    _currentChapterIndex = index;
    _currentContent = _allChapterContents[index];
    _currentPlainText = _allChapterPlainTexts[index];
    _sentenceSpans = _allChapterSentenceSpans[index];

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

    if (userInitiated) {
      invalidateScrollBounds();
      _chapterProgress = 0.0;
      _chapterScrollOffsets[index] = 0.0;
      final pagedController = _chapterScrollControllers[index];
      if (pagedController != null && pagedController.hasClients) {
        pagedController.jumpTo(0.0);
      }
      _lastScrollPosition = estimateScrollOffsetForChapter(index, 0.0);
      book.sectionIndex = index;
      book.scrollPosition = _lastScrollPosition;
      book.lastReadingSentenceStart = _lastReadingSentenceStart;
      book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
    } else {
      _chapterProgress = 0.0;
      _lastScrollPosition = estimateScrollOffsetForChapter(index, 0.0);
      book.sectionIndex = index;
      book.scrollPosition = _lastScrollPosition;
    }

    notifyListeners();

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

  void navigateToHref(String href) {
    if (href.trim().isEmpty || _chapters == null || _chapters!.isEmpty) return;
    final trimmed = href.trim();

    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('mailto:')) {
      return;
    }

    int? targetIndex;

    if (trimmed.contains('#')) {
      final parts = trimmed.split('#');
      final filePart = parts[0].trim();
      final anchorPart = parts[1].trim();

      if (filePart.isNotEmpty) {
        final normalizedFile = filePart.replaceAll('\\', '/').toLowerCase();
        final baseFile = normalizedFile.split('/').last;

        targetIndex = _anchorToChapterIndex['$normalizedFile#$anchorPart'];
        targetIndex ??= _anchorToChapterIndex['$baseFile#$anchorPart'];
        targetIndex ??= _anchorToChapterIndex[normalizedFile];
        targetIndex ??= _anchorToChapterIndex[baseFile];
      } else {
        // Relative anchor in current chapter: "#p45"
        final currentSource = _currentChapterIndex < _chapterSourceFiles.length
            ? _chapterSourceFiles[_currentChapterIndex].toLowerCase()
            : '';
        if (currentSource.isNotEmpty) {
          final baseSource = currentSource.split('/').last;
          targetIndex = _anchorToChapterIndex['$currentSource#$anchorPart'];
          targetIndex ??= _anchorToChapterIndex['$baseSource#$anchorPart'];
        }
        targetIndex ??= _anchorToChapterIndex['#$anchorPart'];
        targetIndex ??= _anchorToChapterIndex[anchorPart];
      }
    } else {
      final normalizedFile = trimmed.replaceAll('\\', '/').toLowerCase();
      final baseFile = normalizedFile.split('/').last;
      targetIndex = _anchorToChapterIndex[normalizedFile];
      targetIndex ??= _anchorToChapterIndex[baseFile];
    }

    if (targetIndex != null && targetIndex >= 0 && targetIndex < _chapters!.length) {
      loadChapter(targetIndex, userInitiated: true);
    }
  }

  void _scrollToChapter(int index) {
    if (index < 0 || _chapters == null || index >= _chapters!.length) return;
    final generation = ++_scrollSeekGeneration;
    _restoreGeneration++;
    _seekToChapterInContinuousMode(
      index,
      targetCharOffset: null,
      targetFraction: 0.0,
      generation: generation,
    );
  }

  void _seekToChapterInContinuousMode(
    int targetIndex, {
    int? targetCharOffset,
    double targetFraction = 0.0,
    required int generation,
    int attempt = 0,
    int stabilizeCount = 0,
    double? lowerBound,
    double? upperBound,
  }) {
    if (generation != _scrollSeekGeneration) return;
    if (targetIndex < 0 || _chapters == null || targetIndex >= _chapters!.length) {
      _isProgrammaticScroll = false;
      _isRestoringPosition = false;
      _isTransitioningMode = false;
      return;
    }

    if (attempt == 0) {
      invalidateScrollBounds();
      _isProgrammaticScroll = true;
      _isRestoringPosition = true;
      _currentChapterIndex = targetIndex;
      _chapterProgress = targetFraction.clamp(0.0, 1.0);
    }

    void finalizeSeek({bool primeBounds = false, double? chapterTop, double? chapterHeight}) {
      _currentChapterIndex = targetIndex;
      if (targetIndex < _allChapterContents.length) {
        _currentContent = _allChapterContents[targetIndex];
        _currentPlainText = _allChapterPlainTexts[targetIndex];
        _sentenceSpans = _allChapterSentenceSpans[targetIndex];
      }

      if (primeBounds && chapterTop != null && chapterHeight != null) {
        _activeChapterTop = chapterTop;
        _activeChapterBottom = chapterTop + chapterHeight;
        _lastTrackedChapter = targetIndex;
      } else {
        invalidateScrollBounds();
      }

      if (_scrollController.hasClients) {
        _lastScrollPosition = _scrollController.offset;
      }
      book.sectionIndex = targetIndex;
      book.scrollPosition = _lastScrollPosition;

      _isProgrammaticScroll = false;
      _isRestoringPosition = false;
      _isTransitioningMode = false;
      notifyListeners();

      unawaited(repository.updateReadingProgress(
        book.id,
        sectionIndex: targetIndex,
        totalPages: _chapters?.length ?? 0,
        scrollPosition: _lastScrollPosition,
        lastReadingSentenceStart: _lastReadingSentenceStart,
        lastReadingSentenceEnd: _lastReadingSentenceEnd,
      ));
    }

    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _scrollSeekGeneration) return;

      if (_chapterKeys.isEmpty ||
          targetIndex < 0 ||
          targetIndex >= _chapterKeys.length) {
        finalizeSeek();
        return;
      }

      if (!_scrollController.hasClients) {
        if (attempt < 10) {
          _seekToChapterInContinuousMode(
            targetIndex,
            targetCharOffset: targetCharOffset,
            targetFraction: targetFraction,
            generation: generation,
            attempt: attempt + 1,
            stabilizeCount: stabilizeCount,
            lowerBound: lowerBound,
            upperBound: upperBound,
          );
        } else {
          finalizeSeek();
        }
        return;
      }

      try {
        final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
        final currentOffset = _scrollController.offset;
        final maxExtent = _scrollController.position.maxScrollExtent;
        final viewportHeight = _scrollController.position.viewportDimension;

        final targetBox =
            _chapterKeys[targetIndex].currentContext?.findRenderObject() as RenderBox?;
        if (targetBox != null &&
            targetBox.attached &&
            targetBox.hasSize &&
            targetBox.size.height > 0) {
          final targetHeight = targetBox.size.height;
          recordChapterHeight(targetIndex, targetHeight);

          final chapterTop =
              currentOffset + (targetBox.localToGlobal(Offset.zero).dy - scrollableTop);

          final plainTextLen = targetIndex < _allChapterPlainTexts.length
              ? _allChapterPlainTexts[targetIndex].length
              : 0;
          final chunkOffsets = targetIndex < _allChapterChunkOffsets.length
              ? _allChapterChunkOffsets[targetIndex]
              : const <int>[0];
          final chunkKeys = _chapterChunkKeys[targetIndex];

          final idealOffset = ContinuousScrollHelper.resolveTargetOffsetInMountedChapter(
            chapterTop: chapterTop,
            chapterHeight: targetHeight,
            targetCharOffset: targetCharOffset,
            targetFraction: targetFraction,
            viewportHeight: viewportHeight,
            plainTextLength: plainTextLen,
            chunkOffsets: chunkOffsets,
            chunkKeys: chunkKeys,
            scrollableTop: scrollableTop,
            currentOffset: currentOffset,
          );

          final clampedTarget = idealOffset.clamp(0.0, maxExtent);
          final needsJump = (currentOffset - clampedTarget).abs() > 2.0;

          if (needsJump) {
            _scrollController.jumpTo(clampedTarget);
            if (stabilizeCount < 4) {
              _seekToChapterInContinuousMode(
                targetIndex,
                targetCharOffset: targetCharOffset,
                targetFraction: targetFraction,
                generation: generation,
                attempt: attempt + 1,
                stabilizeCount: stabilizeCount + 1,
                lowerBound: lowerBound,
                upperBound: upperBound,
              );
              return;
            }
          } else if (stabilizeCount == 0) {
            // Re-verify once on the following frame in case adjacent async-decoded
            // images (e.g. maps inside cacheExtent) grow and shift layout.
            _seekToChapterInContinuousMode(
              targetIndex,
              targetCharOffset: targetCharOffset,
              targetFraction: targetFraction,
              generation: generation,
              attempt: attempt + 1,
              stabilizeCount: 1,
              lowerBound: lowerBound,
              upperBound: upperBound,
            );
            return;
          }

          finalizeSeek(
            primeBounds: !needsJump,
            chapterTop: chapterTop,
            chapterHeight: targetHeight,
          );
          return;
        }

        final scan = ContinuousScrollHelper.scanMountedChapters(
          chapterKeys: _chapterKeys,
          scrollableTop: scrollableTop,
          currentOffset: currentOffset,
          anchorY: currentOffset + _topReadingAnchorOffset(viewportHeight),
          onMeasure: recordChapterHeight,
        );

        if (attempt >= 45) {
          finalizeSeek();
          return;
        }

        final jump = ContinuousScrollHelper.computeNextUnmountedJump(
          targetIndex: targetIndex,
          targetFraction: targetFraction,
          chapterCount: _chapters!.length,
          currentOffset: currentOffset,
          maxExtent: maxExtent,
          viewportHeight: viewportHeight,
          scan: scan,
          lowerBound: lowerBound,
          upperBound: upperBound,
          chapterHeights: _chapterHeights,
          charLengthAt: (i) =>
              i < _allChapterPlainTexts.length ? _allChapterPlainTexts[i].length : 0,
          htmlAt: (i) =>
              i < _allChapterContents.length ? _allChapterContents[i] : '',
        );

        final moved = (currentOffset - jump.nextOffset).abs() > 1.0;
        if (moved) {
          _scrollController.jumpTo(jump.nextOffset);
        }

        if (jump.reachedEnd && !moved) {
          finalizeSeek();
          return;
        }

        _seekToChapterInContinuousMode(
          targetIndex,
          targetCharOffset: targetCharOffset,
          targetFraction: targetFraction,
          generation: generation,
          attempt: attempt + 1,
          stabilizeCount: stabilizeCount,
          lowerBound: jump.newLower,
          upperBound: jump.newUpper,
        );
      } catch (_) {
        if (attempt < 45) {
          _seekToChapterInContinuousMode(
            targetIndex,
            targetCharOffset: targetCharOffset,
            targetFraction: targetFraction,
            generation: generation,
            attempt: attempt + 1,
            stabilizeCount: stabilizeCount,
            lowerBound: lowerBound,
            upperBound: upperBound,
          );
        } else {
          finalizeSeek();
        }
      }
    });
  }

  void updateCurrentChapterFromScroll(BuildContext context, {bool force = false}) {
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

    // Fast Path (O(1)): Top reading line is still inside the tracked chapter bounds.
    if (_lastTrackedChapter == _currentChapterIndex &&
        _activeChapterBottom > _activeChapterTop &&
        anchorY >= _activeChapterTop &&
        anchorY < _activeChapterBottom) {
      final textLen = _currentChapterIndex < _allChapterPlainTexts.length
          ? _allChapterPlainTexts[_currentChapterIndex].length
          : 0;
      if (textLen > 0) {
        double scrollableTop = 0.0;
        try {
          scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
        } catch (_) {}
        final chunkOffsets = _currentChapterIndex < _allChapterChunkOffsets.length
            ? _allChapterChunkOffsets[_currentChapterIndex]
            : const <int>[0];
        final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
          chapterIndex: _currentChapterIndex,
          chapterTop: _activeChapterTop,
          chapterHeight: _activeChapterBottom - _activeChapterTop,
          anchorY: anchorY,
          plainTextLength: textLen,
          chunkOffsets: chunkOffsets,
          chunkKeys: _chapterChunkKeys[_currentChapterIndex],
          scrollableTop: scrollableTop,
          currentOffset: viewportTop,
        );
        _chapterProgress = resolved.fraction;
        final charOffset = resolved.charOffset.clamp(0, math.max<int>(0, textLen - 1)).toInt();
        final span = sentenceForOffset(_allChapterSentenceSpans[_currentChapterIndex], charOffset) ??
            SentenceSpan(0, textLen);
        _lastReadingSentenceStart = charOffset;
        _lastReadingSentenceEnd = span.end > charOffset ? span.end : charOffset + 1;
      } else {
        _chapterProgress = 0.0;
        _lastReadingSentenceStart = -1;
        _lastReadingSentenceEnd = -1;
      }
      _lastScrollPosition = viewportTop;
      book.scrollPosition = _lastScrollPosition;
      book.lastReadingSentenceStart = _lastReadingSentenceStart;
      book.lastReadingSentenceEnd = _lastReadingSentenceEnd;
      return;
    }

    int? visibleChapter;
    double chapterTop = 0.0;
    double chapterHeight = 0.0;

    try {
      final scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
      final scan = ContinuousScrollHelper.scanMountedChapters(
        chapterKeys: _chapterKeys,
        scrollableTop: scrollableTop,
        currentOffset: viewportTop,
        anchorY: anchorY,
        onMeasure: recordChapterHeight,
      );

      visibleChapter = scan.chapterAtAnchor;
      chapterTop = scan.anchorChapterTop;
      chapterHeight = scan.anchorChapterHeight;

      if (visibleChapter != null && chapterHeight > 0) {
        _activeChapterTop = chapterTop;
        _activeChapterBottom = chapterTop + chapterHeight;
        _lastTrackedChapter = visibleChapter;
      }

      if (visibleChapter != null &&
          visibleChapter >= 0 &&
          visibleChapter < _allChapterContents.length) {
        final textLen = _allChapterPlainTexts[visibleChapter].length;
        if (textLen > 0) {
          final chunkOffsets = visibleChapter < _allChapterChunkOffsets.length
              ? _allChapterChunkOffsets[visibleChapter]
              : const <int>[0];
          final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
            chapterIndex: visibleChapter,
            chapterTop: chapterTop,
            chapterHeight: chapterHeight,
            anchorY: anchorY,
            plainTextLength: textLen,
            chunkOffsets: chunkOffsets,
            chunkKeys: _chapterChunkKeys[visibleChapter],
            scrollableTop: scrollableTop,
            currentOffset: viewportTop,
          );
          _chapterProgress = resolved.fraction;
          final charOffset = resolved.charOffset.clamp(0, math.max<int>(0, textLen - 1)).toInt();
          final span = sentenceForOffset(_allChapterSentenceSpans[visibleChapter], charOffset) ??
              SentenceSpan(0, textLen);
          _lastReadingSentenceStart = charOffset;
          _lastReadingSentenceEnd = span.end > charOffset ? span.end : charOffset + 1;
        } else {
          _chapterProgress = 0.0;
          _lastReadingSentenceStart = -1;
          _lastReadingSentenceEnd = -1;
        }
        _lastScrollPosition = viewportTop;
        book.scrollPosition = _lastScrollPosition;
        book.lastReadingSentenceStart = _lastReadingSentenceStart;
        book.lastReadingSentenceEnd = _lastReadingSentenceEnd;

        if (visibleChapter != _currentChapterIndex) {
          _currentChapterIndex = visibleChapter;
          _currentContent = _allChapterContents[visibleChapter];
          _currentPlainText = _allChapterPlainTexts[visibleChapter];
          _sentenceSpans = _allChapterSentenceSpans[visibleChapter];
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
    } catch (_) {
      return;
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
      if (refreshChapter && context != null) {
        updateCurrentChapterFromScroll(context, force: true);
      }
      _saveReadingPositionFromScroll();
    }
  }

  void _saveReadingPositionFromScroll() {
    if (_isTransitioningMode || _isRestoringPosition || _isProgrammaticScroll) return;
    if (!_scrollController.hasClients) return;
    if (_chapterKeys.isEmpty || _allChapterPlainTexts.isEmpty) return;

    final currentOffset = _scrollController.offset;
    final viewportHeight = _scrollController.position.viewportDimension;
    final anchorY = currentOffset + _topReadingAnchorOffset(viewportHeight);

    double scrollableTop = 0.0;
    try {
      scrollableTop = ContinuousScrollHelper.resolveScrollableTop(_scrollController);
    } catch (_) {}

    final scan = ContinuousScrollHelper.scanMountedChapters(
      chapterKeys: _chapterKeys,
      scrollableTop: scrollableTop,
      currentOffset: currentOffset,
      anchorY: anchorY,
      onMeasure: recordChapterHeight,
    );

    final activeIdx = (scan.chapterAtAnchor ?? _currentChapterIndex)
        .clamp(0, _allChapterPlainTexts.length - 1);

    if (activeIdx != _currentChapterIndex) {
      _currentChapterIndex = activeIdx;
      _currentContent = _allChapterContents[activeIdx];
      _currentPlainText = _allChapterPlainTexts[activeIdx];
      _sentenceSpans = _allChapterSentenceSpans[activeIdx];
      notifyListeners();
    }

    final text = _allChapterPlainTexts[activeIdx];
    _lastScrollPosition = currentOffset;
    book.sectionIndex = activeIdx;
    book.scrollPosition = _lastScrollPosition;

    if (text.trim().isEmpty) {
      _chapterProgress = 0.0;
      _lastReadingSentenceStart = -1;
      _lastReadingSentenceEnd = -1;
      book.lastReadingSentenceStart = -1;
      book.lastReadingSentenceEnd = -1;
      unawaited(repository.updateReadingProgress(
        book.id,
        sectionIndex: activeIdx,
        totalPages: _chapters?.length ?? 0,
        scrollPosition: _lastScrollPosition,
        lastReadingSentenceStart: -1,
        lastReadingSentenceEnd: -1,
      ));
      return;
    }

    final chunkOffsets = activeIdx < _allChapterChunkOffsets.length
        ? _allChapterChunkOffsets[activeIdx]
        : const <int>[0];
    final resolved = ContinuousScrollHelper.resolveAnchorPositionInChapter(
      chapterIndex: activeIdx,
      chapterTop: scan.anchorChapterTop,
      chapterHeight: scan.anchorChapterHeight,
      anchorY: anchorY,
      plainTextLength: text.length,
      chunkOffsets: chunkOffsets,
      chunkKeys: _chapterChunkKeys[activeIdx],
      scrollableTop: scrollableTop,
      currentOffset: currentOffset,
    );

    _chapterProgress = resolved.fraction;
    final charOffset = resolved.charOffset.clamp(0, math.max<int>(0, text.length - 1)).toInt();
    final span = sentenceForOffset(_allChapterSentenceSpans[activeIdx], charOffset) ??
        SentenceSpan(0, text.length);
    _lastReadingSentenceStart = charOffset;
    _lastReadingSentenceEnd = span.end > charOffset ? span.end : charOffset + 1;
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

    double fraction = _chapterProgress;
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
        fraction = _fractionForTextOffset(chapterIndex, anchor);
        final span = _sentenceSpanForFraction(chapterIndex, fraction);
        _lastReadingSentenceStart = anchor;
        _lastReadingSentenceEnd = span.end > anchor ? span.end : anchor + 1;
      } else {
        fraction = 0.0;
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

  SentenceSpan _sentenceSpanForFraction(int chapterIndex, double fraction) {
    if (chapterIndex < 0 || chapterIndex >= _allChapterPlainTexts.length) return const SentenceSpan(0, 0);
    final text = _allChapterPlainTexts[chapterIndex];
    if (text.trim().isEmpty) return SentenceSpan(0, text.length);
    final maxIndex = text.length - 1;
    final approxIndex = maxIndex <= 0 ? 0 : (fraction * maxIndex).round().clamp(0, maxIndex);
    final spans = _allChapterSentenceSpans[chapterIndex];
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
    if (_chapterKeys.isEmpty) {
      endModeTransition();
      return;
    }

    final chapterIndex = _currentChapterIndex.clamp(0, _chapterKeys.length - 1);
    if (chapterIndex == 0 && _lastReadingSentenceStart <= 0 && _lastScrollPosition <= 0) {
      final gen = ++_scrollSeekGeneration;
      _restoreGeneration++;
      WidgetsBinding.instance.ensureVisualUpdate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (gen != _scrollSeekGeneration) return;
        if (_scrollController.hasClients && _scrollController.offset > 0.0) {
          _scrollController.jumpTo(0.0);
        }
        _isProgrammaticScroll = false;
        _isRestoringPosition = false;
        _isTransitioningMode = false;
        notifyListeners();
      });
      return;
    }

    final gen = ++_scrollSeekGeneration;
    _restoreGeneration++;
    _seekToChapterInContinuousMode(
      chapterIndex,
      targetCharOffset: _lastReadingSentenceStart >= 0 ? _lastReadingSentenceStart : null,
      targetFraction: _chapterProgress,
      generation: gen,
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
        // In screen-fitted paged mode, position is restored directly via PageSlice in EpubPagedViewer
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

  void cleanup() {
    final resolved = _resolvedFile;
    if (resolved != null) {
      _resolvedFile = null;
      unawaited(BookFileResolver().release(resolved));
      unawaited(() async {
        try {
          final tempDir = await getTemporaryDirectory();
          final mediaDir = Directory('${tempDir.path}/epub_media/${book.id}');
          await BookFileResolver.releaseMedia(
            key: 'epub_${book.id}',
            dir: mediaDir,
          );
        } catch (_) {}
      }());
    }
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
