import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:ferrous/features/reader/widgets/ferrous_table_extension.dart';
import 'package:ferrous/features/reader/widgets/table_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/features/annotations/annotation_detail_sheet.dart';
import 'package:ferrous/features/reader/annotation_highlight_helper.dart';
import 'package:ferrous/features/reader/controllers/txt_chapter_controller.dart';
import 'package:ferrous/features/reader/controllers/txt_tts_controller.dart';
import 'package:ferrous/core/utils/safe_screen_paginator.dart';
import 'package:ferrous/core/utils/paged_layout_contract.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/features/reader/tts_highlight_extension.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class TxtContentViewer extends StatefulWidget {
  final int chapterIndex;
  final String htmlContent;
  final TxtChapterController chapterController;
  final TxtTtsController ttsController;
  final PageSlice? pageSlice;
  final bool useChunkKeys;
  final int? singleChunkIndex;
  final String? singleChunkHtml;

  const TxtContentViewer({
    super.key,
    required this.chapterIndex,
    required this.htmlContent,
    required this.chapterController,
    required this.ttsController,
    this.pageSlice,
    this.useChunkKeys = false,
    this.singleChunkIndex,
    this.singleChunkHtml,
  });

  @override
  State<TxtContentViewer> createState() => _TxtContentViewerState();
}

class _TxtContentViewerState extends State<TxtContentViewer> {
  static final Map<String, String> _chunkCache = {};
  String? _lastSliceCacheKey;
  String? _lastSliceRawHtml;
  String? _lastFormattedSliceHtml;

  String _formatContinuousChunkHtml(
    String rawChunk, {
    required bool hyphenation,
    required bool paragraphIndent,
    required List<Annotation> annotations,
  }) {
    var processed = annotations.isNotEmpty
        ? AnnotationHighlightHelper.applyHighlights(rawChunk, annotations)
        : rawChunk;

    final isParsed = widget.chapterController.isChapterParsed(widget.chapterIndex);
    processed = HyphenationHelper.processHtmlAndIndent(
      processed,
      applyHyphenation: hyphenation,
      applyIndent: paragraphIndent,
      alreadyDefragmented: true,
      alreadyIndentTagged: isParsed,
    );

    return processed;
  }

  String _formatChunk(
    String rawChunk,
    int chunkIndex, {
    required ReaderThemeConfig themeConfig,
    required List<Annotation> annotations,
  }) {
    if (widget.pageSlice != null) {
      final slice = widget.pageSlice!;
      final key =
          '${slice.pageIndex}:${slice.startCharOffset}:${slice.endCharOffset}:'
          '${slice.html.length}:${slice.html.hashCode}:'
          '${themeConfig.paragraphSpacing.toStringAsFixed(1)}:${themeConfig.textAlign}:'
          '${themeConfig.fontSize.toStringAsFixed(1)}:${themeConfig.lineHeight.toStringAsFixed(2)}:${themeConfig.fontFamily}';
      if (key == _lastSliceCacheKey &&
          _lastSliceRawHtml == slice.html &&
          _lastFormattedSliceHtml != null) {
        return _lastFormattedSliceHtml!;
      }
      final formatted = PagedHtmlStyleContract.applyPagedStyles(
        slice.html,
        usePublisherStyles: false,
        paragraphSpacing: themeConfig.paragraphSpacing,
        textAlign: themeConfig.textAlign,
        fontSize: themeConfig.fontSize,
        lineHeight: themeConfig.lineHeight,
        fontFamily: themeConfig.fontFamily,
      );
      _lastSliceCacheKey = key;
      _lastSliceRawHtml = slice.html;
      _lastFormattedSliceHtml = formatted;
      return formatted;
    }

    final bookId = widget.chapterController.book.id;
    final isParsed = widget.chapterController.isChapterParsed(widget.chapterIndex);
    final annotationSig = annotations.isEmpty
        ? '0'
        : annotations.map((a) => '${a.id}:${a.color}').join(',');
    final key =
        '$bookId:${widget.chapterIndex}:$chunkIndex:$isParsed:${themeConfig.hyphenation}:${themeConfig.paragraphIndent}:$annotationSig';

    final cached = _chunkCache[key];
    if (cached != null) return cached;

    final processed = _formatContinuousChunkHtml(
      rawChunk,
      hyphenation: themeConfig.hyphenation,
      paragraphIndent: themeConfig.paragraphIndent,
      annotations: annotations,
    );

    if (_chunkCache.length > 500) {
      _chunkCache.remove(_chunkCache.keys.first);
    }
    _chunkCache[key] = processed;
    return processed;
  }

  List<String> _getChapterChunks() {
    if (widget.pageSlice != null) {
      return [widget.pageSlice!.html];
    }
    final allChunks = widget.chapterController.allChapterChunks;
    if (widget.chapterIndex >= 0 && widget.chapterIndex < allChunks.length) {
      final chunks = allChunks[widget.chapterIndex];
      if (chunks.isNotEmpty) return chunks;
    }
    return [widget.htmlContent];
  }

  Widget _buildHtmlContent({
    required List<HtmlExtension> extensions,
    required double horizontalMargin,
    required ReaderThemeConfig themeConfig,
    List<Annotation> annotations = const [],
  }) {
    if (widget.singleChunkIndex != null && widget.pageSlice == null) {
      final chunkIdx = widget.singleChunkIndex!;
      final rawChunk = widget.singleChunkHtml ??
          (() {
            final all = _getChapterChunks();
            return (chunkIdx >= 0 && chunkIdx < all.length) ? all[chunkIdx] : widget.htmlContent;
          })();
      final formatted = _formatChunk(
        rawChunk,
        chunkIdx,
        themeConfig: themeConfig,
        annotations: annotations,
      );
      return _buildHtmlWidget(
        [formatted],
        chunkIndices: [chunkIdx],
        extensions: extensions,
        horizontalMargin: horizontalMargin,
        themeConfig: themeConfig,
      );
    }

    final baseChunks = _getChapterChunks();
    final displayChunks = <String>[];
    for (int i = 0; i < baseChunks.length; i++) {
      final formatted = _formatChunk(
        baseChunks[i],
        i,
        themeConfig: themeConfig,
        annotations: annotations,
      );
      displayChunks.add(formatted);
    }
    return _buildHtmlWidget(
      displayChunks,
      extensions: extensions,
      horizontalMargin: horizontalMargin,
      themeConfig: themeConfig,
    );
  }

  Widget _buildHtmlWidget(
    List<String> chunks, {
    List<int>? chunkIndices,
    required List<HtmlExtension> extensions,
    required double horizontalMargin,
    required ReaderThemeConfig themeConfig,
  }) {
    final fontData = ReaderFontHelper.resolveFont(
      themeConfig.fontFamily,
      themeConfig.fontWeight,
    );
    final boldFontData = ReaderFontHelper.resolveBoldFont(
      themeConfig.fontFamily,
      themeConfig.fontWeight,
    );

    final textureInfo = BookTextures.getById(themeConfig.paperTexture);
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;

    final isPaged = widget.pageSlice != null;

    final effectiveTextColor = isEInk
        ? const Color(0xFF1A1A18)
        : (themeConfig.paperTexture != BookTextures.none
            ? textureInfo.textColor
            : Theme.of(context).colorScheme.onSurface);

    final resolvedTextStyle = TextStyle(
      fontSize: themeConfig.fontSize,
      height: themeConfig.lineHeight,
      fontFamily: fontData.fontFamily,
      fontFamilyFallback: fontData.fontFamilyFallback,
      fontWeight: fontData.fontWeight,
      letterSpacing: themeConfig.wordSpacing,
      color: effectiveTextColor,
    );

    Widget buildChunkWidget(int localIdx) {
      final actualIdx = (chunkIndices != null && localIdx < chunkIndices.length)
          ? chunkIndices[localIdx]
          : localIdx;
      return RepaintBoundary(
        key: widget.useChunkKeys
            ? widget.chapterController.chunkKey(widget.chapterIndex, actualIdx)
            : ValueKey('txt_chunk_rb_${widget.chapterIndex}_$actualIdx'),
        child: Theme(
          data: Theme.of(context).copyWith(
            textTheme: Theme.of(context).textTheme.copyWith(
              bodyMedium: resolvedTextStyle,
            ),
          ),
          child: DefaultTextStyle(
            style: resolvedTextStyle,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
              child: Html(
                key: ValueKey('txt-html-chunk-${widget.chapterIndex}-$actualIdx'),
                data: chunks[localIdx],
                extensions: extensions,
                style: PagedHtmlStyleContract.buildHtmlStyleMap(
                  themeConfig: themeConfig,
                  fontData: fontData,
                  boldFontData: boldFontData,
                  effectiveTextColor: effectiveTextColor,
                  linkColor: isEInk
                      ? const Color(0xFF1A1A18)
                      : Theme.of(context).colorScheme.primary,
                  isEInk: isEInk,
                  isPaged: isPaged,
                  forcePlainParagraphMargin: true,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      key: ValueKey(
        widget.singleChunkIndex != null
            ? 'txt-html-pad-${widget.chapterIndex}-${widget.singleChunkIndex}'
            : 'txt-html-pad-${widget.chapterIndex}',
      ),
      padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
      child: chunks.length == 1
          ? buildChunkWidget(0)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < chunks.length; i++) buildChunkWidget(i),
              ],
            ),
    );
  }

  List<HtmlExtension> _buildExtensions({
    required BuildContext context,
    required ReaderThemeConfig themeConfig,
    required AnnotationRepository annotationRepo,
    required TtsHighlightStyle highlightStyle,
  }) {
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;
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
    final linkColor =
        isEInk ? const Color(0xFF1A1A18) : Theme.of(context).colorScheme.primary;

    HtmlExtension buildTtsExtension({required bool forFullView}) {
      return TtsHighlightExtension.build(
        isSpeaking: () =>
            widget.chapterIndex == widget.ttsController.speakingChapterIndex,
        isPaged: widget.pageSlice != null,
        ttsHighlightKey:
            forFullView ? null : widget.ttsController.ttsHighlightKey,
        highlightStyle: highlightStyle,
        primaryColor: Theme.of(context).colorScheme.primary,
        isEInk: isEInk,
      );
    }

    final annotationExtension = TagExtension.inline(
      tagsToExtend: {AnnotationHighlightHelper.highlightTag},
      builder: (ctx) {
        final text = ctx.node.text ?? '';
        final id = ctx.attributes['data-id'] ?? '';
        final colorVal =
            int.tryParse(ctx.attributes['data-color'] ?? '') ?? 0xFFFFF176;
        final resolvedVal = isEInk
            ? AnnotationColorPalette.resolveEInkColor(colorVal)
            : AnnotationColorPalette.resolveStandardColor(colorVal);
        final color = Color(resolvedVal);
        final style = ctx.style?.generateTextStyle() ?? const TextStyle();
        final hStyle = style.copyWith(
          backgroundColor: isEInk ? color : color.withValues(alpha: 0.35),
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
                  color: AnnotationColorPalette.eInkForegroundFor(resolvedVal),
                  backgroundColor: color,
                )
              : children;
          return TextSpan(
            children: styledChildren,
            style: hStyle,
            recognizer: TapGestureRecognizer()..onTap = handleTap,
          );
        }
        return TextSpan(
          text: text,
          style: hStyle,
          recognizer: TapGestureRecognizer()..onTap = handleTap,
        );
      },
    );

    final liveTtsExtension = buildTtsExtension(forFullView: false);

    return [
      FerrousTableExtension(
        themeConfig: themeConfig,
        fontData: fontData,
        boldFontData: boldFontData,
        tokens: tableTokens,
        linkColor: linkColor,
        cellExtensionsBuilder: ({required isNested, required forFullView}) => [
          forFullView ? buildTtsExtension(forFullView: true) : liveTtsExtension,
          annotationExtension,
        ],
      ),
      TagExtension.inline(
        tagsToExtend: {'p-indent', 'indent'},
        builder: (extensionContext) {
          if (!themeConfig.paragraphIndent) {
            return const TextSpan(text: '');
          }
          final indentWidth = (themeConfig.fontSize * 1.6).clamp(18.0, 42.0);
          return WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SizedBox(
              width: indentWidth,
              height: 1.0,
            ),
          );
        },
      ),
      TagExtension.inline(
        tagsToExtend: {'page-split-tail'},
        builder: (ctx) {
          final style = ctx.style?.generateTextStyle() ?? const TextStyle();
          final wsStr = ctx.attributes['data-word-spacing'] ?? '';
          final extraWs = double.tryParse(wsStr) ?? 0.0;
          final effectiveStyle = style.copyWith(
            wordSpacing: extraWs > 0 ? extraWs : null,
          );
          return PagedHtmlStyleContract.buildPageSplitTailInlineSpan(
            ctx.node,
            effectiveStyle,
            themeConfig,
            resolveTtsHighlightStyle: (baseStyle) =>
                TtsHighlightExtension.resolveHighlightStyle(
              baseStyle,
              highlightStyle: highlightStyle,
              primaryColor: Theme.of(context).colorScheme.primary,
              isEInk: isEInk,
            ),
          );
        },
      ),
      liveTtsExtension,
      annotationExtension,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final selected = context.select<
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
          String paperTexture,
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
        paperTexture: r.config.paperTexture,
      ),
    );
    final highlightStyle = context.select<ReaderThemeRepository, TtsHighlightStyle>(
      (r) => r.highlightStyle,
    );
    final highlightMode = context.select<ReaderThemeRepository, TtsHighlightMode>(
      (r) => r.highlightMode,
    );
    final themeConfig = ReaderThemeConfig(
      fontSize: selected.fontSize,
      lineHeight: selected.lineHeight,
      paragraphSpacing: selected.paragraphSpacing,
      fontFamily: selected.fontFamily,
      fontWeight: selected.fontWeight,
      textAlign: selected.textAlign,
      wordSpacing: selected.wordSpacing,
      paragraphIndent: selected.paragraphIndent,
      hyphenation: selected.hyphenation,
      pageMargins: selected.pageMargins,
      paperTexture: selected.paperTexture,
    );
    final annotationRepo = context.watch<AnnotationRepository>();

    final horizontalMargin = themeConfig.pageMargins ? 16.0 : 0.0;

    final chapterAnnotations = annotationRepo
        .getAnnotationsForBook(widget.chapterController.book.id)
        .where((a) => a.chapterIndex == widget.chapterIndex)
        .toList();

    final staticChild = _buildHtmlContent(
      extensions: _buildExtensions(
        context: context,
        themeConfig: themeConfig,
        annotationRepo: annotationRepo,
        highlightStyle: highlightStyle,
      ),
      horizontalMargin: horizontalMargin,
      themeConfig: themeConfig,
      annotations: chapterAnnotations,
    );

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.ttsController,
        widget.ttsController.highlightNotifier,
      ]),
      child: staticChild,
      builder: (context, child) {
        final isSpeakingChapter =
            widget.ttsController.speakingChapterIndex == widget.chapterIndex;
        final isTtsActive = widget.ttsController.showTtsControls ||
            widget.ttsController.ttsService.state != TtsState.stopped;
        final hasHighlight = widget.ttsController.lastHighlightStart != null;

        if (!isSpeakingChapter || !isTtsActive || !hasHighlight) {
          return child!;
        }

        final liveExtensions = _buildExtensions(
          context: context,
          themeConfig: themeConfig,
          annotationRepo: annotationRepo,
          highlightStyle: highlightStyle,
        );

        widget.ttsController.highlightKeyAssigned = false;
        final highlightStart = widget.ttsController.lastHighlightStart!;
        final highlightEnd = widget.ttsController.lastHighlightEnd ?? highlightStart;

        // Paged mode: inject <tts-highlight> directly on the cached formatted slice HTML
        if (widget.pageSlice != null) {
          final slice = widget.pageSlice!;
          if (highlightStart >= slice.startCharOffset && highlightStart < slice.endCharOffset) {
            final sliceCharLen =
                (slice.endCharOffset - slice.startCharOffset).clamp(0, double.maxFinite.toInt());
            final localStart = (highlightStart - slice.startCharOffset).clamp(0, sliceCharLen);
            final localEnd = (highlightEnd - slice.startCharOffset).clamp(localStart, sliceCharLen);

            final formattedSlice = _formatChunk(
              slice.html,
              0,
              themeConfig: themeConfig,
              annotations: chapterAnnotations,
            );
            final sliceHtml = widget.ttsController.buildTtsHighlightedHtml(
              formattedSlice,
              overrideStart: localStart,
              overrideEnd: localEnd,
              chapterRawStart: highlightStart,
              chapterRawEnd: highlightEnd,
              highlightMode: highlightMode,
            );
            WidgetsBinding.instance.addPostFrameCallback((_) {
              widget.ttsController.maybeEnsureHighlightVisible();
            });
            return _buildHtmlWidget(
              [sliceHtml],
              extensions: liveExtensions,
              horizontalMargin: horizontalMargin,
              themeConfig: themeConfig,
            );
          } else {
            return child!;
          }
        }

        final baseChunks = _getChapterChunks();
        final chunkOffsets = widget.chapterController.allChapterChunkOffsets.length > widget.chapterIndex
            ? widget.chapterController.allChapterChunkOffsets[widget.chapterIndex]
            : const <int>[0];

        int activeChunkIndex = 0;
        for (var i = 0; i < chunkOffsets.length; i++) {
          final start = chunkOffsets[i];
          final nextStart =
              (i + 1 < chunkOffsets.length) ? chunkOffsets[i + 1] : double.maxFinite.toInt();
          if (highlightStart >= start && highlightStart < nextStart) {
            activeChunkIndex = i;
            break;
          }
        }

        final chunkStartOffset =
            chunkOffsets.length > activeChunkIndex ? chunkOffsets[activeChunkIndex] : 0;
        final localStart = (highlightStart - chunkStartOffset).clamp(0, double.maxFinite.toInt());
        final localEnd =
            (highlightEnd - chunkStartOffset).clamp(localStart, double.maxFinite.toInt());

        // Single-chunk virtualized continuous mode: only rebuild the one chunk containing the active TTS word
        if (widget.singleChunkIndex != null) {
          final targetIdx = widget.singleChunkIndex!;
          if (targetIdx != activeChunkIndex) {
            return child!;
          }
          final rawChunk = widget.singleChunkHtml ??
              (targetIdx < baseChunks.length ? baseChunks[targetIdx] : widget.htmlContent);
          final formattedChunk = _formatChunk(
            rawChunk,
            targetIdx,
            themeConfig: themeConfig,
            annotations: chapterAnnotations,
          );
          final highlighted = widget.ttsController.buildTtsHighlightedHtml(
            formattedChunk,
            overrideStart: localStart,
            overrideEnd: localEnd,
            chapterRawStart: highlightStart,
            chapterRawEnd: highlightEnd,
            highlightMode: highlightMode,
          );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            widget.ttsController.maybeEnsureHighlightVisible();
          });
          return _buildHtmlWidget(
            [highlighted],
            chunkIndices: [targetIdx],
            extensions: liveExtensions,
            horizontalMargin: horizontalMargin,
            themeConfig: themeConfig,
          );
        }

        final ttsChunks = <String>[];
        for (var i = 0; i < baseChunks.length; i++) {
          final formattedChunk = _formatChunk(
            baseChunks[i],
            i,
            themeConfig: themeConfig,
            annotations: chapterAnnotations,
          );
          if (i == activeChunkIndex) {
            ttsChunks.add(widget.ttsController.buildTtsHighlightedHtml(
              formattedChunk,
              overrideStart: localStart,
              overrideEnd: localEnd,
              chapterRawStart: highlightStart,
              chapterRawEnd: highlightEnd,
              highlightMode: highlightMode,
            ));
          } else {
            ttsChunks.add(formattedChunk);
          }
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          widget.ttsController.maybeEnsureHighlightVisible();
        });

        return _buildHtmlWidget(
          ttsChunks,
          extensions: liveExtensions,
          horizontalMargin: horizontalMargin,
          themeConfig: themeConfig,
        );
      },
    );
  }
}
