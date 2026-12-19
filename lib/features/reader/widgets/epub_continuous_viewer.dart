import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/controllers/continuous_scroll_helper.dart';
import 'package:ferrous/features/reader/controllers/epub_chapter_controller.dart';
import 'package:ferrous/features/reader/controllers/epub_tts_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_mode_controller.dart';
import 'package:ferrous/features/reader/controllers/reader_selection_controller.dart';
import 'package:ferrous/features/reader/widgets/reader_selection_menu_builder.dart';
import 'epub_content_viewer.dart';

class EpubContinuousViewer extends StatefulWidget {
  final EpubChapterController chapterController;
  final EpubTtsController ttsController;
  final ReaderModeController modeController;
  final double chapterSpacing;
  final double topPadding;
  final double bottomPadding;
  final VoidCallback onToggleChrome;
  final Function(TapUpDetails) onTapUp;
  final bool Function()? onTryDismissSelection;
  final VoidCallback? onClearSelection;
  final ReaderSelectionController selectionController;
  final void Function(String cleanText) onAnnotate;
  final ChapterSearchController? searchController;

  const EpubContinuousViewer({
    super.key,
    required this.chapterController,
    required this.ttsController,
    required this.modeController,
    this.chapterSpacing = 48.0,
    this.topPadding = 16.0,
    this.bottomPadding = 100.0,
    required this.onToggleChrome,
    required this.onTapUp,
    this.onTryDismissSelection,
    this.onClearSelection,
    required this.selectionController,
    required this.onAnnotate,
    this.searchController,
  });

  @override
  State<EpubContinuousViewer> createState() => _EpubContinuousViewerState();
}

class _EpubContinuousViewerState extends State<EpubContinuousViewer> {
  ({
    double fontSize,
    double lineHeight,
    String fontFamily,
    bool pageMargins,
    double paragraphSpacing,
    bool paragraphIndent,
  })? _lastLayoutConfig;
  Size? _lastScreenSize;
  bool _hadSelectionOnTapDown = false;
  int _lastSearchNavRevision = -1;

  @override
  void initState() {
    super.initState();
    widget.chapterController.setCenteredContinuousActive(true);
    widget.searchController?.addListener(_onSearchControllerChanged);
  }

  @override
  void didUpdateWidget(EpubContinuousViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterController != widget.chapterController) {
      oldWidget.chapterController.setCenteredContinuousActive(false);
      widget.chapterController.setCenteredContinuousActive(true);
    }
    if (oldWidget.searchController != widget.searchController) {
      oldWidget.searchController?.removeListener(_onSearchControllerChanged);
      widget.searchController?.addListener(_onSearchControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.searchController?.removeListener(_onSearchControllerChanged);
    widget.chapterController.setCenteredContinuousActive(false);
    super.dispose();
  }

  void _onSearchControllerChanged() {
    if (!mounted) return;
    final sc = widget.searchController;
    if (sc == null || !sc.isActive) return;
    if (sc.navigationRevision == _lastSearchNavRevision) return;
    final match = sc.activeMatch;
    if (match == null) return;
    _lastSearchNavRevision = sc.navigationRevision;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (sc.activeMatchKey.currentContext != null) {
        sc.maybeEnsureActiveMatchVisible();
        return;
      }
      widget.chapterController.jumpToCharOffsetInContinuousMode(
        sc.chapterIndex,
        match.start,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            sc.maybeEnsureActiveMatchVisible();
          }
        });
      });
    });
  }

  Widget _buildChunkItem(
    BuildContext context,
    ContinuousChunkPlan plan,
    ContinuousChunkRef ref,
  ) {
    final controller = widget.chapterController;
    final totalChapters = controller.chapters?.length ?? 0;
    if (ref.chapterIndex < 0 || ref.chapterIndex >= totalChapters) {
      return const SizedBox.shrink();
    }

    controller.ensureChapterPrefetched(ref.chapterIndex);

    final chunks = ref.chapterIndex < controller.allChapterChunks.length
        ? controller.allChapterChunks[ref.chapterIndex]
        : const <String>[];
    final htmlContent = ref.chapterIndex < controller.allChapterContents.length
        ? controller.allChapterContents[ref.chapterIndex]
        : '';
    final chunkHtml = (ref.chunkIndex >= 0 && ref.chunkIndex < chunks.length)
        ? chunks[ref.chunkIndex]
        : htmlContent;

    final chapterChunkCount = plan.chunkCountForChapter(ref.chapterIndex);
    final isFirstChunk = ref.chunkIndex == 0;
    final isLastChunkOfBook =
        ref.chapterIndex == totalChapters - 1 && ref.chunkIndex == chapterChunkCount - 1;
    final outerKey = (isFirstChunk && ref.chapterIndex < controller.chapterKeys.length)
        ? controller.chapterKeys[ref.chapterIndex]
        : null;

    return Padding(
      key: outerKey,
      padding: EdgeInsets.only(
        left: 16.0,
        right: 16.0,
        top: isFirstChunk
            ? (ref.chapterIndex == 0 ? widget.topPadding : widget.chapterSpacing)
            : 0.0,
        bottom: isLastChunkOfBook ? widget.bottomPadding : 0.0,
      ),
      child: EpubContentViewer(
        chapterIndex: ref.chapterIndex,
        htmlContent: htmlContent,
        singleChunkIndex: ref.chunkIndex,
        singleChunkHtml: chunkHtml,
        chapterController: controller,
        ttsController: widget.ttsController,
        useChunkKeys: true,
        searchController: widget.searchController,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chapterController.chapters == null) return const SizedBox.shrink();

    final layoutConfig = context.select<
        ReaderThemeRepository,
        ({
          double fontSize,
          double lineHeight,
          String fontFamily,
          bool pageMargins,
          double paragraphSpacing,
          bool paragraphIndent,
        })>(
      (r) => (
        fontSize: r.config.fontSize,
        lineHeight: r.config.lineHeight,
        fontFamily: r.config.fontFamily,
        pageMargins: r.config.pageMargins,
        paragraphSpacing: r.config.paragraphSpacing,
        paragraphIndent: r.config.paragraphIndent,
      ),
    );
    final screenSize = MediaQuery.sizeOf(context);

    // Invalidate cached chapter heights and bounds when typography or screen orientation changes
    if (_lastLayoutConfig != null &&
        (_lastLayoutConfig != layoutConfig || _lastScreenSize != screenSize)) {
      widget.chapterController.clearRecordedChapterHeights();
    }
    _lastLayoutConfig = layoutConfig;
    _lastScreenSize = screenSize;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification && notification.dragDetails != null) {
          widget.selectionController.clearSelection();
          widget.onClearSelection?.call();
        }
        if (widget.chapterController.isTransitioningMode ||
            widget.chapterController.isRestoringPosition ||
            widget.chapterController.isProgrammaticScroll) {
          return false;
        }
        if (notification is ScrollEndNotification ||
            (notification is UserScrollNotification &&
                notification.direction == ScrollDirection.idle)) {
          widget.chapterController.updateCurrentChapterFromScroll(context, force: true);
        } else if (notification is ScrollUpdateNotification) {
          widget.chapterController.updateCurrentChapterFromScroll(context);
        }
        return false;
      },
      child: SelectionArea(
        key: widget.selectionController.keyForContinuousMode(),
        contextMenuBuilder: (context, selectableRegionState) => ReaderSelectionMenuBuilder.build(
          context: context,
          selectableRegionState: selectableRegionState,
          selectedContent: widget.selectionController.selectedContent,
          onAnnotate: widget.onAnnotate,
          onSelectionCleared: () => widget.selectionController.updateSelection(
            'continuous-viewport',
            null,
          ),
        ),
        onSelectionChanged: (content) {
          widget.selectionController.updateSelection(
            'continuous-viewport',
            content,
          );
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapDown: (details) {
            _hadSelectionOnTapDown = widget.selectionController.hasSelection;
          },
          onTapCancel: () {
            _hadSelectionOnTapDown = false;
          },
          onTapUp: (details) {
            if (_hadSelectionOnTapDown || widget.selectionController.tryDismissSelection()) {
              _hadSelectionOnTapDown = false;
              return;
            }
            _hadSelectionOnTapDown = false;
            widget.onToggleChrome();
            widget.onTapUp(details);
          },
          child: ListenableBuilder(
            listenable: widget.chapterController,
            builder: (context, _) {
              final plan = widget.chapterController.continuousChunkPlan;
              final epoch = widget.chapterController.scrollEpoch;
              final centerKey = ValueKey('epub-continuous-center-$epoch');

              return CustomScrollView(
                key: ValueKey('epub-continuous-$epoch'),
                center: centerKey,
                controller: widget.chapterController.scrollController,
                scrollCacheExtent: const ScrollCacheExtent.pixels(600.0),
                slivers: [
                  if (plan.reverseItemCount > 0)
                    SliverList.builder(
                      itemCount: plan.reverseItemCount,
                      addRepaintBoundaries: true,
                      itemBuilder: (context, reverseIdx) {
                        final ref = plan.resolveReverse(reverseIdx);
                        return _buildChunkItem(context, plan, ref);
                      },
                    ),
                  SliverList.builder(
                    key: centerKey,
                    itemCount: plan.forwardItemCount,
                    addRepaintBoundaries: true,
                    itemBuilder: (context, forwardIdx) {
                      final ref = plan.resolveForward(forwardIdx);
                      return _buildChunkItem(context, plan, ref);
                    },
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
