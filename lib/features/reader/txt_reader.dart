import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:uuid/uuid.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/utils/annotation_offset_resolver.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/core/utils/safe_screen_paginator.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/annotations/annotation_dialog.dart';
import 'package:ferrous/features/reader/reading_mode_sheet.dart';
import 'package:ferrous/features/reader/tts_controls_sheet.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/controllers/txt_chapter_controller.dart';
import 'package:ferrous/features/reader/controllers/txt_tts_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_chrome_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_mode_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_selection_controller.dart';
import 'package:ferrous/features/reader/widgets/book_background_texture.dart';
import 'package:ferrous/features/reader/widgets/txt_continuous_viewer.dart';
import 'package:ferrous/features/reader/widgets/txt_paged_viewer.dart';
import 'package:ferrous/features/reader/widgets/txt_reader_top_bar.dart';
import 'package:ferrous/features/reader/widgets/txt_reader_bottom_controls.dart';
import 'package:ferrous/features/reader/widgets/reader_find_bar.dart';
import 'package:ferrous/features/reader/widgets/reader_settings_sheet.dart';
import 'package:ferrous/features/reader/widgets/tap_selection_overlay.dart';
import 'package:ferrous/features/reader/widgets/reader_error_view.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class TxtReaderScreen extends StatefulWidget {
  final Book book;
  final BookRepository repository;
  final AnnotationPreviewJump? previewJump;

  const TxtReaderScreen({
    super.key,
    required this.book,
    required this.repository,
    this.previewJump,
  });

  @override
  State<TxtReaderScreen> createState() => _TxtReaderScreenState();
}

class _TxtReaderScreenState extends State<TxtReaderScreen> with WidgetsBindingObserver {
  late TxtChapterController _chapterController;
  late TxtTtsController _ttsController;
  late final TtsService _ttsService;
  late ReaderChromeController _chromeController;
  late ReaderModeController _modeController;
  late PageController _pageController;

  ReadingMode _readingMode = ReadingMode.leftToRight;
  DateTime? _lastTapTime;
  Offset? _lastTapPosition;
  Timer? _chromeToggleTimer;
  String _lastLoadedFontKey = '';
  ReaderThemeRepository? _themeRepository;
  late ReaderHostData _hostData;
  bool _hasRestoredPosition = false;
  bool _wasLoading = true;
  String? _lastError;
  int _lastChapterIndex = -1;
  bool _hasMigratedAnnotations = false;

  TapDetectionResult? _pendingTapResult;
  late final ReaderSelectionController _selectionController;
  late final ChapterSearchController _searchController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HyphenationHelper.init();

    _selectionController = ReaderSelectionController();
    _searchController = ChapterSearchController();
    _readingMode = widget.book.readingMode;
    _modeController = ReaderModeController(_readingMode);

    _chapterController = TxtChapterController(
      book: widget.book,
      repository: widget.repository,
      previewJump: widget.previewJump,
    )..init();

    _chapterController.addListener(_onChapterControllerChanged);

    _hostData = ReaderHostContext.read(context);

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
    _ttsController = TxtTtsController(
      book: widget.book,
      repository: widget.repository,
      ttsService: _ttsService,
      chapterController: _chapterController,
      stopTtsOnDispose: !_hostData.isBubble,
    );

    _chromeController = ReaderChromeController(
      manageSystemUi: _hostData.manageSystemUi,
    );
    final initialChapter = widget.book.sectionIndex.clamp(0, double.maxFinite.toInt());
    _pageController = PageController(
      initialPage: initialChapter,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chromeController.enterImmersiveMode();
      _themeRepository = context.read<ReaderThemeRepository>();
      _themeRepository?.addListener(_onThemeChanged);

      final initialConfig = _themeRepository?.config;
      if (initialConfig != null && initialConfig.fontFamily.isNotEmpty) {
        _lastLoadedFontKey =
            '${initialConfig.fontFamily}:${initialConfig.fontWeight}';
        _preloadFont(initialConfig.fontFamily, initialConfig.fontWeight).then((loaded) {
          if (loaded && mounted) {
            SafeScreenPaginator.invalidateFont(
              initialConfig.fontFamily,
              initialConfig.fontWeight,
            );
            setState(() {});
          }
        });
      }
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
    _chromeToggleTimer?.cancel();
    _searchController.dispose();
    _selectionController.dispose();
    _themeRepository?.removeListener(_onThemeChanged);
    _chapterController.removeListener(_onChapterControllerChanged);
    _chapterController.dispose();
    _ttsController.dispose();
    _ttsService.dispose();
    _chromeController.dispose();
    _pageController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onChapterControllerChanged() {
    if (!mounted) return;
    final isLoadingChanged = _chapterController.isLoading != _wasLoading;
    final errorChanged = _chapterController.error != _lastError;
    final chapterChanged = _chapterController.currentChapterIndex != _lastChapterIndex;

    if (isLoadingChanged || errorChanged || chapterChanged) {
      _wasLoading = _chapterController.isLoading;
      _lastError = _chapterController.error;
      _lastChapterIndex = _chapterController.currentChapterIndex;
      if (chapterChanged && _searchController.isActive) {
        final idx = _chapterController.currentChapterIndex;
        if (!_chapterController.isChapterParsed(idx)) {
          _searchController.beginChapterLoad(idx);
          _chapterController.ensureChapterParsed(idx).then((_) {
            if (!mounted ||
                !_searchController.isActive ||
                _chapterController.currentChapterIndex != idx) {
              return;
            }
            final plainText = _chapterController.allChapterPlainTexts.length > idx
                ? _chapterController.allChapterPlainTexts[idx]
                : '';
            final chunkOffsets = _chapterController.allChapterChunkOffsets.length > idx
                ? _chapterController.allChapterChunkOffsets[idx]
                : const <int>[0];
            _searchController.onChapterChanged(
              idx,
              plainText: plainText,
              chunkOffsets: chunkOffsets,
            );
          }).catchError((_) {
            if (!mounted ||
                !_searchController.isActive ||
                _chapterController.currentChapterIndex != idx) {
              return;
            }
            _searchController.onChapterChanged(idx, plainText: '');
          });
        } else {
          final plainText = _chapterController.allChapterPlainTexts.length > idx
              ? _chapterController.allChapterPlainTexts[idx]
              : '';
          final chunkOffsets = _chapterController.allChapterChunkOffsets.length > idx
              ? _chapterController.allChapterChunkOffsets[idx]
              : const <int>[0];
          _searchController.onChapterChanged(
            idx,
            plainText: plainText,
            chunkOffsets: chunkOffsets,
          );
        }
      }
      setState(() {});
    }

    if (!_chapterController.isLoading && !_hasRestoredPosition) {
      _hasRestoredPosition = true;
      _migrateLegacyAnnotationsIfNeeded();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _chapterController.restoreReadingPosition(_readingMode);
        }
      });
    }
  }

  Future<void> _migrateLegacyAnnotationsIfNeeded() async {
    if (_hasMigratedAnnotations) return;
    _hasMigratedAnnotations = true;

    try {
      final rawLengths = _chapterController.rawChapterLengths;
      if (rawLengths.length <= 1) return;

      final annotationRepo = context.read<AnnotationRepository>();
      final annotations = annotationRepo.getAnnotationsForBook(widget.book.id);
      final firstChapterLen = rawLengths[0];

      for (final ann in annotations) {
        // If annotation is recorded on chapter 0 but exceeds chapter 0's raw character length
        if (ann.chapterIndex == 0 && ann.startOffset >= firstChapterLen) {
          int accumulated = 0;
          int targetChapter = 0;
          int localStart = ann.startOffset;
          int localEnd = ann.endOffset;

          for (int i = 0; i < rawLengths.length; i++) {
            final len = rawLengths[i];
            if (ann.startOffset >= accumulated && ann.startOffset < accumulated + len) {
              targetChapter = i;
              localStart = ann.startOffset - accumulated;
              localEnd = ann.endOffset - accumulated;
              break;
            }
            accumulated += len;
          }

          final updated = ann.copyWith(
            chapterIndex: targetChapter,
            startOffset: localStart,
            endOffset: localEnd,
          );
          await annotationRepo.updateAnnotation(updated);
        }
      }
    } catch (e) {
      debugPrint('Legacy TXT annotation migration error: $e');
    }
  }

  void _onThemeChanged() {
    final themeRepo = _themeRepository;
    if (themeRepo != null &&
        _ttsService.state == TtsState.stopped &&
        (_ttsService.rate - themeRepo.ttsSpeechRate).abs() > 0.001) {
      unawaited(_ttsService.setRate(themeRepo.ttsSpeechRate, immediateRestart: true));
    }
    final config = themeRepo?.config;
    if (config == null) return;
    final newFontFamily = config.fontFamily;
    final newFontWeight = config.fontWeight;
    final newFontKey = '$newFontFamily:$newFontWeight';
    if (newFontFamily.isNotEmpty && newFontKey != _lastLoadedFontKey) {
      _lastLoadedFontKey = newFontKey;
      _preloadFont(newFontFamily, newFontWeight).then((loaded) {
        if (loaded && mounted) {
          SafeScreenPaginator.invalidateFont(newFontFamily, newFontWeight);
          setState(() {});
        }
      });
    }
  }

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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _chapterController.saveReadingPositionForMode(_readingMode, refreshChapter: false);
      _ttsController.saveCurrentTtsSentence();
    }
  }

  void _handleDoubleTapAt(Offset globalPosition, Offset localPosition, Size viewportSize) {
    // 1. If locked, double tap center unlocks
    if (_chromeController.isLocked) {
      if (_chromeController.isCenterTapLocal(localPosition, viewportSize)) {
        final isLocked = _chromeController.toggleLockMode();
        if (isLocked) {
          _ttsController.setTtsControlsVisible(false);
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(isLocked ? 'Lock mode on. Double-tap center to unlock.' : 'Lock mode off.'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
      return;
    }

    // 2. Normal reading: double tap on a word triggers the "read from" toggle
    if (_ttsController.tapToStartEnabled) {
      final result = _ttsController.detectWordAtTap(
        position: globalPosition,
        modeController: _modeController,
        context: context,
      );
      if (result != null) {
        setState(() {
          _pendingTapResult = result;
        });
      } else if (_pendingTapResult != null) {
        setState(() {
          _pendingTapResult = null;
        });
      }
    }
  }

  void _toggleAllUi() {
    if (_searchController.isActive) {
      FocusScope.of(context).unfocus();
      return;
    }
    if (_pendingTapResult != null) {
      setState(() => _pendingTapResult = null);
      return;
    }
    _chromeToggleTimer?.cancel();
    _chromeToggleTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      _chromeController.toggleChrome();
      if (!_chromeController.showChrome) {
        _ttsController.setTtsControlsVisible(false);
      }
    });
  }

  Future<void> _showReadingModePicker() async {
    _selectionController.clearSelection();
    final selected = await showReadingModeSheet(
      context,
      current: _readingMode,
      formatType: ReaderFormatType.text,
    );
    if (selected == null || selected == _readingMode) return;
    if (!mounted) return;

    _chapterController.saveReadingPositionForMode(
      _readingMode,
      refreshChapter: true,
      context: context,
    );
    final targetChapter = _chapterController.currentChapterIndex;
    _chapterController.startModeTransition();

    final switchingToPaged = selected == ReadingMode.vertical || selected == ReadingMode.leftToRight;

    if (switchingToPaged) {
      _chapterController.prepareForPagedMode(targetChapter);
      final targetPage = targetChapter;
      if (!_pageController.hasClients) {
        _pageController.dispose();
        _pageController = PageController(initialPage: targetPage);
      } else if (_pageController.page?.round() != targetPage) {
        _pageController.jumpToPage(targetPage);
      }
    } else {
      _chapterController.prepareForContinuousMode(targetChapter);
    }

    setState(() {
      _readingMode = selected;
      _modeController = ReaderModeController(selected);
      widget.book.readingMode = selected;
      _chapterController.book.readingMode = selected;
    });

    unawaited(widget.repository.updateReadingProgress(
      widget.book.id,
      readingMode: selected,
    ));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chapterController.restoreReadingPosition(_readingMode);
    });
  }

  void _showSettingsSheet() {
    _selectionController.clearSelection();
    AppTheme? currentTheme;
    try {
      currentTheme = context.read<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: isEInk ? Colors.transparent : null,
        builder: (context) => const ReaderSettingsSheet(),
      );
    });
  }

  void _goToChapter(int index) {
    _selectionController.clearSelection();
    if (_chapterController.chapters == null) return;
    if (index < 0 || index >= _chapterController.chapters!.length) return;

    _chapterController.loadChapter(index, userInitiated: true);

    if (_modeController.isPagedMode) {
      final targetPage = index;
      if (_pageController.hasClients && _pageController.page?.round() != targetPage) {
        _pageController.jumpToPage(targetPage);
      }
    } else {
      _chapterController.scrollToChapter(index);
    }
  }

  void _showChapterList() {
    _selectionController.clearSelection();
    final chapters = _chapterController.chapters;
    if (chapters == null) return;

    final initialIndex = _chapterController.currentChapterIndex.clamp(0, chapters.length - 1);
    final scrollController = ScrollController(
      initialScrollOffset: (initialIndex * 56.0).clamp(0.0, double.infinity),
    );

    AppTheme? currentTheme;
    try {
      currentTheme = context.read<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;

    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: isEInk ? const Color(0xFFEAE6DF) : null,
      shape: isEInk
          ? const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(2)),
              side: BorderSide(color: Color(0xFF1A1A18), width: 1.5),
            )
          : null,
      builder: (context) => ListView.separated(
        controller: scrollController,
        itemCount: chapters.length,
        separatorBuilder: (context, index) => Divider(
          height: 1,
          thickness: 1,
          color: isEInk ? const Color(0xFFC2BEB4) : Theme.of(context).dividerColor.withValues(alpha: 0.3),
        ),
        itemBuilder: (context, index) {
          final chapter = chapters[index];
          final isSelected = index == _chapterController.currentChapterIndex;

          return ListTile(
            title: Text(
              chapter.Title ?? 'Section ${index + 1}',
              style: isEInk
                  ? GoogleFonts.robotoSlab(
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                      color: const Color(0xFF1A1A18),
                      fontSize: 14.0,
                    )
                  : TextStyle(
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
            ),
            selected: isSelected,
            selectedTileColor: isEInk
                ? const Color(0xFFE0DCD3)
                : Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
            trailing: isSelected
                ? Icon(Icons.check, color: isEInk ? const Color(0xFF1A1A18) : Theme.of(context).colorScheme.primary)
                : null,
            onTap: () {
              Navigator.pop(context);
              _goToChapter(index);
            },
          );
        },
      ),
    );
  }

  void _handleTapUpForTts(TapUpDetails details) {
    if (_pendingTapResult != null) {
      setState(() => _pendingTapResult = null);
    }

    final globalPos = details.globalPosition;
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = (renderBox != null && renderBox.hasSize)
        ? renderBox.size
        : MediaQuery.sizeOf(context);
    final localPos = (renderBox != null && renderBox.hasSize)
        ? renderBox.globalToLocal(globalPos)
        : details.localPosition;

    // Safeguard: In paged modes, ignore taps in navigation margins (outer 18% horizontal, outer 15% vertical)
    if (_modeController.isPagedMode) {
      if (_readingMode == ReadingMode.vertical) {
        if (localPos.dy < size.height * 0.15 || localPos.dy > size.height * 0.85) {
          _lastTapTime = null;
          _lastTapPosition = null;
          return;
        }
      } else {
        if (localPos.dx < size.width * 0.18 || localPos.dx > size.width * 0.82) {
          _lastTapTime = null;
          _lastTapPosition = null;
          return;
        }
      }
    }

    final now = DateTime.now();
    final isDoubleTap = _lastTapTime != null &&
        now.difference(_lastTapTime!) < const Duration(milliseconds: 260) &&
        _lastTapPosition != null &&
        (globalPos - _lastTapPosition!).distance < 40.0;

    _lastTapTime = now;
    _lastTapPosition = globalPos;

    if (isDoubleTap) {
      _chromeToggleTimer?.cancel();
      _chromeToggleTimer = null;
      _handleDoubleTapAt(globalPos, localPos, size);
    }
  }

  void _confirmTapSelection() {
    final result = _pendingTapResult;
    if (result == null) return;

    setState(() {
      _pendingTapResult = null;
    });

    _ttsController.speakFromLocation(
      chapterIndex: result.chapterIndex,
      offset: result.offset,
    );
  }

  void _cancelTapSelection() {
    setState(() {
      _pendingTapResult = null;
    });
  }

  void _showSearchDialog() {
    _selectionController.clearSelection();
    _ttsController.setTtsControlsVisible(false);
    _chromeController.setShowChrome(false);
    _searchController.open(chapterIndex: _chapterController.currentChapterIndex);
  }

  void _handleSearchQueryChanged(String query, {bool immediate = false}) {
    final idx = _chapterController.currentChapterIndex;
    final currentOffset = _chapterController.activePageStartCharOffset >= 0
        ? _chapterController.activePageStartCharOffset
        : (_chapterController.lastReadingSentenceStart >= 0
            ? _chapterController.lastReadingSentenceStart
            : 0);

    if (!_chapterController.isChapterParsed(idx)) {
      _chapterController.ensureChapterParsed(idx).then((_) {
        if (!mounted || !_searchController.isActive) return;
        final plainText = _chapterController.allChapterPlainTexts.length > idx
            ? _chapterController.allChapterPlainTexts[idx]
            : '';
        final chunkOffsets = _chapterController.allChapterChunkOffsets.length > idx
            ? _chapterController.allChapterChunkOffsets[idx]
            : const <int>[0];
        _searchController.updateQuery(
          query,
          chapterIndex: idx,
          plainText: plainText,
          chunkOffsets: chunkOffsets,
          currentOffset: currentOffset,
          immediate: true,
        );
      });
      return;
    }

    final plainText = _chapterController.currentPlainText;
    final chunkOffsets = _chapterController.allChapterChunkOffsets.length > idx
        ? _chapterController.allChapterChunkOffsets[idx]
        : const <int>[0];
    _searchController.updateQuery(
      query,
      chapterIndex: idx,
      plainText: plainText,
      chunkOffsets: chunkOffsets,
      currentOffset: currentOffset,
      immediate: immediate,
    );
  }

  Future<void> _showAnnotationDialog(String selectedText) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => AnnotationDialog(selectedText: selectedText),
    );

    if (result != null && mounted) {
      final note = (result['note'] as String?)?.trim();
      final color = result['color'] as int? ?? 0xFFFFF176;

      final plainText = _chapterController.currentPlainText;
      final hint = _chapterController.activePageStartCharOffset >= 0
          ? _chapterController.activePageStartCharOffset
          : _chapterController.lastReadingSentenceStart;
      final resolved = resolveAnnotationOffset(
        plainText,
        -1,
        selectedText,
        searchHintOffset: hint >= 0 ? hint : null,
      );
      final start = resolved.start;
      final end = resolved.end;

      final annotation = Annotation(
        id: const Uuid().v4(),
        bookId: widget.book.id,
        selectedText: selectedText,
        note: note != null && note.isNotEmpty ? note : null,
        chapterIndex: _chapterController.currentChapterIndex,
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

  @override
  Widget build(BuildContext context) {
    final paperTexture = context.select<ReaderThemeRepository, String>((r) => r.config.paperTexture);
    final showBookSpine = context.select<ReaderThemeRepository, bool>((r) => r.config.showBookSpine);

    if (_chapterController.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_chapterController.error != null) {
      final currentTheme = context.watch<AppTheme?>();
      final isEInk = currentTheme == AppTheme.eInk;
      return ReaderErrorView(
        formatTitle: 'TXT',
        error: _chapterController.error!,
        isEInk: isEInk,
      );
    }

    final readerLayer = Positioned.fill(
      child: RepaintBoundary(
        child: RealBookBackground(
          textureId: paperTexture,
          showSpine: showBookSpine,
          child: _modeController.isPagedMode
              ? TxtPagedViewer(
                  chapterController: _chapterController,
                  ttsController: _ttsController,
                  pageController: _pageController,
                  readingMode: _readingMode,
                  onToggleChrome: _toggleAllUi,
                  onTapUp: _handleTapUpForTts,
                  selectionController: _selectionController,
                  onAnnotate: _showAnnotationDialog,
                  searchController: _searchController,
                )
              : TxtContinuousViewer(
                  chapterController: _chapterController,
                  ttsController: _ttsController,
                  modeController: _modeController,
                  onToggleChrome: _toggleAllUi,
                  onTapUp: _handleTapUpForTts,
                  selectionController: _selectionController,
                  onAnnotate: _showAnnotationDialog,
                  searchController: _searchController,
                ),
        ),
      ),
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: ListenableBuilder(
        listenable: _searchController,
        child: readerLayer,
        builder: (context, child) {
          final isSearchActive = _searchController.isActive;
          return PopScope(
            canPop: !isSearchActive,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop) {
                if (_searchController.isActive) {
                  _searchController.close();
                }
                return;
              }
              _chapterController.saveReadingPositionForMode(_readingMode, refreshChapter: false);
              _ttsController.saveCurrentTtsSentence();
            },
            child: Stack(
              children: [
                child!,

                SelectionContainer.disabled(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      _chapterController,
                      _ttsController,
                      _chromeController,
                      _searchController,
                    ]),
                    builder: (context, _) {
                      final showFindBar = _searchController.isActive && !_chromeController.isLocked;
                      final showChrome = !showFindBar && _chromeController.showChrome && !_chromeController.isLocked;
                      final showTtsControls = showChrome && _ttsController.showTtsControls;
                      final showBottomControls = showChrome && !_ttsController.showTtsControls;

                      return Stack(
                        children: [
                          if (showFindBar)
                            ReaderFindBar(
                              searchController: _searchController,
                              hintText: 'Find in section...',
                              onQueryChanged: _handleSearchQueryChanged,
                              onClose: _searchController.close,
                            ),
                          if (showChrome)
                          TxtReaderTopBar(
                            book: widget.book,
                            lockMode: _chromeController.isLocked,
                            showTtsControls: _ttsController.showTtsControls,
                            onBack: () => Navigator.of(context).maybePop(),
                            onToggleLock: () {
                              final isLocked = _chromeController.toggleLockMode();
                              if (isLocked) {
                                _ttsController.setTtsControlsVisible(false);
                              }
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(isLocked ? 'Lock mode on.' : 'Lock mode off.')),
                              );
                            },
                            onShowSettings: _showSettingsSheet,
                            onShowReadingMode: _showReadingModePicker,
                            onToggleTts: () => _ttsController.toggleTts(modeController: _modeController),
                            onShowSearch: _showSearchDialog,
                            onShowChapters: _showChapterList,
                          ),
                        if (showBottomControls)
                          Align(
                            alignment: Alignment.bottomCenter,
                            child: TxtReaderBottomControls(
                              currentChapterIndex: _chapterController.currentChapterIndex,
                              totalChapters: _chapterController.chapters?.length ?? 0,
                              onShowChapters: _showChapterList,
                              onLoadChapter: _goToChapter,
                            ),
                          ),

                        if (_pendingTapResult != null)
                          TapSelectionOverlay(
                            word: _pendingTapResult!.word,
                            position: _pendingTapResult!.tapPosition,
                            onConfirm: _confirmTapSelection,
                            onCancel: _cancelTapSelection,
                          ),

                        if (showTtsControls)
                          Positioned(
                            bottom: 0,
                            left: 0,
                            right: 0,
                            child: Consumer<ReaderThemeRepository>(
                              builder: (context, themeRepo, _) => TtsControlsSheet(
                                ttsService: _ttsController.ttsService,
                                textToSpeak: '',
                                resolveTextToSpeak: () => _ttsController.resolveTtsText(modeController: _modeController),
                                onStart: () async {
                                  await _ttsController.startPlayback(modeController: _modeController);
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
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
        },
      ),
    );
  }
}
