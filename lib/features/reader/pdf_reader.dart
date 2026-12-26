import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/reading_mode_sheet.dart';
import 'package:ferrous/features/reader/widgets/pdf_toc_sheet.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'controllers/pdf_page_controller.dart';
import 'controllers/pdf_tts_controller.dart';
import 'controllers/reader_chrome_controller.dart';
import 'controllers/reader_mode_controller.dart';
import 'widgets/cbz_adaptive_background.dart';
import 'widgets/pdf_page_viewer.dart';
import 'widgets/pdf_reader_top_bar.dart';
import 'widgets/pdf_page_controls.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'tts_controls_sheet.dart';

class PdfReaderScreen extends StatefulWidget {
  final Book book;
  final BookRepository repository;

  const PdfReaderScreen({
    super.key,
    required this.book,
    required this.repository,
  });

  @override
  State<PdfReaderScreen> createState() => _PdfReaderScreenState();
}

class _PdfReaderScreenState extends State<PdfReaderScreen> with WidgetsBindingObserver {
  late final PdfPageController _pageController;
  late final PdfTtsController _ttsController;
  late final TtsService _ttsService;
  late final ReaderChromeController _chromeController;
  late final ReaderModeController _modeController;
  
  final TransformationController _pdfTransformController = TransformationController();
  final GlobalKey _pageImageKey = GlobalKey();
  ReaderThemeRepository? _themeRepository;
  ReaderMemoryGovernor? _memoryGovernor;
  late ReaderHostData _hostData;
  bool _didStartDocumentLoad = false;

  // Floating bottom-right unlock control
  bool _showFloatingUnlock = false;
  Timer? _unlockFadeTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _hostData = ReaderHostContext.read(context);
    try {
      _memoryGovernor = context.read<ReaderMemoryGovernor>();
    } catch (_) {}

    final isContinuous =
        widget.book.readingMode == ReadingMode.verticalContinuous ||
        widget.book.readingMode == ReadingMode.webtoon ||
        widget.book.readingMode == ReadingMode.horizontalContinuous;
    final initialBudget = _memoryGovernor?.pdfBudgetFor(
      _hostData,
      isContinuousMode: isContinuous,
    );

    _pageController = PdfPageController(
      book: widget.book,
      repository: widget.repository,
      memoryBudget: initialBudget,
      evictOnDispose: _hostData.isBubble,
    );
    _memoryGovernor?.registerPrefetchCanceller(_pageController.cancelPendingPrefetches);
    _memoryGovernor?.addListener(_onMemoryGovernorChanged);

    double initialRate = ReaderThemeRepository.defaultTtsSpeechRate;
    TtsHighlightMode initialHighlightMode = TtsHighlightMode.word;
    try {
      final repo = context.read<ReaderThemeRepository>();
      initialRate = repo.ttsSpeechRate;
      initialHighlightMode = repo.highlightMode;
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

    _ttsController = PdfTtsController(
      book: widget.book,
      repository: widget.repository,
      ttsService: _ttsService,
      pageController: _pageController,
      initialHighlightMode: initialHighlightMode,
      stopTtsOnDispose: !_hostData.isBubble,
    );
    _ttsController.pdfTransformController = _pdfTransformController;

    _chromeController = ReaderChromeController(
      manageSystemUi: _hostData.manageSystemUi,
    );
    _modeController = ReaderModeController(widget.book.readingMode);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chromeController.enterImmersiveMode();
      try {
        _themeRepository = context.read<ReaderThemeRepository>();
        _themeRepository?.addListener(_onThemeChanged);
      } catch (_) {}
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextHost = ReaderHostContext.of(context);
    if (nextHost != _hostData) {
      _hostData = nextHost;
      _chromeController.manageSystemUi = _hostData.manageSystemUi;
      _onMemoryGovernorChanged();
    }

    final viewportSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (!viewportSize.isEmpty) {
      _pageController.updateViewportSize(viewportSize, dpr);
    }

    if (!_didStartDocumentLoad) {
      _didStartDocumentLoad = true;
      _pageController.loadDocument();
    }
  }

  void _onMemoryGovernorChanged() {
    final governor = _memoryGovernor;
    if (governor == null) return;
    _pageController.applyMemoryBudget(
      governor.pdfBudgetFor(
        _hostData,
        isContinuousMode: _pageController.isContinuousMode,
      ),
    );
  }

  void _onThemeChanged() {
    final themeRepo = _themeRepository;
    if (themeRepo == null) return;
    if (_ttsController.highlightMode != themeRepo.highlightMode) {
      _ttsController.setHighlightMode(themeRepo.highlightMode);
    }
    if (_ttsService.state == TtsState.stopped &&
        (_ttsService.rate - themeRepo.ttsSpeechRate).abs() > 0.001) {
      unawaited(_ttsService.setRate(themeRepo.ttsSpeechRate, immediateRestart: true));
    }
  }

  @override
  void dispose() {
    _unlockFadeTimer?.cancel();
    _memoryGovernor?.unregisterPrefetchCanceller(_pageController.cancelPendingPrefetches);
    _memoryGovernor?.removeListener(_onMemoryGovernorChanged);
    _themeRepository?.removeListener(_onThemeChanged);
    _pageController.dispose();
    _ttsController.dispose();
    _ttsService.dispose();
    _chromeController.exitToNormalMode();
    _chromeController.dispose();
    _pdfTransformController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive || state == AppLifecycleState.detached) {
      if (_pageController.isContinuousMode) {
        _pageController.saveContinuousProgress();
      } else {
        _pageController.repository.updateReadingProgress(
          widget.book.id,
          currentPage: _pageController.pageIndex,
          totalPages: _pageController.pageCount,
        );
      }
      _ttsController.saveCurrentTtsSentence();
    }
  }

  Future<void> _showReadingModePicker() async {
    final selected = await showReadingModeSheet(
      context,
      current: _pageController.readingMode,
      formatType: ReaderFormatType.pdf,
    );
    if (selected == null || selected == _pageController.readingMode) return;
    
    final nextIsContinuous =
        selected == ReadingMode.verticalContinuous ||
        selected == ReadingMode.webtoon ||
        selected == ReadingMode.horizontalContinuous;
    final nextBudget = _memoryGovernor?.pdfBudgetFor(
      _hostData,
      isContinuousMode: nextIsContinuous,
    );
    _modeController.mode = selected;
    _pageController.updateReadingMode(selected, budget: nextBudget);
    if (mounted) setState(() {});
  }

  void _openTableOfContents() {
    showAmbianceModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      wrapInFrame: false,
      builder: (context) {
        return PdfTableOfContentsSheet(
          pageController: _pageController,
          onSelectChapter: (pageIndex) {
            _pageController.jumpToPage(pageIndex);
          },
        );
      },
    );
  }

  void _handleLockedTap() {
    _unlockFadeTimer?.cancel();
    setState(() {
      _showFloatingUnlock = true;
    });

    _unlockFadeTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) {
        setState(() {
          _showFloatingUnlock = false;
        });
      }
    });
  }

  void _unlockReader() {
    _unlockFadeTimer?.cancel();
    _chromeController.toggleLockMode();
    setState(() {
      _showFloatingUnlock = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeRepo = context.watch<ReaderThemeRepository>();
    final currentTheme = context.watch<AppTheme?>();
    final isEInk = currentTheme == AppTheme.eInk;
    final theme = Theme.of(context);

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          // Content layer wrapped in CbzAdaptiveBackground
          Positioned.fill(
            child: ListenableBuilder(
              listenable: _pageController,
              child: PdfPageViewer(
                pageController: _pageController,
                ttsController: _ttsController,
                chromeController: _chromeController,
                modeController: _modeController,
                transformController: _pdfTransformController,
                pageImageKey: _pageImageKey,
                onLockedTap: _handleLockedTap,
              ),
              builder: (context, child) {
                return CbzAdaptiveBackground(
                  colors: _pageController.currentCornerColors,
                  readingMode: _pageController.readingMode,
                  fallbackColor: isEInk ? const Color(0xFFEAE6DF) : theme.scaffoldBackgroundColor,
                  isEInk: isEInk,
                  child: child!,
                );
              },
            ),
          ),

          // Chrome layers - only rebuild when chrome, TTS controls, or page changes
          ListenableBuilder(
            listenable: Listenable.merge([_chromeController, _ttsController, _pageController]),
            builder: (context, _) {
              final showChrome = _chromeController.showChrome && !_chromeController.isLocked;
              final showTtsControls = showChrome && _ttsController.showTtsControls;
              final showBottomControls = showChrome && !_ttsController.showTtsControls && _modeController.isPagedMode;

              return Stack(
                children: [
                  if (showChrome)
                    PdfReaderTopBar(
                      book: widget.book,
                      pageController: _pageController,
                      ttsController: _ttsController,
                      chromeController: _chromeController,
                      onShowReadingModePicker: _showReadingModePicker,
                      onOpenTableOfContents: _openTableOfContents,
                    ),
                  if (showBottomControls)
                    Positioned(
                      left: 0, right: 0, bottom: 0,
                      child: PdfPageControls(pageController: _pageController),
                    ),
                  if (showTtsControls)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: SafeArea(
                        top: false,
                        child: TtsControlsSheet(
                          ttsService: _ttsController.ttsService,
                          textToSpeak: _ttsController.currentSentenceText,
                          resolveTextToSpeak: _ttsController.resolveTtsText,
                          onStart: _ttsController.play,
                          isTextLoading: _pageController.isTextLoading,
                          emptyTextMessage: _pageController.textError ?? 'No readable text on this page.',
                          isContinuous: _ttsController.ttsContinuous,
                          onContinuousChanged: (v) => _ttsController.setTtsContinuous(v),
                          isFollowMode: _ttsController.ttsFollowMode,
                          onFollowModeChanged: (v) => _ttsController.setTtsFollowMode(v),
                          isTapToStart: _ttsController.tapToStartEnabled,
                          onTapToStartChanged: (v) => _ttsController.setTapToStartEnabled(v),
                          onStop: _ttsController.stop,
                          onPause: _ttsController.pause,
                          onClose: _ttsController.closeTtsControls,
                          onRateChanged: themeRepo.setTtsSpeechRate,
                          highlightMode: themeRepo.highlightMode,
                          onHighlightModeChanged: (mode) {
                            themeRepo.setTtsHighlightMode(mode);
                            _ttsController.setHighlightMode(mode);
                          },
                          highlightStyle: themeRepo.highlightStyle,
                          onHighlightStyleChanged: themeRepo.setTtsHighlightStyle,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),

          // Floating Unlock Button in bottom-right corner when locked
          if (_showFloatingUnlock && _chromeController.isLocked)
            Positioned(
              right: 24,
              bottom: 24,
              child: SafeArea(
                child: Material(
                  elevation: 6,
                  shape: const CircleBorder(),
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: _unlockReader,
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Icon(
                        Icons.lock_open,
                        size: 28,
                        color: Theme.of(context).colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
