import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:ferrous/features/reader/widgets/ferrous_table_extension.dart';
import 'package:ferrous/features/reader/widgets/table_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/features/annotations/annotation_detail_sheet.dart';
import 'package:ferrous/features/reader/annotation_highlight_helper.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/controllers/epub_chapter_controller.dart';
import 'package:ferrous/features/reader/controllers/epub_tts_controller.dart';
import 'package:ferrous/features/reader/html_search_highlight_helper.dart';
import 'package:ferrous/features/reader/search_highlight_extension.dart';
import 'package:ferrous/core/utils/safe_screen_paginator.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/features/reader/tts_highlight_extension.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';
import 'package:ferrous/core/utils/css_rule_resolver.dart';
import 'package:ferrous/core/utils/local_file_uri_resolver.dart';
import 'package:ferrous/core/utils/paged_layout_contract.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class EpubContentViewer extends StatefulWidget {
  final int chapterIndex;
  final String htmlContent;
  final EpubChapterController chapterController;
  final EpubTtsController ttsController;
  final PageSlice? pageSlice;
  final bool useChunkKeys;
  final double? availablePageHeight;
  final int? singleChunkIndex;
  final String? singleChunkHtml;
  final ChapterSearchController? searchController;

  const EpubContentViewer({
    super.key,
    required this.chapterIndex,
    required this.htmlContent,
    required this.chapterController,
    required this.ttsController,
    this.pageSlice,
    this.useChunkKeys = false,
    this.availablePageHeight,
    this.singleChunkIndex,
    this.singleChunkHtml,
    this.searchController,
  });

  /// Applies dynamic publisher styles, normalizing relative em/% font sizes
  /// against [fontSize] to prevent nested-inheritance double scaling in flutter_html.
  static String applyDynamicStyles(
    String html, {
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    double? fontSize,
    double? lineHeight,
    String? fontFamily,
  }) =>
      _EpubContentViewerState._applyDynamicStyles(
        html,
        usePublisherStyles: usePublisherStyles,
        paragraphSpacing: paragraphSpacing,
        textAlign: textAlign,
        fontSize: fontSize,
        lineHeight: lineHeight,
        fontFamily: fontFamily,
      );

  @override
  State<EpubContentViewer> createState() => _EpubContentViewerState();
}

class _EpubContentViewerState extends State<EpubContentViewer> {
  // Static chunk-level LRU cache keyed by bookId:chapterIndex:chunkIndex:hyphenation:paragraphIndent:annotationHash
  // Theme changes like font size, font family, margins, etc. do NOT invalidate this cache.
  static final Map<String, String> _chunkCache = {};
  String? _lastSliceCacheKey;
  String? _lastSliceRawHtml;
  String? _lastFormattedSliceHtml;

  static String _applyDynamicStyles(
    String html, {
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    double? fontSize,
    double? lineHeight,
    String? fontFamily,
  }) =>
      PagedHtmlStyleContract.applyPagedStyles(
        html,
        usePublisherStyles: usePublisherStyles,
        paragraphSpacing: paragraphSpacing,
        textAlign: textAlign,
        fontSize: fontSize,
        lineHeight: lineHeight,
        fontFamily: fontFamily,
      );

  static String _formatPageSliceHtml(
    String sliceHtml, {
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    required double fontSize,
    double? lineHeight,
    String? fontFamily,
  }) {
    return _applyDynamicStyles(
      sliceHtml,
      usePublisherStyles: usePublisherStyles,
      paragraphSpacing: paragraphSpacing,
      textAlign: textAlign,
      fontSize: fontSize,
      lineHeight: lineHeight,
      fontFamily: fontFamily,
    );
  }

  String _formatContinuousChunkHtml(
    String rawChunk, {
    required bool hyphenation,
    required bool paragraphIndent,
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    required double fontSize,
    double? lineHeight,
    String? fontFamily,
    required List<Annotation> annotations,
  }) {
    // Strict Pipeline Order:
    // 1. Base chunk HTML with dynamic styles injected
    var processed = _applyDynamicStyles(
      rawChunk,
      usePublisherStyles: usePublisherStyles,
      paragraphSpacing: paragraphSpacing,
      textAlign: textAlign,
      fontSize: fontSize,
      lineHeight: lineHeight,
      fontFamily: fontFamily,
    );

    // 2. Inject annotation highlights into DOM FIRST (so clean text matches exactly before hyphenation)
    if (annotations.isNotEmpty) {
      processed = AnnotationHighlightHelper.applyHighlights(processed, annotations);
    }

    // 3. Process hyphenation and paragraph indentation with CSS AST rule awareness
    final isParsed = widget.chapterController.isChapterParsed(widget.chapterIndex);
    final cssRules = usePublisherStyles
        ? widget.chapterController.getCssRulesForChapter(widget.chapterIndex)
        : const <String, ResolvedCssRule>{};

    processed = HyphenationHelper.processHtmlAndIndent(
      processed,
      applyHyphenation: hyphenation,
      applyIndent: paragraphIndent,
      cssRules: cssRules,
      alreadyDefragmented: isParsed,
      alreadyIndentTagged: isParsed && usePublisherStyles,
    );

    return processed;
  }

  String _formatChunk(
    String rawChunk,
    int chunkIndex, {
    required bool hyphenation,
    required bool paragraphIndent,
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    required double fontSize,
    double? lineHeight,
    String? fontFamily,
    required List<Annotation> annotations,
  }) {
    if (widget.pageSlice != null) {
      final slice = widget.pageSlice!;
      final lhSig = lineHeight != null ? lineHeight.toStringAsFixed(2) : 'default';
      final key =
          '${slice.pageIndex}:${slice.startCharOffset}:${slice.endCharOffset}:'
          '${slice.html.length}:${slice.html.hashCode}:$usePublisherStyles:'
          '${paragraphSpacing.toStringAsFixed(1)}:${textAlign ?? "default"}:'
          '${fontSize.toStringAsFixed(1)}:$lhSig:${fontFamily ?? "default"}';
      if (key == _lastSliceCacheKey &&
          _lastSliceRawHtml == slice.html &&
          _lastFormattedSliceHtml != null) {
        return _lastFormattedSliceHtml!;
      }
      final formatted = _formatPageSliceHtml(
        slice.html,
        usePublisherStyles: usePublisherStyles,
        paragraphSpacing: paragraphSpacing,
        textAlign: textAlign,
        fontSize: fontSize,
        lineHeight: lineHeight,
        fontFamily: fontFamily,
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
    final alignSig = textAlign ?? 'default';
    final lhSig = lineHeight != null ? lineHeight.toStringAsFixed(2) : 'default';
    final fontSig = fontFamily ?? 'default';
    final key = '$bookId:${widget.chapterIndex}:$chunkIndex:$isParsed:$hyphenation:$paragraphIndent:$usePublisherStyles:${paragraphSpacing.toStringAsFixed(1)}:$fontSize:$alignSig:$lhSig:$fontSig:$annotationSig';

    final cached = _chunkCache[key];
    if (cached != null) return cached;

    final processed = _formatContinuousChunkHtml(
      rawChunk,
      hyphenation: hyphenation,
      paragraphIndent: paragraphIndent,
      usePublisherStyles: usePublisherStyles,
      paragraphSpacing: paragraphSpacing,
      textAlign: textAlign,
      fontSize: fontSize,
      lineHeight: lineHeight,
      fontFamily: fontFamily,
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
        hyphenation: themeConfig.hyphenation,
        paragraphIndent: themeConfig.paragraphIndent,
        usePublisherStyles: themeConfig.usePublisherStyles,
        paragraphSpacing: themeConfig.paragraphSpacing,
        textAlign: themeConfig.textAlign,
        fontSize: themeConfig.fontSize,
        lineHeight: themeConfig.lineHeight,
        fontFamily: themeConfig.fontFamily,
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
        hyphenation: themeConfig.hyphenation,
        paragraphIndent: themeConfig.paragraphIndent,
        usePublisherStyles: themeConfig.usePublisherStyles,
        paragraphSpacing: themeConfig.paragraphSpacing,
        textAlign: themeConfig.textAlign,
        fontSize: themeConfig.fontSize,
        lineHeight: themeConfig.lineHeight,
        fontFamily: themeConfig.fontFamily,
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

    final useEInkPaperPalette =
        isEInk && themeConfig.paperTexture == BookTextures.none;
    final effectiveTextColor = themeConfig.paperTexture != BookTextures.none
        ? textureInfo.textColor
        : (useEInkPaperPalette
            ? EInkTokens.carbonInk
            : Theme.of(context).colorScheme.onSurface);
    final linkColor = useEInkPaperPalette
        ? EInkTokens.carbonInk
        : (themeConfig.paperTexture != BookTextures.none
            ? textureInfo.textColor
            : Theme.of(context).colorScheme.primary);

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
            : ValueKey('chunk_rb_${widget.chapterIndex}_$actualIdx'),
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
                key: ValueKey('chapter-html-chunk-${widget.chapterIndex}-$actualIdx'),
                data: chunks[localIdx],
                extensions: extensions,
                onLinkTap: (url, attributes, element) {
                  if (url == null || url.trim().isEmpty) return;
                  final trimmed = url.trim();
                  if (trimmed.startsWith('http://') ||
                      trimmed.startsWith('https://') ||
                      trimmed.startsWith('mailto:')) {
                    try {
                      launchUrl(Uri.parse(trimmed), mode: LaunchMode.externalApplication);
                    } catch (e) {
                      debugPrint('Error launching external URL $trimmed: $e');
                    }
                  } else {
                    widget.chapterController.navigateToHref(trimmed);
                  }
                },
                style: PagedHtmlStyleContract.buildHtmlStyleMap(
                  themeConfig: themeConfig,
                  fontData: fontData,
                  boldFontData: boldFontData,
                  effectiveTextColor: effectiveTextColor,
                  linkColor: linkColor,
                  isEInk: isEInk,
                  isPaged: isPaged,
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
            ? 'chapter-html-pad-${widget.chapterIndex}-${widget.singleChunkIndex}'
            : 'chapter-html-pad-${widget.chapterIndex}',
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

  Widget _buildEmbeddedImageWidget(ExtensionContext ctx, BuildContext context) {
    String src = '';
    String? alt = ctx.attributes['alt'];

    if (ctx.elementName == 'svg') {
      final imageChild = ctx.element?.querySelector('image, img');
      if (imageChild != null) {
        alt ??= imageChild.attributes['alt'];
        for (final entry in imageChild.attributes.entries) {
          final k = entry.key.toString().toLowerCase();
          if (k.contains('href') || k == 'src') {
            final val = entry.value.trim();
            if (val.isNotEmpty) {
              src = val;
              break;
            }
          }
        }
      }
      if (src.isEmpty) {
        src = ctx.attributes['data-src']?.trim() ?? '';
      }
    } else if (ctx.elementName == 'image') {
      for (final entry in ctx.attributes.entries) {
        final k = entry.key.toString().toLowerCase();
        if (k.contains('href') || k == 'src') {
          final val = entry.value.trim();
          if (val.isNotEmpty) {
            src = val;
            break;
          }
        }
      }
    } else if (ctx.elementName == 'object') {
      src = ctx.attributes['data']?.trim() ?? '';
    } else {
      // img
      src = ctx.attributes['src']?.trim() ?? '';
    }

    if (src.isEmpty) {
      return const SizedBox.shrink();
    }

    final imageProvider = _resolveImageProvider(
      src,
      allowedMediaDir: widget.chapterController.mediaCacheDirectory,
    );
    if (imageProvider == null) {
      if (alt != null && alt.isNotEmpty) {
        return Text(alt, style: const TextStyle(fontStyle: FontStyle.italic));
      }
      return const SizedBox.shrink();
    }

    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;
    final maxHeight = (widget.pageSlice != null && widget.availablePageHeight != null)
        ? (widget.availablePageHeight! - PagedHtmlStyleContract.imageVerticalChrome)
            .clamp(50.0, widget.availablePageHeight!)
        : screenHeight * 0.92;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8.0),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: screenWidth,
            maxHeight: maxHeight,
          ),
          child: Image(
            image: imageProvider,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            filterQuality: FilterQuality.medium,
            errorBuilder: (context, error, stackTrace) {
              debugPrint('Failed to render embedded image ($src): $error');
              if (alt != null && alt.isNotEmpty) {
                return Text(alt, style: const TextStyle(fontStyle: FontStyle.italic));
              }
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  static ImageProvider? _resolveImageProvider(
    String source, {
    Directory? allowedMediaDir,
  }) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('data:image/')) {
      final commaIdx = trimmed.indexOf(',');
      if (commaIdx != -1) {
        final b64 = trimmed.substring(commaIdx + 1).trim();
        try {
          final bytes = base64Decode(b64);
          return MemoryImage(bytes);
        } catch (e) {
          debugPrint('Error decoding base64 image: $e');
          return null;
        }
      }
    }

    if (trimmed.startsWith('file://')) {
      if (allowedMediaDir == null) return null;
      final file = LocalFileUriResolver.resolveExistingFile(
        trimmed,
        allowedRootDir: allowedMediaDir,
      );
      if (file != null) {
        return FileImage(file);
      }
      return null;
    }

    if (allowedMediaDir != null) {
      final directFile = File(trimmed);
      if (directFile.isAbsolute) {
        final confined = LocalFileUriResolver.resolveExistingFile(
          directFile.uri.toString(),
          allowedRootDir: allowedMediaDir,
        );
        if (confined != null) {
          return FileImage(confined);
        }
      }
    }

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return NetworkImage(trimmed);
    }

    if (trimmed.startsWith('asset:')) {
      return AssetImage(trimmed.substring(6));
    }

    return null;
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
    final contextAmbiance = context.ambiance;
    final ambiance = (currentTheme != null && contextAmbiance.appTheme != currentTheme)
        ? AppAmbianceTheme.forTheme(currentTheme)
        : contextAmbiance;
    final isEInk = ambiance.isEInk;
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
    final textureInfo = BookTextures.getById(themeConfig.paperTexture);
    final useEInkPaperPalette =
        isEInk && themeConfig.paperTexture == BookTextures.none;
    final linkColor = useEInkPaperPalette
        ? EInkTokens.carbonInk
        : (themeConfig.paperTexture != BookTextures.none
            ? textureInfo.textColor
            : Theme.of(context).colorScheme.primary);

    void handleLinkTap(
      String? url,
      Map<String, String> attributes,
      dom.Element? element,
    ) {
      if (url == null || url.trim().isEmpty) return;
      final trimmed = url.trim();
      if (trimmed.startsWith('http://') ||
          trimmed.startsWith('https://') ||
          trimmed.startsWith('mailto:')) {
        try {
          launchUrl(Uri.parse(trimmed), mode: LaunchMode.externalApplication);
        } catch (e) {
          debugPrint('Error launching external URL $trimmed: $e');
        }
      } else {
        widget.chapterController.navigateToHref(trimmed);
      }
    }

    final imageExtension = TagExtension(
      tagsToExtend: {'img', 'image', 'svg', 'object'},
      builder: (extensionContext) =>
          _buildEmbeddedImageWidget(extensionContext, context),
    );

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
        ambiance: ambiance,
      );
    }

    final annotationExtension = TagExtension.inline(
      tagsToExtend: {AnnotationHighlightHelper.highlightTag},
      builder: (ctx) {
        final text = ctx.node.text ?? '';
        final id = ctx.attributes['data-id'] ?? '';
        final colorVal =
            int.tryParse(ctx.attributes['data-color'] ?? '') ?? 0xFFFFF176;
        final resolvedVal = AnnotationColorPalette.resolveColorForTheme(
          ambiance.appTheme,
          colorVal,
        );
        final color = Color(resolvedVal);
        final fillAlpha = AnnotationColorPalette.highlightFillAlphaFor(
          ambiance.appTheme,
        );
        final style = ctx.style?.generateTextStyle() ?? const TextStyle();
        final hStyle = style.copyWith(
          backgroundColor: isEInk ? color : color.withValues(alpha: fillAlpha),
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
    final primaryColor = Theme.of(context).colorScheme.primary;
    final searchExtension = SearchHighlightExtension.build(
      searchController: widget.searchController,
      isPaged: widget.pageSlice != null,
      primaryColor: primaryColor,
      isEInk: isEInk,
      ambiance: ambiance,
    );
    final fullViewSearchExtension = SearchHighlightExtension.build(
      searchController: widget.searchController,
      isPaged: true,
      primaryColor: primaryColor,
      isEInk: isEInk,
      ambiance: ambiance,
    );

    return [
      imageExtension,
      FerrousTableExtension(
        themeConfig: themeConfig,
        fontData: fontData,
        boldFontData: boldFontData,
        tokens: tableTokens,
        linkColor: linkColor,
        onLinkTap: handleLinkTap,
        cellExtensionsBuilder: ({required isNested, required forFullView}) => [
          imageExtension,
          forFullView ? buildTtsExtension(forFullView: true) : liveTtsExtension,
          forFullView ? fullViewSearchExtension : searchExtension,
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
              primaryColor: primaryColor,
              isEInk: isEInk,
              ambiance: ambiance,
            ),
            resolveSearchHighlightStyle: (baseStyle, {required isActive}) =>
                SearchHighlightExtension.resolveStyle(
              baseStyle,
              isActive: isActive,
              primaryColor: primaryColor,
              isEInk: isEInk,
              ambiance: ambiance,
            ),
          );
        },
      ),
      liveTtsExtension,
      searchExtension,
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
          bool usePublisherStyles,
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
        usePublisherStyles: r.config.usePublisherStyles,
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
      usePublisherStyles: selected.usePublisherStyles,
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

    final listenables = <Listenable>[
      widget.ttsController,
      widget.ttsController.highlightNotifier,
      if (widget.searchController != null) widget.searchController!,
    ];

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      child: staticChild,
      builder: (context, child) {
        final isSpeakingChapter =
            widget.ttsController.speakingChapterIndex == widget.chapterIndex;
        final isTtsActive = widget.ttsController.showTtsControls ||
            widget.ttsController.ttsService.state != TtsState.stopped;
        final hasTtsHighlight = isSpeakingChapter &&
            isTtsActive &&
            widget.ttsController.lastHighlightStart != null;

        final searchCtrl = widget.searchController;
        final hasSearchMatches = searchCtrl != null &&
            searchCtrl.isActive &&
            searchCtrl.chapterIndex == widget.chapterIndex &&
            searchCtrl.matches.isNotEmpty;

        if (!hasTtsHighlight && !hasSearchMatches) {
          return child!;
        }

        final liveExtensions = _buildExtensions(
          context: context,
          themeConfig: themeConfig,
          annotationRepo: annotationRepo,
          highlightStyle: highlightStyle,
        );

        final highlightStart = hasTtsHighlight ? widget.ttsController.lastHighlightStart! : -1;
        final highlightEnd = hasTtsHighlight
            ? (widget.ttsController.lastHighlightEnd ?? highlightStart)
            : -1;
        final activeSearchMatch = hasSearchMatches ? searchCtrl.activeMatch : null;

        // Paged mode: inject highlights directly on the cached formatted slice HTML
        if (widget.pageSlice != null) {
          final slice = widget.pageSlice!;
          final hasTtsOverlap = hasTtsHighlight &&
              highlightStart >= slice.startCharOffset &&
              highlightStart < slice.endCharOffset;
          final hasSearchOverlap = hasSearchMatches &&
              searchCtrl.hasMatchInRange(slice.startCharOffset, slice.endCharOffset);

          if (!hasTtsOverlap && !hasSearchOverlap) {
            return child!;
          }

          var sliceHtml = _formatChunk(
            slice.html,
            0,
            hyphenation: themeConfig.hyphenation,
            paragraphIndent: themeConfig.paragraphIndent,
            usePublisherStyles: themeConfig.usePublisherStyles,
            paragraphSpacing: themeConfig.paragraphSpacing,
            textAlign: themeConfig.textAlign,
            fontSize: themeConfig.fontSize,
            lineHeight: themeConfig.lineHeight,
            fontFamily: themeConfig.fontFamily,
            annotations: chapterAnnotations,
          );

          if (hasSearchOverlap) {
            final activeLocal = (activeSearchMatch != null &&
                    activeSearchMatch.start >= slice.startCharOffset &&
                    activeSearchMatch.start < slice.endCharOffset)
                ? (activeSearchMatch.start - slice.startCharOffset)
                : null;
            sliceHtml = HtmlSearchHighlightHelper.buildHighlightedHtml(
              html: sliceHtml,
              query: searchCtrl.query,
              activeLocalStart: activeLocal,
            );
          }

          if (hasTtsOverlap) {
            widget.ttsController.highlightKeyAssigned = false;
            final sliceCharLen =
                (slice.endCharOffset - slice.startCharOffset).clamp(0, double.maxFinite.toInt());
            final localStart = (highlightStart - slice.startCharOffset).clamp(0, sliceCharLen);
            final localEnd = (highlightEnd - slice.startCharOffset).clamp(localStart, sliceCharLen);
            sliceHtml = widget.ttsController.buildTtsHighlightedHtml(
              sliceHtml,
              overrideStart: localStart,
              overrideEnd: localEnd,
              chapterRawStart: highlightStart,
              chapterRawEnd: highlightEnd,
              highlightMode: highlightMode,
            );
            WidgetsBinding.instance.addPostFrameCallback((_) {
              widget.ttsController.maybeEnsureHighlightVisible();
            });
          }

          return _buildHtmlWidget(
            [sliceHtml],
            extensions: liveExtensions,
            horizontalMargin: horizontalMargin,
            themeConfig: themeConfig,
          );
        }

        final baseChunks = _getChapterChunks();
        final chunkOffsets = widget.chapterController.allChapterChunkOffsets.length > widget.chapterIndex
            ? widget.chapterController.allChapterChunkOffsets[widget.chapterIndex]
            : const <int>[0];

        int activeTtsChunkIndex = -1;
        if (hasTtsHighlight) {
          activeTtsChunkIndex = 0;
          for (var i = 0; i < chunkOffsets.length; i++) {
            final start = chunkOffsets[i];
            final nextStart =
                (i + 1 < chunkOffsets.length) ? chunkOffsets[i + 1] : double.maxFinite.toInt();
            if (highlightStart >= start && highlightStart < nextStart) {
              activeTtsChunkIndex = i;
              break;
            }
          }
        }

        // Single-chunk virtualized continuous mode: only rebuild matching chunk(s)
        if (widget.singleChunkIndex != null) {
          final targetIdx = widget.singleChunkIndex!;
          final chunkStartOffset =
              chunkOffsets.length > targetIdx ? chunkOffsets[targetIdx] : 0;
          final chunkEndOffset =
              (targetIdx + 1 < chunkOffsets.length)
                  ? chunkOffsets[targetIdx + 1]
                  : double.maxFinite.toInt();

          final hasTtsOverlap = hasTtsHighlight && targetIdx == activeTtsChunkIndex;
          final hasSearchOverlap = hasSearchMatches &&
              searchCtrl.hasMatchInRange(chunkStartOffset, chunkEndOffset);

          if (!hasTtsOverlap && !hasSearchOverlap) {
            return child!;
          }

          final rawChunk = widget.singleChunkHtml ??
              (targetIdx < baseChunks.length ? baseChunks[targetIdx] : widget.htmlContent);
          var chunkHtml = _formatChunk(
            rawChunk,
            targetIdx,
            hyphenation: themeConfig.hyphenation,
            paragraphIndent: themeConfig.paragraphIndent,
            usePublisherStyles: themeConfig.usePublisherStyles,
            paragraphSpacing: themeConfig.paragraphSpacing,
            textAlign: themeConfig.textAlign,
            fontSize: themeConfig.fontSize,
            lineHeight: themeConfig.lineHeight,
            fontFamily: themeConfig.fontFamily,
            annotations: chapterAnnotations,
          );

          if (hasSearchOverlap) {
            final holdsActiveMatch = activeSearchMatch != null &&
                activeSearchMatch.start >= chunkStartOffset &&
                activeSearchMatch.start < chunkEndOffset;
            if (holdsActiveMatch) {
              searchCtrl.activeKeyAssigned = false;
            }
            chunkHtml = HtmlSearchHighlightHelper.buildHighlightedHtml(
              html: chunkHtml,
              query: searchCtrl.query,
              activeLocalStart: holdsActiveMatch
                  ? (activeSearchMatch.start - chunkStartOffset)
                  : null,
            );
            if (holdsActiveMatch) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                searchCtrl.maybeEnsureActiveMatchVisible();
              });
            }
          }

          if (hasTtsOverlap) {
            widget.ttsController.highlightKeyAssigned = false;
            final localStart =
                (highlightStart - chunkStartOffset).clamp(0, double.maxFinite.toInt());
            final localEnd =
                (highlightEnd - chunkStartOffset).clamp(localStart, double.maxFinite.toInt());
            chunkHtml = widget.ttsController.buildTtsHighlightedHtml(
              chunkHtml,
              overrideStart: localStart,
              overrideEnd: localEnd,
              chapterRawStart: highlightStart,
              chapterRawEnd: highlightEnd,
              highlightMode: highlightMode,
            );
            WidgetsBinding.instance.addPostFrameCallback((_) {
              widget.ttsController.maybeEnsureHighlightVisible();
            });
          }

          return _buildHtmlWidget(
            [chunkHtml],
            chunkIndices: [targetIdx],
            extensions: liveExtensions,
            horizontalMargin: horizontalMargin,
            themeConfig: themeConfig,
          );
        }

        final combinedChunks = <String>[];
        var scheduleSearchScroll = false;
        var scheduleTtsScroll = false;
        for (var i = 0; i < baseChunks.length; i++) {
          final cStart = chunkOffsets.length > i ? chunkOffsets[i] : 0;
          final cEnd = (i + 1 < chunkOffsets.length)
              ? chunkOffsets[i + 1]
              : double.maxFinite.toInt();
          var formattedChunk = _formatChunk(
            baseChunks[i],
            i,
            hyphenation: themeConfig.hyphenation,
            paragraphIndent: themeConfig.paragraphIndent,
            usePublisherStyles: themeConfig.usePublisherStyles,
            paragraphSpacing: themeConfig.paragraphSpacing,
            textAlign: themeConfig.textAlign,
            fontSize: themeConfig.fontSize,
            lineHeight: themeConfig.lineHeight,
            fontFamily: themeConfig.fontFamily,
            annotations: chapterAnnotations,
          );
          if (hasSearchMatches && searchCtrl.hasMatchInRange(cStart, cEnd)) {
            final holdsActive = activeSearchMatch != null &&
                activeSearchMatch.start >= cStart &&
                activeSearchMatch.start < cEnd;
            if (holdsActive) {
              searchCtrl.activeKeyAssigned = false;
              scheduleSearchScroll = true;
            }
            formattedChunk = HtmlSearchHighlightHelper.buildHighlightedHtml(
              html: formattedChunk,
              query: searchCtrl.query,
              activeLocalStart: holdsActive ? (activeSearchMatch.start - cStart) : null,
            );
          }
          if (hasTtsHighlight && i == activeTtsChunkIndex) {
            widget.ttsController.highlightKeyAssigned = false;
            final localStart = (highlightStart - cStart).clamp(0, double.maxFinite.toInt());
            final localEnd = (highlightEnd - cStart).clamp(localStart, double.maxFinite.toInt());
            formattedChunk = widget.ttsController.buildTtsHighlightedHtml(
              formattedChunk,
              overrideStart: localStart,
              overrideEnd: localEnd,
              chapterRawStart: highlightStart,
              chapterRawEnd: highlightEnd,
              highlightMode: highlightMode,
            );
            scheduleTtsScroll = true;
          }
          combinedChunks.add(formattedChunk);
        }

        if (scheduleSearchScroll) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            searchCtrl!.maybeEnsureActiveMatchVisible();
          });
        } else if (scheduleTtsScroll) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            widget.ttsController.maybeEnsureHighlightVisible();
          });
        }
        return _buildHtmlWidget(
          combinedChunks,
          extensions: liveExtensions,
          horizontalMargin: horizontalMargin,
          themeConfig: themeConfig,
        );
      },
    );
  }
}


