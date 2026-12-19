import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/core/utils/safe_screen_paginator.dart';
import 'package:ferrous/core/utils/css_rule_resolver.dart';
import 'package:ferrous/core/utils/paged_layout_contract.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/widgets/page_overflow_guard.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/controllers/epub_chapter_controller.dart';
import 'package:ferrous/features/reader/controllers/epub_tts_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_selection_controller.dart';
import 'package:ferrous/features/reader/widgets/reader_selection_menu_builder.dart';
import 'epub_content_viewer.dart';
import 'realistic_page_turn.dart';
import 'table_gesture_coordinator.dart';

class EpubPagedViewer extends StatefulWidget {
  final EpubChapterController chapterController;
  final EpubTtsController ttsController;
  final PageController pageController;
  final ReadingMode readingMode;
  final VoidCallback onToggleChrome;
  final Function(TapUpDetails) onTapUp;
  final bool Function()? onTryDismissSelection;
  final VoidCallback? onClearSelection;
  final ReaderSelectionController selectionController;
  final void Function(String cleanText) onAnnotate;
  final ChapterSearchController? searchController;

  const EpubPagedViewer({
    super.key,
    required this.chapterController,
    required this.ttsController,
    required this.pageController,
    required this.readingMode,
    required this.onToggleChrome,
    required this.onTapUp,
    this.onTryDismissSelection,
    this.onClearSelection,
    required this.selectionController,
    required this.onAnnotate,
    this.searchController,
  });

  @override
  State<EpubPagedViewer> createState() => _EpubPagedViewerState();
}

class _EpubPagedViewerState extends State<EpubPagedViewer> {
  final GlobalKey<RealisticPageTurnState> _realisticPageTurnKey = GlobalKey<RealisticPageTurnState>();
  final TableGestureCoordinator _tableGestureCoordinator = TableGestureCoordinator();
  bool _hadSelectionOnTapDown = false;
  late int _currentChapter;
  late int _activeSlot;
  late PageController _viewPageController;
  bool _isSwappingChapter = false;
  bool _isPageAnimating = false;
  int? _lastTtsHandledOffset;
  int _lastSearchNavRevision = -1;
  Size? _lastMeasuredSize;
  String? _lastFontKey;
  final Map<String, double> _overflowAdjustments = {};
  final Map<String, int> _overflowPassCount = {};
  Timer? _prePaginateTimer;
  Timer? _prePaginatePrevTimer;
  String? _lastPrePaginateSignature;

  void _checkFontReadiness(String family, int weight) {
    if (family.isNotEmpty && family != 'default') {
      try {
        ReaderFontHelper.resolveFont(family, weight);
        ReaderFontHelper.resolveBoldFont(family, weight);
        GoogleFonts.pendingFonts().then((loaded) {
          if (mounted && loaded.isNotEmpty) {
            SafeScreenPaginator.invalidateFont(family, weight);
            setState(() {});
          }
        }).catchError((_) {});
      } catch (_) {}
    }
  }

  @override
  void initState() {
    super.initState();
    _currentChapter = widget.chapterController.currentChapterIndex.clamp(
      0,
      (widget.chapterController.chapters?.length ?? 1) - 1,
    );
    final hasLeading = _currentChapter > 0;
    _activeSlot = hasLeading ? 1 : 0;
    _viewPageController = PageController(initialPage: _activeSlot, keepPage: false);

    widget.chapterController.addListener(_onChapterControllerChanged);
    widget.ttsController.highlightNotifier.addListener(_onTtsControllerChanged);
    widget.searchController?.addListener(_onSearchControllerChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final themeRepo = context.read<ReaderThemeRepository>();
    final currentConfig = themeRepo.config;
    final currentFontKey = '${currentConfig.fontFamily}:${currentConfig.fontWeight}';
    if (_lastFontKey != currentFontKey) {
      _lastFontKey = currentFontKey;
      _checkFontReadiness(currentConfig.fontFamily, currentConfig.fontWeight);
    }
    _calibrateActiveSlotForCurrentPosition();
  }

  void _replaceViewPageController(int targetSlot) {
    final oldController = _viewPageController;
    _viewPageController = PageController(
      initialPage: targetSlot,
      keepPage: false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });
  }

  @override
  void didUpdateWidget(EpubPagedViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterController != widget.chapterController) {
      oldWidget.chapterController.removeListener(_onChapterControllerChanged);
      widget.chapterController.addListener(_onChapterControllerChanged);
    }
    if (oldWidget.ttsController != widget.ttsController) {
      oldWidget.ttsController.highlightNotifier.removeListener(_onTtsControllerChanged);
      widget.ttsController.highlightNotifier.addListener(_onTtsControllerChanged);
    }
    if (oldWidget.searchController != widget.searchController) {
      oldWidget.searchController?.removeListener(_onSearchControllerChanged);
      widget.searchController?.addListener(_onSearchControllerChanged);
    }
    if (oldWidget.readingMode != widget.readingMode) {
      _replaceViewPageController(_activeSlot);
    }
    _syncActiveChapter();
  }

  @override
  void dispose() {
    _prePaginateTimer?.cancel();
    _prePaginatePrevTimer?.cancel();
    widget.chapterController.removeListener(_onChapterControllerChanged);
    widget.ttsController.highlightNotifier.removeListener(_onTtsControllerChanged);
    widget.searchController?.removeListener(_onSearchControllerChanged);
    _viewPageController.dispose();
    super.dispose();
  }

  void _onChapterControllerChanged() {
    _syncActiveChapter();
  }

  BoxConstraints _getInnerConstraints() {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = (size.width - padding.left - padding.right).clamp(50.0, size.width);
    final height = (size.height - padding.top - padding.bottom).clamp(50.0, size.height);
    return BoxConstraints.tightFor(width: width, height: height);
  }

  void _calibrateActiveSlotForCurrentPosition() {
    if (!mounted) return;
    final constraints = _getInnerConstraints();
    final size = Size(constraints.maxWidth, constraints.maxHeight);
    if (_lastMeasuredSize != null && _lastMeasuredSize == size) return;
    _lastMeasuredSize = size;

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);
    final (availWidth, availHeight) = _computeAvailableDimensions(constraints, themeRepo.config);

    final slices = _getPagedSlices(
      _currentChapter,
      availWidth,
      availHeight,
      themeRepo.config,
      annotations,
    );
    if (slices.isEmpty) return;

    final hasLeading = _currentChapter > 0;
    final leadingOffset = hasLeading ? 1 : 0;
    final maxSlot = slices.isNotEmpty ? leadingOffset + slices.length - 1 : leadingOffset;
    final targetSliceIdx = _findSliceForOffset(slices, widget.chapterController.lastReadingSentenceStart);
    final targetSlot = (targetSliceIdx + leadingOffset).clamp(leadingOffset, maxSlot);

    if (_activeSlot != targetSlot) {
      _activeSlot = targetSlot;
      _replaceViewPageController(targetSlot);
      if (mounted) setState(() {});
    }
  }

  void _syncActiveChapter() {
    if (_isSwappingChapter) return;
    // Never interrupt an active user drag or fling animation
    if (_viewPageController.hasClients &&
        _viewPageController.position.isScrollingNotifier.value) {
      return;
    }

    final targetChapter = widget.chapterController.currentChapterIndex.clamp(
      0,
      (widget.chapterController.chapters?.length ?? 1) - 1,
    );

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);
    final constraints = _getInnerConstraints();
    final (availWidth, availHeight) = _computeAvailableDimensions(constraints, themeRepo.config);
    final slices = _getPagedSlices(targetChapter, availWidth, availHeight, themeRepo.config, annotations);

    final hasLeading = targetChapter > 0;
    final leadingOffset = hasLeading ? 1 : 0;
    final maxSlot = slices.isNotEmpty ? leadingOffset + slices.length - 1 : leadingOffset;
    final targetSliceIdx = _findSliceForOffset(slices, widget.chapterController.lastReadingSentenceStart);
    final targetSlot = (targetSliceIdx + leadingOffset).clamp(leadingOffset, maxSlot);

    if (_currentChapter != targetChapter) {
      _currentChapter = targetChapter;
      _activeSlot = targetSlot;

      _replaceViewPageController(targetSlot);

      if (mounted) {
        setState(() {});
      }
    } else if (_activeSlot != targetSlot) {
      // Same chapter (e.g., TOC re-anchor to Page 0): jump existing controller in place
      _activeSlot = targetSlot;
      if (_viewPageController.hasClients) {
        _viewPageController.jumpToPage(targetSlot);
      } else {
        _replaceViewPageController(targetSlot);
      }
      if (mounted) {
        setState(() {});
      }
    } else if (mounted) {
      // Refresh if Stage-2 background parsing finished for the active or sentinel chapter
      setState(() {});
    }
  }

  void _onSearchControllerChanged() {
    if (!mounted || _isSwappingChapter) return;
    final sc = widget.searchController;
    if (sc == null || !sc.isActive || sc.chapterIndex != _currentChapter) return;
    if (sc.navigationRevision == _lastSearchNavRevision) return;
    final match = sc.activeMatch;
    if (match == null) return;
    _lastSearchNavRevision = sc.navigationRevision;

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);
    final constraints = _getInnerConstraints();
    final (availWidth, availHeight) = _computeAvailableDimensions(constraints, themeRepo.config);
    final slices = _getPagedSlices(_currentChapter, availWidth, availHeight, themeRepo.config, annotations);
    if (slices.isEmpty) return;

    final leadingOffset = _currentChapter > 0 ? 1 : 0;
    final targetSliceIdx = _findSliceForOffset(slices, match.start);
    final targetSlot = (targetSliceIdx + leadingOffset).clamp(leadingOffset, leadingOffset + slices.length - 1);

    if (targetSlot != _activeSlot) {
      _activeSlot = targetSlot;
      final useRealisticCurl = !_shouldForceInstantPageTurn(context) &&
          widget.readingMode != ReadingMode.vertical &&
          themeRepo.config.pageFlip;
      if (useRealisticCurl) {
        if (mounted) setState(() {});
      } else if (_viewPageController.hasClients) {
        _isPageAnimating = true;
        _viewPageController
            .animateToPage(
              targetSlot,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            )
            .then((_) => _isPageAnimating = false)
            .catchError((_) => _isPageAnimating = false);
      } else {
        _replaceViewPageController(targetSlot);
        if (mounted) setState(() {});
      }
      _saveReadingPositionForSlot(targetSliceIdx, slices);
    }
  }

  void _onTtsControllerChanged() {
    if (!mounted || _isSwappingChapter || _isPageAnimating) return;
    if (widget.ttsController.speakingChapterIndex != _currentChapter) return;
    final highlightStart = widget.ttsController.lastHighlightStart;
    if (highlightStart == null || highlightStart == _lastTtsHandledOffset) return;
    _lastTtsHandledOffset = highlightStart;

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);

    final constraints = _getInnerConstraints();
    final (availWidth, availHeight) = _computeAvailableDimensions(constraints, themeRepo.config);

    final slices = _getPagedSlices(
      _currentChapter,
      availWidth,
      availHeight,
      themeRepo.config,
      annotations,
    );
    if (slices.isEmpty) return;

    final hasLeading = _currentChapter > 0;
    final leadingOffset = hasLeading ? 1 : 0;
    final targetSliceIdx = _findSliceForOffset(slices, highlightStart);
    final targetSlot = targetSliceIdx + leadingOffset;

    if (targetSlot != _activeSlot) {
      _activeSlot = targetSlot;
      final useRealisticCurl = !_shouldForceInstantPageTurn(context) &&
          widget.readingMode != ReadingMode.vertical &&
          themeRepo.config.pageFlip;

      if (useRealisticCurl) {
        if (mounted) setState(() {});
      } else if (_viewPageController.hasClients) {
        _isPageAnimating = true;
        _viewPageController
            .animateToPage(
              targetSlot,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
            )
            .then((_) => _isPageAnimating = false)
            .catchError((_) => _isPageAnimating = false);
      }
    }
  }

  (double, double) _computeAvailableDimensions(BoxConstraints constraints, ReaderThemeConfig config) {
    final metrics = PagedViewportMetrics.compute(constraints, config);
    return (metrics.availableWidth, metrics.availableHeight);
  }

  String _chapterLayoutSignature(
    int chapterIndex,
    double width,
    double height,
    ReaderThemeConfig config,
  ) =>
      '$chapterIndex:${width.toStringAsFixed(1)}x${height.toStringAsFixed(1)}:'
      '${config.fontSize.toStringAsFixed(1)}:${config.lineHeight.toStringAsFixed(2)}:'
      '${config.paragraphSpacing.toStringAsFixed(1)}:${config.fontFamily}:${config.fontWeight}:'
      '${config.textAlign}:${config.paragraphIndent}:${config.hyphenation}:${config.usePublisherStyles}';

  List<PageSlice> _getPagedSlices(
    int chapterIndex,
    double width,
    double height,
    ReaderThemeConfig themeConfig,
    List<Annotation> annotations,
  ) {
    final totalChapters = widget.chapterController.chapters?.length ?? 0;
    if (chapterIndex < 0 || chapterIndex >= totalChapters) {
      return const [];
    }

    final sig = _chapterLayoutSignature(chapterIndex, width, height, themeConfig);
    final adj = _overflowAdjustments[sig] ?? 0.0;
    final effectiveHeight = (height - adj).clamp(50.0, height);

    final html = widget.chapterController.allChapterContents.length > chapterIndex
        ? widget.chapterController.allChapterContents[chapterIndex]
        : '';
    if (!widget.chapterController.isChapterParsed(chapterIndex)) {
      unawaited(widget.chapterController.ensureChapterParsed(chapterIndex));
      return [
        PageSlice(
          pageIndex: 0,
          html: html,
          startCharOffset: 0,
          endCharOffset: 0,
        ),
      ];
    }
    final plainText = widget.chapterController.allChapterPlainTexts.length > chapterIndex
        ? widget.chapterController.allChapterPlainTexts[chapterIndex]
        : '';
    final chapterAnns = annotations.where((a) => a.chapterIndex == chapterIndex).toList();

    TextAlign parseTextAlign(String align) {
      switch (align) {
        case 'left':
          return TextAlign.left;
        case 'right':
          return TextAlign.right;
        case 'center':
          return TextAlign.center;
        case 'justify':
        default:
          return TextAlign.justify;
      }
    }

    final cssRules = themeConfig.usePublisherStyles
        ? widget.chapterController.getCssRulesForChapter(chapterIndex)
        : const <String, ResolvedCssRule>{};

    return SafeScreenPaginator.paginateChapter(
      bookId: widget.chapterController.book.id,
      chapterIndex: chapterIndex,
      chapterHtml: html,
      chapterPlainText: plainText,
      availableWidth: width,
      availableHeight: effectiveHeight,
      fontSize: themeConfig.fontSize,
      lineHeight: themeConfig.lineHeight,
      paragraphSpacing: themeConfig.paragraphSpacing,
      fontFamily: themeConfig.fontFamily,
      paragraphIndent: themeConfig.paragraphIndent,
      hyphenation: themeConfig.hyphenation,
      annotations: chapterAnns,
      textAlign: parseTextAlign(themeConfig.textAlign),
      fontWeight: ReaderFontHelper.weightFromInt(themeConfig.fontWeight),
      wordSpacing: themeConfig.wordSpacing,
      textScaler: TextScaler.noScaling,
      cssRules: cssRules,
    );
  }

  int _findSliceForOffset(List<PageSlice> slices, int offset) {
    if (slices.isEmpty || offset <= 0) return 0;
    for (int i = 0; i < slices.length; i++) {
      if (offset >= slices[i].startCharOffset && offset < slices[i].endCharOffset) {
        return i;
      }
    }
    if (offset >= slices.last.endCharOffset) {
      return slices.length - 1;
    }
    return 0;
  }

  void _saveReadingPositionForSlot(int sliceIndex, List<PageSlice> slices) {
    if (sliceIndex < 0 || sliceIndex >= slices.length) return;
    final slice = slices[sliceIndex];
    widget.chapterController.setActivePageBounds(
      slice.startCharOffset,
      slice.endCharOffset,
    );
    final totalTextLen = widget.chapterController.allChapterPlainTexts.length > _currentChapter
        ? widget.chapterController.allChapterPlainTexts[_currentChapter].length
        : 1;
    final fraction = totalTextLen > 0
        ? (slice.startCharOffset / totalTextLen).clamp(0.0, 1.0)
        : 0.0;
    widget.chapterController.savePagedReadingPosition(
      _currentChapter,
      slice.startCharOffset,
      fraction,
    );
  }

  void _swapToAdjacentChapter({
    required int targetChapter,
    required bool landOnLastPage,
    BoxConstraints? constraints,
  }) {
    if (_isSwappingChapter) return;
    widget.selectionController.clearSelection();
    widget.selectionController.pruneChapter(targetChapter);
    widget.onClearSelection?.call();
    _isSwappingChapter = true;

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);

    final innerConstraints = constraints ?? _getInnerConstraints();
    final (availWidth, availHeight) = _computeAvailableDimensions(innerConstraints, themeRepo.config);

    final targetSlices = _getPagedSlices(
      targetChapter,
      availWidth,
      availHeight,
      themeRepo.config,
      annotations,
    );

    final targetHasLeading = targetChapter > 0;
    final targetLeadingOffset = targetHasLeading ? 1 : 0;
    final targetSlot = landOnLastPage
        ? (targetLeadingOffset + targetSlices.length - 1).clamp(0, targetLeadingOffset + targetSlices.length)
        : targetLeadingOffset;

    // Safely re-seed page controller without bubbling disposal crashes
    _replaceViewPageController(targetSlot);
    _activeSlot = targetSlot;
    _currentChapter = targetChapter;

    widget.chapterController.loadChapter(targetChapter, userInitiated: false);

    final targetSliceIdx = targetSlot - targetLeadingOffset;
    if (targetSliceIdx >= 0 && targetSliceIdx < targetSlices.length) {
      _saveReadingPositionForSlot(targetSliceIdx, targetSlices);
    }

    if (mounted) {
      setState(() {
        _isSwappingChapter = false;
      });
    }
  }

  void _goToPreviousPage(int totalSlots) {
    if (_activeSlot > 0 && !_isPageAnimating) {
      widget.selectionController.clearSelection();
      widget.onClearSelection?.call();
      final target = _activeSlot - 1;
      final themeRepo = context.read<ReaderThemeRepository>();
      final useRealisticCurl = !_shouldForceInstantPageTurn(context) &&
          widget.readingMode != ReadingMode.vertical &&
          themeRepo.config.pageFlip;
      if (useRealisticCurl) {
        _handleSlotChanged(target);
      } else if (_viewPageController.hasClients) {
        _isPageAnimating = true;
        _viewPageController
            .animateToPage(
              target,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
            )
            .then((_) => _isPageAnimating = false)
            .catchError((_) => _isPageAnimating = false);
      }
    }
  }

  void _goToNextPage(int totalSlots) {
    if (_activeSlot < totalSlots - 1 && !_isPageAnimating) {
      widget.selectionController.clearSelection();
      widget.onClearSelection?.call();
      final target = _activeSlot + 1;
      final themeRepo = context.read<ReaderThemeRepository>();
      final useRealisticCurl = !_shouldForceInstantPageTurn(context) &&
          widget.readingMode != ReadingMode.vertical &&
          themeRepo.config.pageFlip;
      if (useRealisticCurl) {
        _handleSlotChanged(target);
      } else if (_viewPageController.hasClients) {
        _isPageAnimating = true;
        _viewPageController
            .animateToPage(
              target,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
            )
            .then((_) => _isPageAnimating = false)
            .catchError((_) => _isPageAnimating = false);
      }
    }
  }

  bool _shouldForceInstantPageTurn(BuildContext context, {bool listen = false}) {
    final hostData = listen
        ? ReaderHostContext.of(context)
        : ReaderHostContext.read(context);
    if (hostData.forceInstantPageTurn) return true;
    try {
      return listen
          ? context.select<ReaderMemoryGovernor, bool>((g) => g.isThermallyThrottled)
          : context.read<ReaderMemoryGovernor>().isThermallyThrottled;
    } catch (_) {
      return false;
    }
  }

  void _handleTapUp(TapUpDetails details, Size size, int totalSlots) {
    final themeRepo = context.read<ReaderThemeRepository>();
    final useRealisticCurl = !_shouldForceInstantPageTurn(context) &&
        widget.readingMode != ReadingMode.vertical &&
        themeRepo.config.pageFlip;

    if (widget.readingMode == ReadingMode.vertical) {
      const marginRatio = 0.15;
      final tapY = details.localPosition.dy;
      final height = size.height;
      if (tapY < height * marginRatio) {
        _goToPreviousPage(totalSlots);
      } else if (tapY > height * (1.0 - marginRatio)) {
        _goToNextPage(totalSlots);
      } else {
        widget.onToggleChrome();
        widget.onTapUp(details);
      }
    } else {
      const marginRatio = 0.18;
      final tapX = details.localPosition.dx;
      final width = size.width;
      if (tapX < width * marginRatio) {
        if (useRealisticCurl) {
          _realisticPageTurnKey.currentState?.turnPageAnimated(-1);
        } else {
          _goToPreviousPage(totalSlots);
        }
      } else if (tapX > width * (1.0 - marginRatio)) {
        if (useRealisticCurl) {
          _realisticPageTurnKey.currentState?.turnPageAnimated(1);
        } else {
          _goToNextPage(totalSlots);
        }
      } else {
        widget.onToggleChrome();
        widget.onTapUp(details);
      }
    }
  }

  void _handleSlotChanged(int newSlot, [BoxConstraints? constraints]) {
    if (_isSwappingChapter) return;
    widget.selectionController.clearSelection();
    widget.selectionController.pruneChapter(_currentChapter);
    widget.onClearSelection?.call();
    widget.ttsController.resetDomCursor();
    _activeSlot = newSlot;

    final themeRepo = context.read<ReaderThemeRepository>();
    final annotationRepo = context.read<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);

    final innerConstraints = constraints ?? _getInnerConstraints();
    final (availWidth, availHeight) = _computeAvailableDimensions(innerConstraints, themeRepo.config);

    final slices = _getPagedSlices(
      _currentChapter,
      availWidth,
      availHeight,
      themeRepo.config,
      annotations,
    );

    final totalChapters = widget.chapterController.chapters?.length ?? 0;
    final hasLeading = _currentChapter > 0;
    final leadingOffset = hasLeading ? 1 : 0;
    final trailingSlot = leadingOffset + slices.length;

    if (hasLeading && newSlot == 0) {
      _swapToAdjacentChapter(targetChapter: _currentChapter - 1, landOnLastPage: true, constraints: innerConstraints);
    } else if (_currentChapter < totalChapters - 1 && newSlot == trailingSlot) {
      _swapToAdjacentChapter(targetChapter: _currentChapter + 1, landOnLastPage: false, constraints: innerConstraints);
    } else {
      final sliceIdx = newSlot - leadingOffset;
      _saveReadingPositionForSlot(sliceIdx, slices);
      if (mounted) setState(() {});
    }
  }

  Widget _buildPageItem(
    BuildContext context,
    int chapterIndex,
    PageSlice? slice,
    int totalSlots, {
    required Size viewportSize,
    required PagedViewportMetrics metrics,
    required ReaderThemeConfig themeConfig,
    required List<Annotation> annotations,
  }) {
    if (slice == null) return const SizedBox.shrink();
    final html = widget.chapterController.allChapterContents.length > chapterIndex
        ? widget.chapterController.allChapterContents[chapterIndex]
        : '';
    final sliceIdx = slice.pageIndex;
    final sig = _chapterLayoutSignature(
      chapterIndex,
      metrics.availableWidth,
      metrics.availableHeight,
      themeConfig,
    );
    final currentAdj = _overflowAdjustments[sig] ?? 0.0;

    return SelectionArea(
      key: widget.selectionController.keyForPage(chapterIndex, sliceIdx),
      onSelectionChanged: (content) =>
          widget.selectionController.updateSelection('$chapterIndex-$sliceIdx', content),
      contextMenuBuilder: (context, selectableRegionState) =>
          ReaderSelectionMenuBuilder.build(
            context: context,
            selectableRegionState: selectableRegionState,
            selectedContent: widget.selectionController.selectedContent,
            onAnnotate: widget.onAnnotate,
            onSelectionCleared: () =>
                widget.selectionController.updateSelection('$chapterIndex-$sliceIdx', null),
          ),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) {
          _hadSelectionOnTapDown = widget.selectionController.hasSelection;
        },
        onTapCancel: () {
          _hadSelectionOnTapDown = false;
        },
        onTapUp: (details) {
          final shouldConsume =
              _hadSelectionOnTapDown || widget.selectionController.tryDismissSelection();
          _hadSelectionOnTapDown = false;
          if (shouldConsume) {
            widget.selectionController.clearSelection();
            return;
          }
          final renderObject = context.findRenderObject();
          final resolvedSize = (renderObject is RenderBox && renderObject.hasSize)
              ? renderObject.size
              : viewportSize;
          _handleTapUp(details, resolvedSize, totalSlots);
        },
        child: SizedBox.expand(
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0.0,
              maxHeight: double.infinity,
              child: Padding(
                padding: metrics.outerPadding,
                child: PageOverflowGuard(
                  maxAllowedHeight: metrics.availableHeight,
                  sliceKey:
                      '$chapterIndex:${slice.pageIndex}:${slice.startCharOffset}:${slice.endCharOffset}:${metrics.availableHeight.toStringAsFixed(1)}:$currentAdj',
                  onOverflow: (actualHeight, overflowPx) {
                    final passes = _overflowPassCount[sig] ?? 0;
                    if (passes >= 2) return;
                    if (slice.endCharOffset - slice.startCharOffset <= 80 &&
                        slice.html.contains('<img')) {
                      return;
                    }
                    if (slice.html.contains('data-ferrous-tall-table="true"') ||
                        (slice.html.contains('<table') &&
                            slice.html.contains('data-ferrous-table-role="data"') &&
                            (!slice.html.contains('ferrous-prose') ||
                                slice.endCharOffset - slice.startCharOffset <= 1200))) {
                      return;
                    }
                    final nextAdj = (currentAdj + overflowPx + 4.0)
                        .clamp(0.0, metrics.availableHeight * 0.25);
                    if (nextAdj <= currentAdj + 0.5) return;
                    final currentSlices = _getPagedSlices(
                      _currentChapter,
                      metrics.availableWidth,
                      metrics.availableHeight,
                      themeConfig,
                      annotations,
                    );
                    final leadingOffset = _currentChapter > 0 ? 1 : 0;
                    final anchorOffset = currentSlices.isEmpty
                        ? slice.startCharOffset
                        : currentSlices[
                                (_activeSlot - leadingOffset)
                                    .clamp(0, currentSlices.length - 1)]
                            .startCharOffset;
                    _overflowAdjustments[sig] = nextAdj;
                    _overflowPassCount[sig] = passes + 1;
                    if (!mounted) return;
                    int? syncSlot;
                    setState(() {
                      if (chapterIndex == _currentChapter) {
                        final updatedSlices = _getPagedSlices(
                          _currentChapter,
                          metrics.availableWidth,
                          metrics.availableHeight,
                          themeConfig,
                          annotations,
                        );
                        final newIdx = _findSliceForOffset(updatedSlices, anchorOffset);
                        final newSlot = leadingOffset + newIdx;
                        if (newSlot != _activeSlot && updatedSlices.isNotEmpty) {
                          syncSlot = newSlot;
                        }
                        _activeSlot = newSlot;
                      }
                    });
                    final targetSlot = syncSlot;
                    if (targetSlot != null) {
                      final useRealisticCurl =
                          widget.readingMode != ReadingMode.vertical && themeConfig.pageFlip;
                      if (!useRealisticCurl) {
                        if (_viewPageController.hasClients) {
                          final expectedChapter = _currentChapter;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted ||
                                _isSwappingChapter ||
                                _currentChapter != expectedChapter ||
                                _activeSlot != targetSlot ||
                                !_viewPageController.hasClients) {
                              return;
                            }
                            _viewPageController.jumpToPage(targetSlot);
                          });
                        } else {
                          _replaceViewPageController(targetSlot);
                        }
                      }
                    }
                  },
                  child: EpubContentViewer(
                    chapterIndex: chapterIndex,
                    htmlContent: html,
                    chapterController: widget.chapterController,
                    ttsController: widget.ttsController,
                    pageSlice: slice,
                    availablePageHeight: metrics.availableHeight,
                    searchController: widget.searchController,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _scheduleAdjacentPrePagination({
    required int chapter,
    required int totalChapters,
    required double availWidth,
    required double availHeight,
    required ReaderThemeConfig themeConfig,
    required List<Annotation> annotations,
  }) {
    final prevAnnSig = chapter - 1 >= 0
        ? annotations
            .where((a) => a.chapterIndex == chapter - 1)
            .map((a) => '${a.id}:${a.color}')
            .join(',')
        : '';
    final nextAnnSig = chapter + 1 < totalChapters
        ? annotations
            .where((a) => a.chapterIndex == chapter + 1)
            .map((a) => '${a.id}:${a.color}')
            .join(',')
        : '';
    final sig =
        '$chapter:${availWidth.toInt()}x${availHeight.toInt()}:'
        '${themeConfig.fontSize.toStringAsFixed(1)}:${themeConfig.lineHeight.toStringAsFixed(2)}:'
        '${themeConfig.paragraphSpacing.toStringAsFixed(1)}:${themeConfig.fontFamily}:'
        '${themeConfig.textAlign}:${themeConfig.fontWeight}:${themeConfig.wordSpacing.toStringAsFixed(2)}:'
        '${themeConfig.paragraphIndent}:${themeConfig.hyphenation}:${themeConfig.usePublisherStyles}:'
        '$prevAnnSig|$nextAnnSig';

    if (_lastPrePaginateSignature == sig) {
      return;
    }
    _lastPrePaginateSignature = sig;

    _prePaginateTimer?.cancel();
    _prePaginatePrevTimer?.cancel();

    _prePaginateTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || _currentChapter != chapter) return;
      if (chapter + 1 < totalChapters) {
        _getPagedSlices(chapter + 1, availWidth, availHeight, themeConfig, annotations);
      }
      if (chapter - 1 >= 0) {
        _prePaginatePrevTimer = Timer(const Duration(milliseconds: 120), () {
          if (!mounted || _currentChapter != chapter) return;
          _getPagedSlices(chapter - 1, availWidth, availHeight, themeConfig, annotations);
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final totalChapters = widget.chapterController.chapters?.length ?? 0;
    if (totalChapters == 0) return const SizedBox.shrink();

    final typo = context.select<
        ReaderThemeRepository,
        ({
          double fontSize,
          double lineHeight,
          double paragraphSpacing,
          String fontFamily,
          int fontWeight,
          String textAlign,
          double wordSpacing,
          bool paragraphIndent,
          bool hyphenation,
          bool pageMargins,
          bool usePublisherStyles,
          bool pageFlip,
        })>(
      (r) => (
        fontSize: r.config.fontSize,
        lineHeight: r.config.lineHeight,
        paragraphSpacing: r.config.paragraphSpacing,
        fontFamily: r.config.fontFamily,
        fontWeight: r.config.fontWeight,
        textAlign: r.config.textAlign,
        wordSpacing: r.config.wordSpacing,
        paragraphIndent: r.config.paragraphIndent,
        hyphenation: r.config.hyphenation,
        pageMargins: r.config.pageMargins,
        usePublisherStyles: r.config.usePublisherStyles,
        pageFlip: r.config.pageFlip,
      ),
    );
    final fontKey = '${typo.fontFamily}:${typo.fontWeight}';
    if (_lastFontKey != fontKey) {
      _lastFontKey = fontKey;
      _checkFontReadiness(typo.fontFamily, typo.fontWeight);
    }
    final themeConfig = ReaderThemeConfig(
      fontSize: typo.fontSize,
      lineHeight: typo.lineHeight,
      paragraphSpacing: typo.paragraphSpacing,
      fontFamily: typo.fontFamily,
      fontWeight: typo.fontWeight,
      textAlign: typo.textAlign,
      wordSpacing: typo.wordSpacing,
      paragraphIndent: typo.paragraphIndent,
      hyphenation: typo.hyphenation,
      pageMargins: typo.pageMargins,
      usePublisherStyles: typo.usePublisherStyles,
      pageFlip: typo.pageFlip,
    );
    final annotationRepo = context.watch<AnnotationRepository>();
    final annotations = annotationRepo.getAnnotationsForBook(widget.chapterController.book.id);

    return SafeArea(
      top: true,
      bottom: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
          final metrics = PagedViewportMetrics.compute(constraints, themeConfig);
          final availWidth = metrics.availableWidth;
          final availHeight = metrics.availableHeight;

          final slices = _getPagedSlices(
            _currentChapter,
            availWidth,
            availHeight,
            themeConfig,
            annotations,
          );

          final hasLeading = _currentChapter > 0;
          final leadingOffset = hasLeading ? 1 : 0;
          final hasTrailing = _currentChapter < totalChapters - 1;
          final trailingSlot = leadingOffset + slices.length;
          final totalSlots = slices.length + leadingOffset + (hasTrailing ? 1 : 0);

          // Ensure _activeSlot is clamped within valid bounds
          if (_activeSlot >= totalSlots) {
            _activeSlot = (totalSlots - 1).clamp(0, totalSlots);
          }

          // Seed active page slice bounds on ChapterController
          final activeSliceIdx = _activeSlot - leadingOffset;
          if (activeSliceIdx >= 0 && activeSliceIdx < slices.length) {
            final activeSlice = slices[activeSliceIdx];
            widget.chapterController.setActivePageBounds(
              activeSlice.startCharOffset,
              activeSlice.endCharOffset,
            );
          }

          // Debounced & staggered pre-pagination for adjacent sentinels
          _scheduleAdjacentPrePagination(
            chapter: _currentChapter,
            totalChapters: totalChapters,
            availWidth: availWidth,
            availHeight: availHeight,
            themeConfig: themeConfig,
            annotations: annotations,
          );

          final useRealisticCurl = !_shouldForceInstantPageTurn(context, listen: true) &&
              widget.readingMode != ReadingMode.vertical &&
              themeConfig.pageFlip;

          if (useRealisticCurl) {
            return TableGestureCoordinatorScope(
              coordinator: _tableGestureCoordinator,
              child: RealisticPageTurn(
              key: _realisticPageTurnKey,
              chapterIndex: _currentChapter,
              pageCount: totalSlots,
              currentPage: _activeSlot,
              useSmoothReflowablePhysics: true,
              onPageChanged: (slot) => _handleSlotChanged(slot, constraints),
              onToggleChrome: widget.onToggleChrome,
              onTapUp: widget.onTapUp,
              onTryDismissSelection: widget.selectionController.tryDismissSelection,
              onClearSelection: widget.selectionController.clearSelection,
              canSwipe: () => !widget.selectionController.hasSelection,
              pageBuilder: (context, slot) {
                if (hasLeading && slot == 0) {
                  final prevSlices = _getPagedSlices(
                    _currentChapter - 1,
                    availWidth,
                    availHeight,
                    themeConfig,
                    annotations,
                  );
                  final prevSlice = prevSlices.isNotEmpty ? prevSlices.last : null;
                  return _buildPageItem(
                    context,
                    _currentChapter - 1,
                    prevSlice,
                    totalSlots,
                    viewportSize: viewportSize,
                    metrics: metrics,
                    themeConfig: themeConfig,
                    annotations: annotations,
                  );
                }
                if (hasTrailing && slot == trailingSlot) {
                  final nextSlices = _getPagedSlices(
                    _currentChapter + 1,
                    availWidth,
                    availHeight,
                    themeConfig,
                    annotations,
                  );
                  final nextSlice = nextSlices.isNotEmpty ? nextSlices.first : null;
                  return _buildPageItem(
                    context,
                    _currentChapter + 1,
                    nextSlice,
                    totalSlots,
                    viewportSize: viewportSize,
                    metrics: metrics,
                    themeConfig: themeConfig,
                    annotations: annotations,
                  );
                }
                final sliceIdx = slot - leadingOffset;
                final slice = (sliceIdx >= 0 && sliceIdx < slices.length) ? slices[sliceIdx] : null;
                return _buildPageItem(
                  context,
                  _currentChapter,
                  slice,
                  totalSlots,
                  viewportSize: viewportSize,
                  metrics: metrics,
                  themeConfig: themeConfig,
                  annotations: annotations,
                );
              },
            ),
            );
          }

          if (!_viewPageController.hasClients && _viewPageController.initialPage != _activeSlot) {
            _replaceViewPageController(_activeSlot);
          }

          return NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollStartNotification && notification.dragDetails != null) {
                widget.selectionController.clearSelection();
                widget.onClearSelection?.call();
              }
              if (notification is ScrollEndNotification) {
                if (notification.depth != 0 || !_viewPageController.hasClients) return false;
                final settledSlot = _viewPageController.page?.round();
                if (settledSlot == null || _isSwappingChapter) return false;

                if (hasLeading && settledSlot == 0) {
                  widget.ttsController.resetDomCursor();
                  _swapToAdjacentChapter(targetChapter: _currentChapter - 1, landOnLastPage: true, constraints: constraints);
                } else if (hasTrailing && settledSlot == trailingSlot) {
                  widget.ttsController.resetDomCursor();
                  _swapToAdjacentChapter(targetChapter: _currentChapter + 1, landOnLastPage: false, constraints: constraints);
                } else {
                  final sliceIdx = settledSlot - leadingOffset;
                  if (sliceIdx >= 0 && sliceIdx < slices.length) {
                    widget.ttsController.resetDomCursor();
                    _activeSlot = settledSlot;
                    _saveReadingPositionForSlot(sliceIdx, slices);
                  }
                }
              }
              return false;
            },
            child: TableGestureCoordinatorScope(
              coordinator: _tableGestureCoordinator,
              child: PageView.builder(
              key: ValueKey('epub-paged-pv-$_currentChapter-${widget.readingMode.name}'),
              controller: _viewPageController,
              scrollDirection: widget.readingMode == ReadingMode.vertical
                  ? Axis.vertical
                  : Axis.horizontal,
              itemCount: totalSlots,
              itemBuilder: (context, slot) {
                if (hasLeading && slot == 0) {
                  final prevSlices = _getPagedSlices(
                    _currentChapter - 1,
                    availWidth,
                    availHeight,
                    themeConfig,
                    annotations,
                  );
                  final prevSlice = prevSlices.isNotEmpty ? prevSlices.last : null;
                  return _buildPageItem(
                    context,
                    _currentChapter - 1,
                    prevSlice,
                    totalSlots,
                    viewportSize: viewportSize,
                    metrics: metrics,
                    themeConfig: themeConfig,
                    annotations: annotations,
                  );
                }
                if (hasTrailing && slot == trailingSlot) {
                  final nextSlices = _getPagedSlices(
                    _currentChapter + 1,
                    availWidth,
                    availHeight,
                    themeConfig,
                    annotations,
                  );
                  final nextSlice = nextSlices.isNotEmpty ? nextSlices.first : null;
                  return _buildPageItem(
                    context,
                    _currentChapter + 1,
                    nextSlice,
                    totalSlots,
                    viewportSize: viewportSize,
                    metrics: metrics,
                    themeConfig: themeConfig,
                    annotations: annotations,
                  );
                }
                final sliceIdx = slot - leadingOffset;
                final slice = (sliceIdx >= 0 && sliceIdx < slices.length) ? slices[sliceIdx] : null;
                return _buildPageItem(
                  context,
                  _currentChapter,
                  slice,
                  totalSlots,
                  viewportSize: viewportSize,
                  metrics: metrics,
                  themeConfig: themeConfig,
                  annotations: annotations,
                );
              },
            ),
            ),
          );
        },
      ),
    );
  }
}
