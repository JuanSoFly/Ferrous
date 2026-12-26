import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:ferrous/features/reader/widgets/ferrous_table_extension.dart';
import 'package:ferrous/features/reader/widgets/table_theme_tokens.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart' as dom;
import 'package:uuid/uuid.dart';
import 'package:ferrous/core/utils/dom_chunker.dart';
import 'package:ferrous/core/utils/table_dom_normalizer.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/services/book_file_resolver.dart';
import 'package:ferrous/features/annotations/annotation_dialog.dart';
import 'package:ferrous/features/annotations/annotation_detail_sheet.dart';
import 'package:ferrous/features/reader/annotation_highlight_helper.dart';
import 'package:ferrous/features/reader/controllers/reader_chrome_controller.dart';
import 'package:ferrous/features/reader/reading_mode_sheet.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/features/reader/widgets/reader_settings_sheet.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/features/reader/controllers/reader_selection_controller.dart';
import 'package:ferrous/features/reader/widgets/reader_selection_menu_builder.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/controllers/html_tts_controller.dart';
import 'package:ferrous/features/reader/html_search_highlight_helper.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/search_highlight_extension.dart';
import 'package:ferrous/features/reader/tts_highlight_extension.dart';
import 'package:ferrous/features/reader/tts_controls_sheet.dart';
import 'package:ferrous/features/reader/widgets/reader_find_bar.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/features/reader/widgets/book_background_texture.dart';
import 'package:ferrous/features/reader/widgets/book_cover_page.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/core/services/diagnostic_logger.dart';
import 'package:ferrous/core/utils/local_file_uri_resolver.dart';
import 'package:ferrous/features/reader/widgets/reader_error_view.dart';

/// Represents a Table of Contents entry extracted from an HTML document.
class HtmlTocEntry {
  final String title;
  final int level;
  final String? anchor;
  final double estimatedFraction;

  const HtmlTocEntry({
    required this.title,
    required this.level,
    this.anchor,
    required this.estimatedFraction,
  });
}

/// Shared base class for HTML-based text readers (DOCX, MOBI, TXT).
abstract class HtmlReaderScreen extends StatefulWidget {
  final Book book;
  final BookRepository repository;

  const HtmlReaderScreen({
    super.key,
    required this.book,
    required this.repository,
  });
}

/// Configuration for HTML reader styling.
class HtmlReaderConfig {
  final double fontSize;
  final double lineHeight;
  final double paragraphSpacing;
  final double webtoonSpacing;
  final String errorPrefix;

  const HtmlReaderConfig({
    this.fontSize = 12.0,
    this.lineHeight = 1.5,
    this.paragraphSpacing = 20.0,
    this.webtoonSpacing = 28.0,
    this.errorPrefix = 'Error',
  });

  static const docx = HtmlReaderConfig(
    fontSize: 12.0,
    lineHeight: 1.5,
    paragraphSpacing: 20.0,
    webtoonSpacing: 28.0,
    errorPrefix: 'Error loading DOCX',
  );

  static const mobi = HtmlReaderConfig(
    fontSize: 12.0,
    lineHeight: 1.8,
    paragraphSpacing: 20.0,
    webtoonSpacing: 28.0,
    errorPrefix: 'Error',
  );
}

/// Single-pass background processing payload for HTML/DOCX documents.
class _HtmlDocProcessParams {
  final String rawHtml;
  final bool applyHyphenation;
  final bool applyIndent;

  const _HtmlDocProcessParams({
    required this.rawHtml,
    required this.applyHyphenation,
    required this.applyIndent,
  });
}

class _HtmlDocProcessResult {
  final String htmlContent;
  final List<String> chunks;
  final List<int> chunkOffsets;
  final String plainText;
  final List<SentenceSpan> sentenceSpans;
  final List<HtmlTocEntry> tocEntries;

  const _HtmlDocProcessResult({
    required this.htmlContent,
    required this.chunks,
    required this.chunkOffsets,
    required this.plainText,
    required this.sentenceSpans,
    required this.tocEntries,
  });
}

abstract class HtmlReaderScreenState<T extends HtmlReaderScreen> extends State<T>
    with WidgetsBindingObserver {
  String? _htmlContent;
  List<String> _baseChunks = const [];
  List<String>? _processedChunks;
  List<int> _chunkStartOffsets = const [];
  bool _processedWithHyphenation = false;
  bool _processedWithIndent = false;
  bool _isLoading = true;
  String? _error;
  final ScrollController _scrollController = ScrollController();
  ResolvedBookFile? _resolvedFile;
  Directory? _docxMediaDir;
  String? _docxMediaKey;
  bool _isExtractingMedia = false;
  bool _pendingCleanupAfterExtraction = false;
  String _plainText = '';
  List<SentenceSpan> _sentenceSpans = const [];
  List<HtmlTocEntry> _tocEntries = const [];
  late ReadingMode _readingMode;
  late double _lastScrollPosition;

  // Shared chrome controller for UI visibility and lock mode
  late final ReaderChromeController _chromeController;
  late ReaderHostData _hostData;
  Offset? _lastDoubleTapLocal;
  late final ReaderSelectionController _selectionController;
  bool _hadSelectionOnTapDown = false;

  // Font preloading
  String _lastLoadedFontKey = '';
  ReaderThemeRepository? _themeRepository;

  // TTS implementation
  late final TtsService _ttsService;
  late final HtmlTtsController _ttsController;

  // Find in document
  late final ChapterSearchController _searchController;
  int _lastSearchNavRevision = -1;
  final Map<int, BuildContext> _mountedChunkContexts = {};

  /// Override to provide reader-specific configuration.
  HtmlReaderConfig get config;

  /// Override to load content from the format-specific API.
  Future<String> loadContent(String path, {String? mediaDir});

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HyphenationHelper.init();
    _hostData = ReaderHostContext.read(context);
    _chromeController = ReaderChromeController(
      manageSystemUi: _hostData.manageSystemUi,
    );
    _selectionController = ReaderSelectionController();
    _searchController = ChapterSearchController()
      ..addListener(_onSearchNavigationChanged);
    _readingMode = widget.book.readingMode;
    _lastScrollPosition = widget.book.scrollPosition;
    _chromeController.addListener(_onChromeChanged);

    double initialRate = ReaderThemeRepository.defaultTtsSpeechRate;
    try {
      initialRate = context.read<ReaderThemeRepository>().ttsSpeechRate;
    } catch (_) {}

    TtsService? leasedTts;
    try {
      final coordinator = context.read<TtsCoordinator>();
      leasedTts = coordinator.acquireLease(
        bookId: widget.book.id,
        bookTitle: widget.book.title,
        initialRate: initialRate,
        stopOnDispose: !_hostData.isBubble,
      );
    } catch (_) {}
    _ttsService = leasedTts ?? TtsService(initialRate: initialRate);
    _ttsController = HtmlTtsController(
      book: widget.book,
      repository: widget.repository,
      ttsService: _ttsService,
      scrollController: _scrollController,
      getPlainText: () => _plainText,
      stopTtsOnDispose: !_hostData.isBubble,
    );

    _loadDocument();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chromeController.enterImmersiveMode();
      // Listen for font changes
      _themeRepository = context.read<ReaderThemeRepository>();
      _themeRepository?.addListener(_onThemeChanged);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextHost = ReaderHostContext.of(context);
    if (nextHost != _hostData) {
      _hostData = nextHost;
      _chromeController.manageSystemUi = _hostData.manageSystemUi;
    }
  }

  @override
  void dispose() {
    _searchController.removeListener(_onSearchNavigationChanged);
    _searchController.dispose();
    _selectionController.dispose();
    _themeRepository?.removeListener(_onThemeChanged);
    _cleanupTempFile();
    _scrollController.dispose();
    _chromeController.removeListener(_onChromeChanged);
    _chromeController.exitToNormalMode();
    _chromeController.dispose();
    _ttsController.dispose();
    _ttsService.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onChromeChanged() {
    if (mounted) setState(() {});
  }

  void _openFindBar() {
    _selectionController.clearSelection();
    _ttsController.setTtsControlsVisible(false);
    _chromeController.setShowChrome(false);
    _searchController.open(chapterIndex: 0);
  }

  void _handleSearchQueryChanged(String query, {bool immediate = false}) {
    final currentOffset = (_scrollController.hasClients &&
            _scrollController.position.maxScrollExtent > 0 &&
            _plainText.isNotEmpty)
        ? ((_scrollController.offset / _scrollController.position.maxScrollExtent)
                .clamp(0.0, 1.0) *
            _plainText.length)
            .round()
        : 0;
    _searchController.updateQuery(
      query,
      chapterIndex: 0,
      plainText: _plainText,
      chunkOffsets: _chunkStartOffsets,
      currentOffset: currentOffset,
      immediate: immediate,
    );
  }

  double? _scrollOffsetForChunk(int chunkIdx, {bool bottom = false}) {
    final ctx = _mountedChunkContexts[chunkIdx];
    if (ctx == null || !ctx.mounted) return null;
    final ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(ro);
    if (viewport == null) return null;
    final top = viewport.getOffsetToReveal(ro, 0.0).offset;
    return bottom ? top + ro.size.height : top;
  }

  double? _estimateRefinedScrollOffset(
    SearchMatch match,
    int totalLen,
    double maxExtent,
  ) {
    if (_mountedChunkContexts.isEmpty || totalLen <= 0 || maxExtent <= 0) {
      return null;
    }
    final mountedIndices = _mountedChunkContexts.keys.toList()..sort();
    int? prevIdx;
    int? nextIdx;
    for (final idx in mountedIndices) {
      if (idx == match.chunkIndex) {
        final top = _scrollOffsetForChunk(idx);
        final bottom = _scrollOffsetForChunk(idx, bottom: true);
        if (top == null || bottom == null) return null;
        final chunkStart =
            idx < _chunkStartOffsets.length ? _chunkStartOffsets[idx] : 0;
        final chunkEnd = idx + 1 < _chunkStartOffsets.length
            ? _chunkStartOffsets[idx + 1]
            : totalLen;
        final span = (chunkEnd - chunkStart).clamp(1, totalLen);
        final within = ((match.start - chunkStart) / span).clamp(0.0, 1.0);
        return (top + (bottom - top) * within).clamp(0.0, maxExtent);
      }
      if (idx < match.chunkIndex) {
        prevIdx = idx;
      } else {
        nextIdx ??= idx;
      }
    }

    if (prevIdx != null && nextIdx != null) {
      final prevBottom = _scrollOffsetForChunk(prevIdx, bottom: true);
      final nextTop = _scrollOffsetForChunk(nextIdx);
      final prevEnd = prevIdx + 1 < _chunkStartOffsets.length
          ? _chunkStartOffsets[prevIdx + 1]
          : 0;
      final nextStart =
          nextIdx < _chunkStartOffsets.length ? _chunkStartOffsets[nextIdx] : totalLen;
      if (prevBottom != null && nextTop != null && nextStart > prevEnd) {
        final frac =
            ((match.start - prevEnd) / (nextStart - prevEnd)).clamp(0.0, 1.0);
        return (prevBottom + (nextTop - prevBottom) * frac).clamp(0.0, maxExtent);
      }
    } else if (prevIdx != null) {
      final prevBottom = _scrollOffsetForChunk(prevIdx, bottom: true);
      final prevEnd = prevIdx + 1 < _chunkStartOffsets.length
          ? _chunkStartOffsets[prevIdx + 1]
          : 0;
      if (prevBottom != null && totalLen > prevEnd) {
        final frac =
            ((match.start - prevEnd) / (totalLen - prevEnd)).clamp(0.0, 1.0);
        return (prevBottom + (maxExtent - prevBottom) * frac)
            .clamp(0.0, maxExtent);
      }
    } else if (nextIdx != null) {
      final nextTop = _scrollOffsetForChunk(nextIdx);
      final nextStart =
          nextIdx < _chunkStartOffsets.length ? _chunkStartOffsets[nextIdx] : totalLen;
      if (nextTop != null && nextStart > 0) {
        final frac = (match.start / nextStart).clamp(0.0, 1.0);
        return (nextTop * frac).clamp(0.0, maxExtent);
      }
    }
    return null;
  }

  void _onSearchNavigationChanged() {
    if (!mounted || !_searchController.isActive) return;
    if (_searchController.navigationRevision == _lastSearchNavRevision) return;
    final match = _searchController.activeMatch;
    if (match == null) return;
    final navRevision = _searchController.navigationRevision;
    _lastSearchNavRevision = navRevision;

    void converge(int remainingAttempts) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_searchController.isActive ||
            _searchController.navigationRevision != navRevision) {
          return;
        }
        if (_searchController.activeMatchKey.currentContext != null) {
          _searchController.maybeEnsureActiveMatchVisible();
          return;
        }
        if (remainingAttempts <= 0 ||
            !_scrollController.hasClients ||
            _plainText.isEmpty) {
          return;
        }
        final pos = _scrollController.position;
        final maxExtent = pos.maxScrollExtent;
        if (maxExtent <= 0) return;

        final refined = _estimateRefinedScrollOffset(
          match,
          _plainText.length,
          maxExtent,
        );
        final fallback =
            (match.start / _plainText.length).clamp(0.0, 1.0) * maxExtent;
        final target = (refined ?? fallback).clamp(0.0, maxExtent);
        if ((target - pos.pixels).abs() < 1.0 && remainingAttempts < 3) {
          return;
        }
        _scrollController.jumpTo(target);
        converge(remainingAttempts - 1);
      });
    }

    converge(3);
  }

  Future<void> _loadDocument() async {
    // Capture theme repository before async operations
    final themeRepo = context.read<ReaderThemeRepository>();
    final shouldHyphenate = themeRepo.config.hyphenation;
    final shouldIndent = themeRepo.config.paragraphIndent;
    final fontFamily = themeRepo.config.fontFamily;
    final fontWeight = themeRepo.config.fontWeight;
    _lastLoadedFontKey = '$fontFamily:$fontWeight';

    // Preload font asynchronously without blocking Frame 1
    unawaited(_preloadFont(fontFamily, fontWeight).then((loaded) {
      if (loaded && mounted) setState(() {});
    }));

    try {
      final resolver = BookFileResolver();
      final resolved = await resolver.resolve(widget.book);
      _resolvedFile = resolved;
      if (!mounted) {
        _cleanupTempFile();
        return;
      }
      final mediaDir = await AppCacheService.getDocxMediaDir(widget.book.id);
      if (!mounted) {
        _cleanupTempFile();
        return;
      }
      _docxMediaDir = mediaDir;
      _docxMediaKey = AppCacheService.docxMediaKey(widget.book.id);
      if (mediaDir != null) {
        BookFileResolver.retainMedia(_docxMediaKey!, dir: mediaDir);
      }
      _isExtractingMedia = true;
      final String rawHtml;
      try {
        rawHtml = await loadContent(resolved.path, mediaDir: mediaDir?.path);
      } finally {
        _isExtractingMedia = false;
        if (!mounted || _pendingCleanupAfterExtraction) {
          _pendingCleanupAfterExtraction = false;
          _cleanupTempFile();
        }
      }
      if (!mounted) return;

      // Single background isolate pass: parse DOM once -> TOC -> indent/hyphenation -> DomChunker.splitDocument -> plainText -> sentences
      final processed = await compute(
        _processHtmlDocumentIsolated,
        _HtmlDocProcessParams(
          rawHtml: rawHtml,
          applyHyphenation: shouldHyphenate,
          applyIndent: shouldIndent,
        ),
      );

      if (!mounted) return;
      setState(() {
        _htmlContent = processed.htmlContent;
        _baseChunks = processed.chunks;
        _processedChunks = processed.chunks;
        _chunkStartOffsets = processed.chunkOffsets;
        _plainText = processed.plainText;
        _sentenceSpans = processed.sentenceSpans;
        _processedWithHyphenation = shouldHyphenate;
        _processedWithIndent = shouldIndent;
        _tocEntries = processed.tocEntries;
        _isLoading = false;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        _restoreScrollPosition();
      });
    } catch (e, stack) {
      DiagnosticLogger.instance.logError(widget.book.format.toUpperCase(), e, stack);
      if (!mounted) {
        _cleanupTempFile();
        return;
      }
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  /// Called when theme settings change - preload font if it changed,
  /// recompute hyphenation if the setting was toggled.
  void _onThemeChanged() {
    final themeRepo = _themeRepository;
    if (themeRepo != null &&
        _ttsService.state == TtsState.stopped &&
        (_ttsService.rate - themeRepo.ttsSpeechRate).abs() > 0.001) {
      unawaited(_ttsService.setRate(themeRepo.ttsSpeechRate, immediateRestart: true));
    }
    final themeConfig = themeRepo?.config;
    if (themeConfig == null) return;

    // Handle font family and weight changes
    final newFontFamily = themeConfig.fontFamily;
    final newFontWeight = themeConfig.fontWeight;
    final newFontKey = '$newFontFamily:$newFontWeight';
    if (newFontFamily.isNotEmpty && newFontKey != _lastLoadedFontKey) {
      _lastLoadedFontKey = newFontKey;
      _preloadFont(newFontFamily, newFontWeight).then((loaded) {
        if (loaded && mounted) setState(() {});
      });
    }

    // Handle hyphenation and paragraph indent toggles at runtime
    if (_htmlContent != null) {
      final shouldHyphenate = themeConfig.hyphenation;
      final shouldIndent = themeConfig.paragraphIndent;

      if (shouldHyphenate != _processedWithHyphenation ||
          shouldIndent != _processedWithIndent) {
        if (!shouldHyphenate && _processedWithHyphenation == false) {
          // <p-indent> visibility is already gated live in TagExtension; zero re-parse needed!
          setState(() {
            _processedWithIndent = shouldIndent;
          });
        } else {
          compute(
            _reprocessChunksIsolated,
            (
              chunks: _baseChunks,
              hyphenation: shouldHyphenate,
              paragraphIndent: shouldIndent,
            ),
          ).then((result) {
            if (mounted) {
              setState(() {
                _processedChunks = result;
                _processedWithHyphenation = shouldHyphenate;
                _processedWithIndent = shouldIndent;
              });
            }
          });
        }
      }
    }
  }

  /// Preload the specified font family and weight to ensure it's available before rendering.
  Future<bool> _preloadFont(String fontFamily, int fontWeight) async {
    try {
      ReaderFontHelper.resolveFont(fontFamily, fontWeight);
      ReaderFontHelper.resolveBoldFont(fontFamily, fontWeight);
      final loaded = await GoogleFonts.pendingFonts();
      return loaded.isNotEmpty;
    } catch (e) {
      debugPrint('Failed to preload font $fontFamily ($fontWeight): $e');
      return false;
    }
  }

  void _cleanupTempFile() {
    if (_isExtractingMedia) {
      _pendingCleanupAfterExtraction = true;
      return;
    }
    final resolved = _resolvedFile;
    final mediaDir = _docxMediaDir;
    final mediaKey = _docxMediaKey;
    _resolvedFile = null;
    _docxMediaDir = null;
    _docxMediaKey = null;
    try {
      if (resolved != null) {
        unawaited(BookFileResolver().release(resolved));
      }
      if (mediaDir != null && mediaKey != null) {
        unawaited(BookFileResolver.releaseMedia(
          key: mediaKey,
          dir: mediaDir,
        ));
      }
    } catch (_) {
      // Ignore cleanup failures
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _saveScrollProgress();
      _ttsController.saveCurrentTtsSentence();
    }
  }

  (Offset localPos, Size viewportSize) _resolveLocalTap(
    Offset globalPosition,
    Offset fallbackLocal,
  ) {
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox != null && renderBox.hasSize) {
      return (renderBox.globalToLocal(globalPosition), renderBox.size);
    }
    return (fallbackLocal, MediaQuery.sizeOf(context));
  }

  void _handleTapUp(TapUpDetails details) {
    if (_searchController.isActive) {
      FocusScope.of(context).unfocus();
      return;
    }
    final (localPos, viewportSize) =
        _resolveLocalTap(details.globalPosition, details.localPosition);
    if (_chromeController.isCenterTapLocal(localPos, viewportSize)) {
      _chromeController.toggleChrome();
      if (!_chromeController.showChrome) {
        _ttsController.setTtsControlsVisible(false);
      }
    }
  }

  void _handleDoubleTapDown(TapDownDetails details) {
    final (localPos, _) =
        _resolveLocalTap(details.globalPosition, details.localPosition);
    _lastDoubleTapLocal = localPos;
  }

  void _handleDoubleTap() {
    if (!_chromeController.isLocked) return;
    final position = _lastDoubleTapLocal;
    if (position == null) return;
    final renderBox = context.findRenderObject() as RenderBox?;
    final viewportSize = (renderBox != null && renderBox.hasSize)
        ? renderBox.size
        : MediaQuery.sizeOf(context);
    if (_chromeController.isCenterTapLocal(position, viewportSize)) {
      _toggleLockModeWithFeedback();
    }
  }

  void _toggleLockModeWithFeedback() {
    final isLocked = _chromeController.toggleLockMode();
    if (isLocked) {
      _ttsController.setTtsControlsVisible(false);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isLocked
                ? 'Lock mode on. Double-tap center to unlock.'
                : 'Lock mode off.',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _showReadingModePicker() async {
    _selectionController.clearSelection();
    final selected = await showReadingModeSheet(
      context,
      current: _readingMode,
      formatType: ReaderFormatType.text,
    );
    if (selected == null || selected == _readingMode) return;
    setState(() => _readingMode = selected);
    widget.repository.updateReadingProgress(
      widget.book.id,
      readingMode: selected,
    );
  }

  void _showSettingsSheet() {
    _selectionController.clearSelection();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showAmbianceModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        wrapInFrame: false,
        builder: (context) => const ReaderSettingsSheet(),
      );
    });
  }

  void _restoreScrollPosition() {
    if (!_scrollController.hasClients) return;
    if (_lastScrollPosition <= 0) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    final clamped = _lastScrollPosition.clamp(0.0, maxExtent);
    _scrollController.jumpTo(clamped);
  }

  void _saveScrollProgress() {
    if (!_scrollController.hasClients) return;
    final currentScroll = _scrollController.offset;
    _lastScrollPosition = currentScroll;
    final text = _plainText;
    if (text.trim().isNotEmpty) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final fraction = maxExtent <= 0 ? 0.0 : (currentScroll / maxExtent);
      final maxIndex = text.length - 1;
      final approxIndex =
          maxIndex <= 0 ? 0 : (fraction * maxIndex).floor().clamp(0, maxIndex);
      final span =
          sentenceForOffset(_sentenceSpans, approxIndex) ?? SentenceSpan(0, text.length);
      widget.repository.updateReadingProgress(
        widget.book.id,
        currentPage: 1,
        totalPages: 1,
        scrollPosition: currentScroll,
        lastReadingSentenceStart: span.start,
        lastReadingSentenceEnd: span.end,
      );
      return;
    }
    widget.repository.updateReadingProgress(
      widget.book.id,
      currentPage: 1,
      totalPages: 1,
      scrollPosition: currentScroll,
    );
  }

  void _scrollToFraction(double fraction) {
    _selectionController.clearSelection();
    if (!_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    final target = (fraction * maxExtent).clamp(0.0, maxExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  void _scrollToAnchor(String anchor) {
    final cleanAnchor = anchor.replaceAll('#', '').toLowerCase();
    if (cleanAnchor.isEmpty) return;

    for (final entry in _tocEntries) {
      if (entry.anchor?.toLowerCase() == cleanAnchor) {
        _scrollToFraction(entry.estimatedFraction);
        return;
      }
    }

    final html = _htmlContent;
    if (html != null && _scrollController.hasClients) {
      final matchPatterns = [
        'id="$cleanAnchor"',
        "id='$cleanAnchor'",
        'name="$cleanAnchor"',
        "name='$cleanAnchor'",
      ];
      int targetIdx = -1;
      final lowerHtml = html.toLowerCase();
      for (final pat in matchPatterns) {
        final pos = lowerHtml.indexOf(pat);
        if (pos != -1) {
          targetIdx = pos;
          break;
        }
      }
      if (targetIdx != -1) {
        final fraction = (targetIdx / html.length).clamp(0.0, 1.0);
        _scrollToFraction(fraction);
      }
    }
  }

  void _showTocSheet() {
    _selectionController.clearSelection();
    if (_tocEntries.isEmpty) return;

    showAmbianceModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      wrapInFrame: false,
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          initialChildSize: 0.6,
          minChildSize: 0.3,
          maxChildSize: 0.9,
          expand: false,
          builder: (context, sheetScrollController) {
            final theme = Theme.of(context);
            final ambiance = context.ambiance;
            final isEInk = ambiance.isEInk;
            final isConsole = ambiance.appTheme == AppTheme.console;

            return AmbianceSheetFrame(
              showDragHandle: !isEInk,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                    child: Row(
                      children: [
                        Icon(
                          Icons.list,
                          size: 22,
                          color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          isConsole ? '// TABLE OF CONTENTS' : 'Table of Contents',
                          style: isEInk
                              ? GoogleFonts.robotoSlab(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 18,
                                  color: EInkTokens.carbonInk,
                                )
                              : theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: Icon(Icons.close, color: isEInk ? EInkTokens.carbonInk : null),
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(sheetContext),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
                    color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
                  ),
                  Expanded(
                    child: ListView.separated(
                      controller: sheetScrollController,
                      itemCount: _tocEntries.length,
                      separatorBuilder: (context, index) => Divider(
                        height: 1,
                        thickness: ambiance.surface.hairlineBorderWidth,
                        color: isEInk ? const Color(0xFFC2BEB4) : ambiance.surface.dividerColor,
                      ),
                      itemBuilder: (context, index) {
                        final entry = _tocEntries[index];
                        final indent = ((entry.level - 1).clamp(0, 4)) * 16.0;
                        final isH1 = entry.level == 1;

                        return ListTile(
                          contentPadding: EdgeInsets.only(
                            left: 16.0 + indent,
                            right: 16.0,
                          ),
                          title: Text(
                            entry.title,
                            style: isEInk
                                ? GoogleFonts.robotoSlab(
                                    fontWeight: isH1 ? FontWeight.bold : FontWeight.normal,
                                    fontSize: isH1 ? 15.0 : 14.0,
                                    color: const Color(0xFF1A1A18),
                                  )
                                : TextStyle(
                                    fontWeight: isH1 ? FontWeight.bold : FontWeight.normal,
                                    fontSize: isH1 ? 15.0 : 14.0,
                                  ),
                          ),
                          trailing: entry.estimatedFraction > 0.0
                              ? Text(
                                  '${(entry.estimatedFraction * 100).toStringAsFixed(0)}%',
                                  style: isEInk
                                      ? const TextStyle(
                                          color: Color(0xFF3D3C38),
                                          fontSize: 12,
                                        )
                                      : theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                )
                              : null,
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _scrollToFraction(entry.estimatedFraction);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showAnnotationDialog(String selectedText) async {
    final result = await showAmbianceDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => AnnotationDialog(selectedText: selectedText),
    );

    if (result != null && mounted) {
      final note = (result['note'] as String?)?.trim();
      final color = result['color'] as int? ?? 0xFFFFF176;

      final cleanSelected = selectedText.replaceAll(RegExp(r'[\u00AD\u2010]|&shy;'), '');
      int start = _plainText.indexOf(cleanSelected);
      if (start == -1) start = _plainText.indexOf(selectedText);
      int end = start != -1 ? start + cleanSelected.length : cleanSelected.length;
      if (start == -1) start = 0;

      final annotation = Annotation(
        id: const Uuid().v4(),
        bookId: widget.book.id,
        selectedText: selectedText,
        note: note != null && note.isNotEmpty ? note : null,
        chapterIndex: widget.book.sectionIndex,
        startOffset: start,
        endOffset: end,
        color: color,
        createdAt: DateTime.now(),
      );

      await context.read<AnnotationRepository>().addAnnotation(annotation);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Annotation saved'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  static List<String> _reprocessChunksIsolated(
    ({List<String> chunks, bool hyphenation, bool paragraphIndent}) params,
  ) {
    return params.chunks
        .map(
          (chunk) => HyphenationHelper.processHtmlAndIndent(
            chunk,
            applyHyphenation: params.hyphenation,
            applyIndent: params.paragraphIndent,
            alreadyDefragmented: true,
            alreadyIndentTagged: true,
          ),
        )
        .toList(growable: false);
  }

  static _HtmlDocProcessResult _processHtmlDocumentIsolated(_HtmlDocProcessParams params) {
    final rawHtml = params.rawHtml;
    if (rawHtml.trim().isEmpty) {
      return const _HtmlDocProcessResult(
        htmlContent: '',
        chunks: [''],
        chunkOffsets: [0],
        plainText: '',
        sentenceSpans: [],
        tocEntries: [],
      );
    }

    final document = html_parser.parse(rawHtml);
    document.querySelectorAll('script,style,noscript').forEach((e) => e.remove());

    // Extract TOC from the already-parsed DOM (zero extra html_parser.parse!)
    final tocEntries = _extractTocFromDocument(document, rawHtml);

    // Always tag <p-indent> once (visibility is toggled live via TagExtension);
    // apply hyphenation in the same single DOM walk when enabled.
    final body = document.body ?? document.documentElement;
    if (body != null) {
      TableDomNormalizer.normalize(body);
      if (params.applyHyphenation) {
        HyphenationHelper.processElement(
          body,
          applyHyphenation: true,
          applyIndent: true,
        );
      } else {
        HyphenationHelper.injectIndentTagsInDom(body);
      }
    }

    const headContent = '<head><meta charset="utf-8"></head>';
    final bodyHtml = body?.innerHtml ?? rawHtml;
    final fullHtml = '<!DOCTYPE html><html>$headContent<body>$bodyHtml</body></html>';

    // Single-DOM-pass chunking + plainText extraction (minSplitLength: 8000 for lazy ListView.builder)
    final chunkResult = DomChunker.splitDocument(
      document,
      headContent: headContent,
      minSplitLength: 8000,
      fallbackFullHtml: fullHtml,
    );
    final plainText = chunkResult.plainText;
    final sentenceSpans = splitIntoSentences(plainText);

    return _HtmlDocProcessResult(
      htmlContent: fullHtml,
      chunks: chunkResult.chunks,
      chunkOffsets: chunkResult.chunkStartOffsets,
      plainText: plainText,
      sentenceSpans: sentenceSpans,
      tocEntries: tocEntries,
    );
  }

  static List<HtmlTocEntry> _extractTocFromDocument(dom.Document document, String html) {
    final totalLength = html.length;
    if (totalLength == 0) return const [];

    final entries = <HtmlTocEntry>[];
    final seenTitles = <String>{};

    // 1. Look for explicit TOC elements / links (from DOCX <a class="toc-link">, <p class="toc-entry">)
    final tocElements = document.querySelectorAll('.toc-entry, .toc-link');
    if (tocElements.isNotEmpty) {
      for (final elem in tocElements) {
        final text = elem.text.trim();
        if (text.isEmpty || seenTitles.contains(text)) continue;

        var level = 1;
        final className = elem.className.toLowerCase();
        if (className.contains('level-2') || className.contains('toc2') || className.contains('toc-2')) {
          level = 2;
        } else if (className.contains('level-3') || className.contains('toc3') || className.contains('toc-3')) {
          level = 3;
        } else if (className.contains('level-4') || className.contains('toc4') || className.contains('toc-4')) {
          level = 4;
        }

        final anchor = elem.attributes['href']?.replaceAll('#', '') ??
            elem.querySelector('a')?.attributes['href']?.replaceAll('#', '');

        double fraction = 0.0;
        if (anchor != null && anchor.isNotEmpty) {
          final targetIndex = html.indexOf(anchor);
          if (targetIndex != -1) {
            fraction = (targetIndex / totalLength).clamp(0.0, 1.0);
          }
        }
        if (fraction == 0.0) {
          final textIndex = html.indexOf(text);
          if (textIndex != -1) {
            fraction = (textIndex / totalLength).clamp(0.0, 1.0);
          }
        }

        seenTitles.add(text);
        entries.add(HtmlTocEntry(
          title: text,
          level: level,
          anchor: anchor,
          estimatedFraction: fraction,
        ));
      }
    }

    // 2. Document Headings (h1, h2, h3, h4, h5, h6)
    final headings = document.querySelectorAll('h1, h2, h3, h4, h5, h6');
    for (final h in headings) {
      final text = h.text.trim();
      if (text.isEmpty || seenTitles.contains(text)) continue;
      if (h.className.contains('toc-heading')) continue; // Skip TOC title block

      final tagName = h.localName?.toLowerCase() ?? 'h1';
      final level = int.tryParse(tagName.replaceAll('h', '')) ?? 1;

      final anchor = h.id.isNotEmpty
          ? h.id
          : (h.querySelector('a[id]')?.attributes['id'] ??
              h.previousElementSibling?.attributes['id']);

      double fraction = 0.0;
      final indexInHtml = html.indexOf(h.outerHtml);
      if (indexInHtml != -1) {
        fraction = (indexInHtml / totalLength).clamp(0.0, 1.0);
      } else {
        final textIndex = html.indexOf(text);
        if (textIndex != -1) {
          fraction = (textIndex / totalLength).clamp(0.0, 1.0);
        }
      }

      seenTitles.add(text);
      entries.add(HtmlTocEntry(
        title: text,
        level: level,
        anchor: anchor,
        estimatedFraction: fraction,
      ));
    }

    // Keep chronological document order
    entries.sort((a, b) => a.estimatedFraction.compareTo(b.estimatedFraction));
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final paperTexture = context.select<ReaderThemeRepository, String>((r) => r.config.paperTexture);
    final showBookSpine = context.select<ReaderThemeRepository, bool>((r) => r.config.showBookSpine);
    final readerLayer = Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTapDown: _handleDoubleTapDown,
        onDoubleTap: _handleDoubleTap,
        child: RepaintBoundary(
          child: RealBookBackground(
            textureId: paperTexture,
            showSpine: showBookSpine,
            child: _buildBody(),
          ),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([
        _chromeController,
        _ttsController,
        _searchController,
      ]),
      child: readerLayer,
      builder: (context, child) {
        final showFindBar = _searchController.isActive && !_chromeController.isLocked;
        final showChrome = !showFindBar && _chromeController.showChrome && !_chromeController.isLocked;
        final showTtsControls = showChrome && _ttsController.showTtsControls;

        return Scaffold(
          resizeToAvoidBottomInset: false,
          body: PopScope(
            canPop: !_searchController.isActive,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop) {
                if (_searchController.isActive) {
                  _searchController.close();
                }
                return;
              }
              _saveScrollProgress();
              _ttsController.saveCurrentTtsSentence();
            },
            child: Stack(
              children: [
                child!,
                if (showFindBar)
                  SelectionContainer.disabled(
                    child: ReaderFindBar(
                      searchController: _searchController,
                      hintText: 'Find in document...',
                      onQueryChanged: _handleSearchQueryChanged,
                      onClose: _searchController.close,
                    ),
                  ),
                if (showChrome) SelectionContainer.disabled(child: _buildTopBar()),
                if (showTtsControls)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: SelectionContainer.disabled(
                      child: Consumer<ReaderThemeRepository>(
                        builder: (context, themeRepo, _) => TtsControlsSheet(
                          ttsService: _ttsController.ttsService,
                          textToSpeak: '',
                          resolveTextToSpeak: () => _ttsController.resolveTtsText(),
                          onStart: () async {
                            await _ttsController.startPlayback();
                          },
                          isContinuous: _ttsController.ttsContinuous,
                          isFollowMode: _ttsController.ttsFollowMode,
                          isTapToStart: _ttsController.tapToStartEnabled,
                          onContinuousChanged: _ttsController.setTtsContinuous,
                          onFollowModeChanged: _ttsController.setTtsFollowMode,
                          onTapToStartChanged: _ttsController.setTapToStartEnabled,
                          onClose: _ttsController.closeTtsControls,
                          onRateChanged: themeRepo.setTtsSpeechRate,
                          highlightMode: themeRepo.highlightMode,
                          onHighlightModeChanged: themeRepo.setTtsHighlightMode,
                          highlightStyle: themeRepo.highlightStyle,
                          onHighlightStyleChanged: themeRepo.setTtsHighlightStyle,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      final currentTheme = context.watch<AppTheme?>();
      final isEInk = currentTheme == AppTheme.eInk;
      return ReaderErrorView(
        formatTitle: widget.book.format.toUpperCase(),
        error: _error!,
        isEInk: isEInk,
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (scrollNotification) {
        if (scrollNotification is ScrollStartNotification && scrollNotification.dragDetails != null) {
          _selectionController.clearSelection();
        }
        if (scrollNotification is ScrollEndNotification) {
          _saveScrollProgress();
        }
        return true;
      },
      child: SelectionArea(
        key: _selectionController.keyForContinuous(0),
        onSelectionChanged: (content) {
          _selectionController.updateSelection('continuous-0', content);
        },
        contextMenuBuilder: (context, selectableRegionState) => ReaderSelectionMenuBuilder.build(
          context: context,
          selectableRegionState: selectableRegionState,
          selectedContent: _selectionController.selectedContent,
          onAnnotate: _showAnnotationDialog,
          onSelectionCleared: () => _selectionController.updateSelection('continuous-0', null),
        ),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapDown: (details) {
            _hadSelectionOnTapDown = _selectionController.hasSelection;
          },
          onTapCancel: () {
            _hadSelectionOnTapDown = false;
          },
          onTapUp: (details) {
            if (_hadSelectionOnTapDown || _selectionController.tryDismissSelection()) {
              _hadSelectionOnTapDown = false;
              return;
            }
            _hadSelectionOnTapDown = false;
            _handleTapUp(details);
          },
          child: Consumer<ReaderThemeRepository>(
            builder: (context, themeRepo, _) {
              final themeConfig = themeRepo.config;
              final annotationRepo = context.watch<AnnotationRepository>();
              final bookAnnotations = annotationRepo.getAnnotationsForBook(widget.book.id);
              final spacing = themeConfig.paragraphSpacing;

              // Margins
              final horizontalMargin = themeConfig.pageMargins ? 16.0 : 0.0;

              final activeChunks = (_processedChunks != null && _processedChunks!.isNotEmpty)
                  ? _processedChunks!
                  : (_baseChunks.isNotEmpty ? _baseChunks : [_htmlContent ?? '']);

              AppTheme? currentTheme;
              try {
                currentTheme = context.watch<AppTheme?>();
              } catch (_) {}
              final contextAmbiance = context.ambiance;
              final ambiance = (currentTheme != null && contextAmbiance.appTheme != currentTheme)
                  ? AppAmbianceTheme.forTheme(currentTheme)
                  : contextAmbiance;
              final isEInk = ambiance.isEInk;
              final textureInfo = BookTextures.getById(themeConfig.paperTexture);
              final useEInkPaperPalette =
                  isEInk && themeConfig.paperTexture == BookTextures.none;
              final effectiveTextColor = themeConfig.paperTexture != BookTextures.none
                  ? textureInfo.textColor
                  : (useEInkPaperPalette
                      ? EInkTokens.carbonInk
                      : Theme.of(context).colorScheme.onSurface);

              final fontData = ReaderFontHelper.resolveFont(
                themeConfig.fontFamily,
                themeConfig.fontWeight,
              );
              final boldFontData = ReaderFontHelper.resolveBoldFont(
                themeConfig.fontFamily,
                themeConfig.fontWeight,
              );
              final tableTokens = TableThemeTokens.resolve(
                context,
                themeConfig,
                isEInk: isEInk,
              );
              final linkColor = useEInkPaperPalette
                  ? EInkTokens.carbonInk
                  : (themeConfig.paperTexture != BookTextures.none
                      ? textureInfo.textColor
                      : Theme.of(context).colorScheme.primary);

              Future<void> handleLinkTap(
                String? url,
                Map<String, String> attributes,
                dom.Element? element,
              ) async {
                if (url == null || url.isEmpty) return;
                if (url.startsWith('#')) {
                  _scrollToAnchor(url);
                } else {
                  final uri = Uri.tryParse(url);
                  if (uri != null && await canLaunchUrl(uri)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                }
              }

              final fileImageExtension = TagExtension(
                tagsToExtend: {'img'},
                builder: (ctx) {
                  final src = ctx.attributes['src']?.trim() ?? '';
                  final alt = ctx.attributes['alt'];
                  if (src.isEmpty) return const SizedBox.shrink();

                  ImageProvider? provider;
                  if (src.startsWith('data:image/')) {
                    final commaIdx = src.indexOf(',');
                    if (commaIdx != -1) {
                      try {
                        provider = MemoryImage(
                          base64Decode(src.substring(commaIdx + 1).trim()),
                        );
                      } catch (_) {
                        provider = null;
                      }
                    }
                  } else if (src.startsWith('file://') && _docxMediaDir != null) {
                    final file = LocalFileUriResolver.resolveExistingFile(
                      src,
                      allowedRootDir: _docxMediaDir,
                    );
                    if (file != null) {
                      provider = FileImage(file);
                    }
                  }

                  if (provider == null) {
                    if (alt != null && alt.isNotEmpty) {
                      return Text(
                        alt,
                        style: const TextStyle(fontStyle: FontStyle.italic),
                      );
                    }
                    return const SizedBox.shrink();
                  }

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6.0),
                    child: Image(
                      image: provider,
                      fit: BoxFit.contain,
                      alignment: Alignment.center,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (context, error, stackTrace) {
                        if (alt != null && alt.isNotEmpty) {
                          return Text(
                            alt,
                            style: const TextStyle(fontStyle: FontStyle.italic),
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    ),
                  );
                },
              );

              HtmlExtension buildTtsExtension({required bool forFullView}) {
                return TtsHighlightExtension.build(
                  isSpeaking: () =>
                      _ttsController.ttsService.state != TtsState.stopped,
                  isPaged: false,
                  ttsHighlightKey:
                      forFullView ? null : _ttsController.ttsHighlightKey,
                  highlightStyle: themeRepo.highlightStyle,
                  primaryColor: Theme.of(context).colorScheme.primary,
                  isEInk: isEInk,
                  ambiance: ambiance,
                );
              }

              final annotationExtension = TagExtension.inline(
                tagsToExtend: {AnnotationHighlightHelper.highlightTag},
                builder: (ctx) {
                  final text = ctx.node.text ?? '';
                  final id = ctx.attributes['data-id'] ?? '';
                  final colorVal =
                      int.tryParse(ctx.attributes['data-color'] ?? '') ??
                          0xFFFFF176;
                  final resolvedVal = AnnotationColorPalette.resolveColorForTheme(
                    ambiance.appTheme,
                    colorVal,
                  );
                  final color = Color(resolvedVal);
                  final fillAlpha = AnnotationColorPalette.highlightFillAlphaFor(
                    ambiance.appTheme,
                  );
                  final style =
                      ctx.style?.generateTextStyle() ?? const TextStyle();
                  final highlightStyle = style.copyWith(
                    backgroundColor:
                        isEInk ? color : color.withValues(alpha: fillAlpha),
                    color: isEInk
                        ? AnnotationColorPalette.eInkForegroundFor(resolvedVal)
                        : null,
                  );

                  void handleTap() {
                    final all = annotationRepo.getAllAnnotations();
                    final target = all.cast<Annotation?>().firstWhere(
                          (a) => a?.id == id,
                          orElse: () => null,
                        );
                    if (target != null) {
                      showAnnotationDetailSheet(context, target);
                    }
                  }

                  final children = ctx.inlineSpanChildren;
                  if (children != null && children.isNotEmpty) {
                    final styledChildren = isEInk
                        ? AnnotationColorPalette.recolorInlineSpans(
                            children,
                            color: AnnotationColorPalette.eInkForegroundFor(
                              resolvedVal,
                            ),
                            backgroundColor: color,
                          )
                        : children;
                    return TextSpan(
                      children: styledChildren,
                      style: highlightStyle,
                      recognizer: TapGestureRecognizer()..onTap = handleTap,
                    );
                  }
                  return TextSpan(
                    text: text,
                    style: highlightStyle,
                    recognizer: TapGestureRecognizer()..onTap = handleTap,
                  );
                },
              );

              final liveTtsExtension = buildTtsExtension(forFullView: false);
              final primaryColor = Theme.of(context).colorScheme.primary;
              final searchExtension = SearchHighlightExtension.build(
                searchController: _searchController,
                isPaged: false,
                primaryColor: primaryColor,
                isEInk: isEInk,
                ambiance: ambiance,
              );
              final fullViewSearchExtension = SearchHighlightExtension.build(
                searchController: _searchController,
                isPaged: true,
                primaryColor: primaryColor,
                isEInk: isEInk,
                ambiance: ambiance,
              );

              final extensions = [
                fileImageExtension,
                FerrousTableExtension(
                  themeConfig: themeConfig,
                  fontData: fontData,
                  boldFontData: boldFontData,
                  tokens: tableTokens,
                  linkColor: linkColor,
                  onLinkTap: handleLinkTap,
                  cellExtensionsBuilder: ({
                    required isNested,
                    required forFullView,
                  }) =>
                      [
                    fileImageExtension,
                    forFullView
                        ? buildTtsExtension(forFullView: true)
                        : liveTtsExtension,
                    forFullView ? fullViewSearchExtension : searchExtension,
                    annotationExtension,
                  ],
                ),
                TagExtension.inline(
                  tagsToExtend: {'p-indent', 'indent'},
                  builder: (ctx) {
                    if (!themeConfig.paragraphIndent) {
                      return const TextSpan(text: '');
                    }
                    final indentWidth =
                        (themeConfig.fontSize * 1.6).clamp(18.0, 42.0);
                    return WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: SizedBox(
                        width: indentWidth,
                        height: 1.0,
                      ),
                    );
                  },
                ),
                liveTtsExtension,
                searchExtension,
                annotationExtension,
              ];

              final htmlStyles = {
                "body": Style(
                  fontSize: FontSize(themeConfig.fontSize),
                  lineHeight: LineHeight(themeConfig.lineHeight),
                  fontFamily: fontData.fontFamily,
                  fontFamilyFallback: fontData.fontFamilyFallback,
                  fontWeight: fontData.fontWeight,
                  color: effectiveTextColor,
                  textAlign: _parseTextAlign(themeConfig.textAlign),
                  letterSpacing: themeConfig.wordSpacing,
                  padding: HtmlPaddings.zero,
                  margin: Margins.zero,
                ),
                "b": Style(
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  fontWeight: boldFontData.fontWeight,
                ),
                "strong": Style(
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  fontWeight: boldFontData.fontWeight,
                ),
                "a": Style(
                  color: isEInk ? const Color(0xFF1A1A18) : Theme.of(context).colorScheme.primary,
                ),
                "tts-highlight": Style(
                  backgroundColor: Colors.transparent,
                  margin: Margins.zero,
                  padding: HtmlPaddings.zero,
                ),
                "p": Style(
                  margin: Margins.only(
                    bottom: spacing,
                    top: 0,
                  ),
                  textAlign: _parseTextAlign(themeConfig.textAlign),
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                ),
                "div": Style(
                  margin: Margins.only(
                    bottom: spacing,
                    top: 0,
                  ),
                  textAlign: _parseTextAlign(themeConfig.textAlign),
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                ),
                "span": Style(
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                ),
                "img": Style(
                  width: Width(100, Unit.percent),
                  margin: Margins.only(bottom: 24.0),
                ),
                "h1": Style(
                  fontSize: FontSize(themeConfig.fontSize * 1.5),
                  fontWeight: boldFontData.fontWeight,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                  margin: Margins.only(top: 24, bottom: 12),
                ),
                "h2": Style(
                  fontSize: FontSize(themeConfig.fontSize * 1.35),
                  fontWeight: boldFontData.fontWeight,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                  margin: Margins.only(top: 20, bottom: 10),
                ),
                "h3": Style(
                  fontSize: FontSize(themeConfig.fontSize * 1.2),
                  fontWeight: boldFontData.fontWeight,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                  margin: Margins.only(top: 18, bottom: 8),
                ),
                "h4": Style(
                  fontSize: FontSize(themeConfig.fontSize * 1.1),
                  fontWeight: boldFontData.fontWeight,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                  margin: Margins.only(top: 16, bottom: 8),
                ),
                "ul": Style(
                  padding: HtmlPaddings.only(left: 20),
                  margin: Margins.only(bottom: spacing, top: 0),
                ),
                "ol": Style(
                  padding: HtmlPaddings.only(left: 20),
                  margin: Margins.only(bottom: spacing, top: 0),
                ),
                "li": Style(
                  fontSize: FontSize(themeConfig.fontSize),
                  lineHeight: LineHeight(themeConfig.lineHeight),
                  fontFamily: fontData.fontFamily,
                  fontFamilyFallback: fontData.fontFamilyFallback,
                  fontWeight: fontData.fontWeight,
                  color: effectiveTextColor,
                  backgroundColor: isEInk ? Colors.transparent : null,
                  margin: Margins.only(bottom: 6),
                ),
                "table": Style(
                  width: Width(100, Unit.percent),
                  margin: Margins.zero,
                  padding: HtmlPaddings.zero,
                ),
                "th": Style(
                  padding: HtmlPaddings.symmetric(horizontal: 10.0, vertical: 7.0),
                  backgroundColor: tableTokens.headerBackground,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  fontWeight: boldFontData.fontWeight,
                  fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
                  lineHeight: LineHeight(1.32),
                  textAlign: TextAlign.left,
                  color: tableTokens.textColor,
                  border: Border.all(
                    color: tableTokens.cellBorderColor,
                    width: tableTokens.cellBorderWidth,
                  ),
                ),
                "td": Style(
                  padding: HtmlPaddings.symmetric(horizontal: 10.0, vertical: 7.0),
                  fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
                  lineHeight: LineHeight(1.32),
                  textAlign: TextAlign.left,
                  color: tableTokens.textColor,
                  border: Border.all(
                    color: tableTokens.cellBorderColor,
                    width: tableTokens.cellBorderWidth,
                  ),
                ),
                "td p": Style(
                  margin: Margins.only(top: 0.0, bottom: 4.0),
                  textAlign: TextAlign.left,
                  fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
                  lineHeight: LineHeight(1.32),
                  color: tableTokens.textColor,
                ),
                "th p": Style(
                  margin: Margins.only(top: 0.0, bottom: 4.0),
                  textAlign: TextAlign.left,
                  fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
                  lineHeight: LineHeight(1.32),
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  fontWeight: boldFontData.fontWeight,
                  color: tableTokens.textColor,
                ),
                "blockquote": Style(
                  margin: Margins.symmetric(horizontal: 16, vertical: 8),
                  padding: HtmlPaddings.all(12),
                  color: effectiveTextColor,
                  backgroundColor: useEInkPaperPalette
                      ? const Color(0xFFE0DCD3)
                      : (themeConfig.paperTexture != BookTextures.none
                          ? tableTokens.headerBackground
                          : Theme.of(context).colorScheme.surfaceContainer),
                  border: Border(
                    left: BorderSide(
                      color: useEInkPaperPalette
                          ? const Color(0xFF1A1A18)
                          : (themeConfig.paperTexture != BookTextures.none
                              ? tableTokens.outerBorderColor
                              : Theme.of(context).colorScheme.primary),
                      width: useEInkPaperPalette ? 3 : 4,
                    ),
                  ),
                ),
                "hr": Style(
                  margin: Margins.symmetric(vertical: 24),
                  height: Height(1),
                  backgroundColor: useEInkPaperPalette
                      ? const Color(0xFF9E9A90)
                      : (themeConfig.paperTexture != BookTextures.none
                          ? tableTokens.cellBorderColor
                          : Theme.of(context).colorScheme.outlineVariant),
                ),
                "pre": Style(
                  fontFamily: 'JetBrains Mono',
                  backgroundColor: useEInkPaperPalette
                      ? const Color(0xFFE0DCD3)
                      : (themeConfig.paperTexture != BookTextures.none
                          ? tableTokens.headerBackground
                          : Theme.of(context).colorScheme.surfaceContainer),
                  color: effectiveTextColor,
                  padding: HtmlPaddings.all(8),
                ),
                "code": Style(
                  fontFamily: 'JetBrains Mono',
                  backgroundColor: useEInkPaperPalette
                      ? const Color(0xFFE0DCD3)
                      : (themeConfig.paperTexture != BookTextures.none
                          ? tableTokens.headerBackground
                          : Theme.of(context).colorScheme.surfaceContainer),
                  color: effectiveTextColor,
                  padding: HtmlPaddings.all(4),
                ),
                ".list-item": Style(
                  fontSize: FontSize(themeConfig.fontSize),
                  lineHeight: LineHeight(themeConfig.lineHeight),
                  fontFamily: fontData.fontFamily,
                  fontFamilyFallback: fontData.fontFamilyFallback,
                  fontWeight: fontData.fontWeight,
                  color: effectiveTextColor,
                  margin: Margins.only(bottom: 8),
                ),
                ".choice-item": Style(
                  fontSize: FontSize(themeConfig.fontSize),
                  lineHeight: LineHeight(themeConfig.lineHeight),
                  fontFamily: fontData.fontFamily,
                  fontFamilyFallback: fontData.fontFamilyFallback,
                  fontWeight: fontData.fontWeight,
                  color: effectiveTextColor,
                  margin: Margins.only(bottom: 6),
                ),
                ".toc-entry": Style(
                  fontSize: FontSize(themeConfig.fontSize * 0.95),
                  lineHeight: LineHeight(themeConfig.lineHeight),
                  fontFamily: fontData.fontFamily,
                  fontFamilyFallback: fontData.fontFamilyFallback,
                  fontWeight: fontData.fontWeight,
                  color: effectiveTextColor,
                  margin: Margins.only(bottom: 6),
                ),
                ".toc-heading": Style(
                  fontSize: FontSize(themeConfig.fontSize * 1.3),
                  fontWeight: boldFontData.fontWeight,
                  fontFamily: boldFontData.fontFamily,
                  fontFamilyFallback: boldFontData.fontFamilyFallback,
                  color: effectiveTextColor,
                  margin: Margins.only(top: 20, bottom: 12),
                ),
              };

              Widget buildChunkHtml(int chunkIdx, String displayContent) {
                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
                  child: Html(
                    key: ValueKey('html-reader-chunk-$chunkIdx'),
                    data: displayContent,
                    extensions: extensions,
                    onLinkTap: handleLinkTap,
                    style: htmlStyles,
                  ),
                );
              }

              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.all(16.0),
                addRepaintBoundaries: true,
                itemCount: activeChunks.length + 1,
                itemBuilder: (context, itemIndex) {
                  if (itemIndex == 0) {
                    return BookCoverPage(book: widget.book, isContinuous: true);
                  }
                  final chunkIdx = itemIndex - 1;
                  final rawChunk = activeChunks[chunkIdx];
                  final chunkStart = (chunkIdx < _chunkStartOffsets.length)
                      ? _chunkStartOffsets[chunkIdx]
                      : 0;
                  final chunkEnd = (chunkIdx + 1 < _chunkStartOffsets.length)
                      ? _chunkStartOffsets[chunkIdx + 1]
                      : _plainText.length;

                  final displayChunk = bookAnnotations.isNotEmpty
                      ? AnnotationHighlightHelper.applyHighlights(rawChunk, bookAnnotations)
                      : rawChunk;
                  final staticChunkWidget = buildChunkHtml(chunkIdx, displayChunk);

                  return _ChunkMountTracker(
                    key: ValueKey('chunk-mount-$chunkIdx'),
                    chunkIndex: chunkIdx,
                    registry: _mountedChunkContexts,
                    child: ListenableBuilder(
                      listenable: Listenable.merge([
                        _ttsController,
                        _ttsController.highlightNotifier,
                        _searchController,
                      ]),
                      child: staticChunkWidget,
                      builder: (context, child) {
                        final isTtsActive = _ttsController.showTtsControls ||
                            _ttsController.ttsService.state != TtsState.stopped;
                        final hlStart = _ttsController.lastHighlightStart;
                        final hlEnd = _ttsController.lastHighlightEnd;
                        final hasTtsOverlap = isTtsActive &&
                            hlStart != null &&
                            hlEnd != null &&
                            hlEnd > chunkStart &&
                            hlStart < chunkEnd;

                        final searchActive = _searchController.isActive &&
                            _searchController.matches.isNotEmpty;
                        final hasSearchOverlap = searchActive &&
                            _searchController.hasMatchInRange(chunkStart, chunkEnd);

                        if (!hasTtsOverlap && !hasSearchOverlap) {
                          return child!;
                        }

                        var highlightedDisplay = displayChunk;

                        if (hasSearchOverlap) {
                          final activeMatch = _searchController.activeMatch;
                          final holdsActiveMatch = activeMatch != null &&
                              activeMatch.start >= chunkStart &&
                              activeMatch.start < chunkEnd;
                          if (holdsActiveMatch) {
                            _searchController.activeKeyAssigned = false;
                          }
                          highlightedDisplay =
                              HtmlSearchHighlightHelper.buildHighlightedHtml(
                            html: highlightedDisplay,
                            query: _searchController.query,
                            activeLocalStart: holdsActiveMatch
                                ? (activeMatch.start - chunkStart)
                                : null,
                          );
                          if (holdsActiveMatch) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              _searchController.maybeEnsureActiveMatchVisible();
                            });
                          }
                        }

                        if (hasTtsOverlap) {
                          _ttsController.highlightKeyAssigned = false;
                          highlightedDisplay = _ttsController.buildTtsHighlightedHtml(
                            highlightedDisplay,
                            highlightMode: themeRepo.highlightMode,
                            sliceStartOffset: chunkStart,
                          );
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _ttsController.maybeEnsureHighlightVisible();
                          });
                        }
                        return buildChunkHtml(chunkIdx, highlightedDisplay);
                      },
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final hostData = _hostData;
    final isBubble = hostData.isBubble;
    final onMinimizeToBubble =
        hostData.isFullScreen ? hostData.onMinimizeToBubble : null;
    final onPromoteToFullApp = isBubble ? hostData.onPromoteToFullApp : null;
    const compactConstraints = BoxConstraints(minWidth: 36, minHeight: 42);
    final Color barBg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.preserveTrueBlackOled
            ? Colors.black.withValues(alpha: 0.96)
            : ambiance.surface.primarySurface.withValues(alpha: 0.96);

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        color: barBg,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SafeArea(
              bottom: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: isBubble ? 44 : 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          isBubble
                              ? Icons.keyboard_arrow_down
                              : Icons.arrow_back,
                          size: isBubble ? 24 : 22,
                        ),
                        tooltip: isBubble ? 'Hide to bubble' : 'Back',
                        constraints: const BoxConstraints(minWidth: 40, minHeight: 42),
                        padding: EdgeInsets.zero,
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          if (isBubble && hostData.onCollapseToBubble != null) {
                            hostData.onCollapseToBubble!();
                          } else {
                            Navigator.of(context).maybePop();
                          }
                        },
                      ),
                      Expanded(
                        child: Text(
                          widget.book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                color: isEInk ? const Color(0xFF1A1A18) : null,
                              ),
                        ),
                      ),
                      if (onMinimizeToBubble != null)
                        IconButton(
                          icon: const Icon(Icons.picture_in_picture_alt_outlined, size: 20),
                          tooltip: 'Minimize to Bubble',
                          constraints: compactConstraints,
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            onMinimizeToBubble();
                          },
                        ),
                      if (onPromoteToFullApp != null)
                        IconButton(
                          icon: const Icon(Icons.open_in_full, size: 19),
                          tooltip: 'Open full screen',
                          constraints: compactConstraints,
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            onPromoteToFullApp();
                          },
                        ),
                      IconButton(
                        icon: Icon(
                          _chromeController.isLocked ? Icons.lock : Icons.lock_open,
                          size: 20,
                        ),
                        tooltip: _chromeController.isLocked ? 'Unlock' : 'Lock',
                        constraints: compactConstraints,
                        padding: EdgeInsets.zero,
                        onPressed: _toggleLockModeWithFeedback,
                      ),
                      if (_tocEntries.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.list, size: 21),
                          tooltip: 'Table of Contents',
                          constraints: compactConstraints,
                          padding: EdgeInsets.zero,
                          onPressed: _showTocSheet,
                        ),
                      IconButton(
                        icon: const Icon(Icons.search, size: 20),
                        tooltip: 'Find in document',
                        constraints: compactConstraints,
                        padding: EdgeInsets.zero,
                        onPressed: _openFindBar,
                      ),
                      IconButton(
                        icon: Icon(
                          _ttsController.showTtsControls
                              ? Icons.volume_off
                              : Icons.volume_up,
                          size: 20,
                        ),
                        tooltip: 'Read Aloud',
                        constraints: compactConstraints,
                        padding: EdgeInsets.zero,
                        onPressed: () => _ttsController.toggleTts(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.settings, size: 20),
                        tooltip: 'Settings',
                        constraints: compactConstraints,
                        padding: EdgeInsets.zero,
                        onPressed: _showSettingsSheet,
                      ),
                      IconButton(
                        icon: const Icon(Icons.view_carousel, size: 20),
                        tooltip: 'Reading mode',
                        constraints: compactConstraints,
                        padding: EdgeInsets.zero,
                        onPressed: _showReadingModePicker,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Divider(
              height: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
              thickness: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
              color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
            ),
          ],
        ),
      ),
    );
  }

  TextAlign _parseTextAlign(String align) {
    switch (align) {
      case 'left': return TextAlign.left;
      case 'right': return TextAlign.right;
      case 'center': return TextAlign.center;
      case 'justify': return TextAlign.justify;
      default: return TextAlign.justify;
    }
  }
}

class _ChunkMountTracker extends StatefulWidget {
  final int chunkIndex;
  final Map<int, BuildContext> registry;
  final Widget child;

  const _ChunkMountTracker({
    super.key,
    required this.chunkIndex,
    required this.registry,
    required this.child,
  });

  @override
  State<_ChunkMountTracker> createState() => _ChunkMountTrackerState();
}

class _ChunkMountTrackerState extends State<_ChunkMountTracker> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.chunkIndex] = context;
  }

  @override
  void didUpdateWidget(covariant _ChunkMountTracker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chunkIndex != widget.chunkIndex ||
        !identical(oldWidget.registry, widget.registry)) {
      if (identical(oldWidget.registry[oldWidget.chunkIndex], context)) {
        oldWidget.registry.remove(oldWidget.chunkIndex);
      }
      widget.registry[widget.chunkIndex] = context;
    }
  }

  @override
  void dispose() {
    if (identical(widget.registry[widget.chunkIndex], context)) {
      widget.registry.remove(widget.chunkIndex);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}


