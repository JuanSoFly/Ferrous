import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:image/image.dart' as img;
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/utils/dom_text_utils.dart';
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/core/utils/reader_typography_metrics.dart';
import 'package:ferrous/features/reader/annotation_highlight_helper.dart';
import 'package:ferrous/features/reader/hyphenation_helper.dart';
import 'package:ferrous/core/utils/xml_html_normalizer.dart';
import 'package:ferrous/core/utils/css_rule_resolver.dart';
import 'package:ferrous/core/utils/paged_layout_contract.dart';
import 'package:ferrous/core/utils/table_dom_normalizer.dart';
import 'package:ferrous/core/utils/table_layout_model.dart';

/// Represents a single screen-fitted slice of an EPUB/MOBI chapter.
class PageSlice {
  final String html;
  final int startCharOffset;
  final int endCharOffset;
  final int pageIndex;
  final double? estimatedHeight;

  const PageSlice({
    required this.html,
    required this.startCharOffset,
    required this.endCharOffset,
    required this.pageIndex,
    this.estimatedHeight,
  });

  @override
  String toString() =>
      'PageSlice(pageIndex: $pageIndex, range: [$startCharOffset..$endCharOffset], htmlLen: ${html.length}, estH: $estimatedHeight)';
}

class SafeScreenPaginator {
  // Bounded LRU cache of paginated slices
  static final Map<String, List<PageSlice>> _cache = {};

  static const Set<String> _blockTags = {
    'p', 'div', 'section', 'article', 'main', 'aside', 'header', 'footer',
    'blockquote', 'figure', 'figcaption', 'pre', 'ul', 'ol', 'li', 'dl',
    'dt', 'dd', 'table', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr',
    // Treat standalone media/replaced elements as block-level for pagination measurement
    'img', 'svg', 'image', 'video', 'canvas',
  };

  static bool _isBlockNode(dom.Node node) {
    if (node is! dom.Element) return false;
    final tag = node.localName?.toLowerCase() ?? '';
    if (_blockTags.contains(tag)) return true;
    return node.querySelector(_blockTags.join(',')) != null;
  }

  static bool _hasMeaningfulNonTextContent(dom.Element el) {
    if (el.attributes.containsKey('id') || el.attributes.containsKey('name')) {
      return true;
    }
    return el.querySelector('img, svg, image, br, hr, [id], [name]') != null;
  }

  static void clearCache() {
    _cache.clear();
  }

  static void invalidateBook(String bookId) {
    _cache.removeWhere((key, _) => key.startsWith('$bookId:'));
  }

  static void invalidateFont(String? fontFamily, int fontWeight) {
    final familyToken =
        (fontFamily == null || fontFamily.isEmpty) ? 'default' : fontFamily;
    final weightVal = ReaderFontHelper.weightFromInt(fontWeight).value;
    _cache.removeWhere((key, _) =>
        key.contains(':$familyToken:') && key.contains(':$weightVal:'));
  }

  /// Fast binary header probe to extract image dimensions in <1 microsecond without decoding full bitmap.
  static Size? _probeImageDimensions(Uint8List bytes) {
    if (bytes.length < 10) return null;

    // 1. PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) {
      final width = (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
      final height = (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
      if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
    }

    // 2. GIF: 'GIF87a' or 'GIF89a'
    if (bytes.length >= 10 &&
        bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
      final width = bytes[6] | (bytes[7] << 8);
      final height = bytes[8] | (bytes[9] << 8);
      if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
    }

    // 3. JPEG: FF D8
    if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      int offset = 2;
      while (offset + 4 < bytes.length) {
        if (bytes[offset] != 0xFF) {
          offset++;
          continue;
        }
        final marker = bytes[offset + 1];
        if ((marker >= 0xC0 && marker <= 0xC3) ||
            (marker >= 0xC5 && marker <= 0xC7) ||
            (marker >= 0xC9 && marker <= 0xCB) ||
            (marker >= 0xCD && marker <= 0xCF)) {
          if (offset + 9 < bytes.length) {
            final height = (bytes[offset + 5] << 8) | bytes[offset + 6];
            final width = (bytes[offset + 7] << 8) | bytes[offset + 8];
            if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
          }
          break;
        }
        if (marker == 0xDA || marker == 0xD9) break; // SOS or EOI
        if (offset + 3 >= bytes.length) break;
        final length = (bytes[offset + 2] << 8) | bytes[offset + 3];
        if (length <= 0) break;
        offset += 2 + length;
      }
    }

    // 4. WebP: 'RIFF' .... 'WEBP'
    if (bytes.length >= 30 &&
        bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
        bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50) {
      if (bytes[12] == 0x56 && bytes[13] == 0x50 && bytes[14] == 0x38 && bytes[15] == 0x20) {
        if (bytes.length >= 30) {
          final width = (bytes[26] | (bytes[27] << 8)) & 0x3fff;
          final height = (bytes[28] | (bytes[29] << 8)) & 0x3fff;
          if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
        }
      }
      if (bytes[12] == 0x56 && bytes[13] == 0x50 && bytes[14] == 0x38 && bytes[15] == 0x4C) {
        if (bytes.length >= 25 && bytes[20] == 0x2F) {
          final b1 = bytes[21];
          final b2 = bytes[22];
          final b3 = bytes[23];
          final b4 = bytes[24];
          final width = 1 + (((b2 & 0x3F) << 8) | b1);
          final height = 1 + ((((b4 & 0xF) << 10) | (b3 << 2) | ((b2 & 0xC0) >> 6)));
          if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
        }
      }
      if (bytes[12] == 0x56 && bytes[13] == 0x50 && bytes[14] == 0x38 && bytes[15] == 0x58) {
        if (bytes.length >= 30) {
          final width = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
          final height = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
          if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
        }
      }
    }

    return null;
  }

  /// Paginates a chapter into screen-fitted slices with accurate typography and DOM preservation
  static List<PageSlice> paginateChapter({
    required String bookId,
    required int chapterIndex,
    required String chapterHtml,
    required String chapterPlainText,
    required double availableWidth,
    required double availableHeight,
    required double fontSize,
    required double lineHeight,
    required double paragraphSpacing,
    required String? fontFamily,
    required bool paragraphIndent,
    required bool hyphenation,
    required List<Annotation> annotations,
    TextAlign textAlign = TextAlign.justify,
    FontWeight fontWeight = FontWeight.normal,
    double wordSpacing = 0.0,
    TextScaler textScaler = TextScaler.noScaling,
    String languageCode = 'en',
    Map<String, ResolvedCssRule> cssRules = const {},
  }) {
    if (availableWidth <= 0 || availableHeight <= 0) {
      return [
        PageSlice(
          html: chapterHtml,
          startCharOffset: 0,
          endCharOffset: chapterPlainText.length,
          pageIndex: 0,
        ),
      ];
    }

    final annotationSig = annotations.isEmpty
        ? '0'
        : annotations.map((a) => '${a.id}:${a.color}').join(',');

    final primaryLang = languageCode.trim().toLowerCase().split(RegExp(r'[-_]')).first;
    final textScale = textScaler.scale(10.0) / 10.0;
    final cssSig = cssRules.isNotEmpty ? cssRules.length : 0;
    final cacheKey =
        '$bookId:$chapterIndex:${availableWidth.toStringAsFixed(1)}x${availableHeight.toStringAsFixed(1)}:'
        '${fontSize.toStringAsFixed(1)}:${lineHeight.toStringAsFixed(2)}:'
        '${paragraphSpacing.toStringAsFixed(1)}:${fontFamily ?? "default"}:'
        '${textAlign.name}:${fontWeight.value}:${wordSpacing.toStringAsFixed(2)}:'
        '$paragraphIndent:$hyphenation:$primaryLang:${textScale.toStringAsFixed(2)}:$cssSig:$annotationSig';

    final cached = _cache[cacheKey];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    // Step 1: Pre-process chapter HTML with annotation highlights BEFORE pagination
    final processedHtml = annotations.isNotEmpty
        ? AnnotationHighlightHelper.applyHighlights(chapterHtml, annotations)
        : chapterHtml;

    final normalizedHtml = XmlHtmlNormalizer.normalizeXmlSelfClosingTags(processedHtml);
    final document = html_parser.parse(normalizedHtml);
    final body = document.body;
    if (body == null) {
      final fallback = [
        PageSlice(
          html: chapterHtml,
          startCharOffset: 0,
          endCharOffset: chapterPlainText.length,
          pageIndex: 0,
        ),
      ];
      _cache[cacheKey] = fallback;
      return fallback;
    }

    // Stamp narrative prose markers if missing to guarantee layout parity with EpubContentViewer
    if (body.querySelector('.ferrous-prose') == null) {
      stampProseMarkers(body, cssRules);
    }

    final headHtml =
        document.head?.outerHtml ?? '<head><meta charset="utf-8"></head>';
    final bodyAttrs = _serializeAttributes(body, stripId: false);

    // Resolve TextStyle matching EpubContentViewer exactly (letterSpacing = wordSpacing)
    TextStyle resolveTextStyle({
      required String? fontFamily,
      required double fontSize,
      required double lineHeight,
      required FontWeight fontWeight,
      required double wordSpacing,
    }) {
      final resolved = ReaderFontHelper.resolveFont(
        fontFamily ?? '',
        fontWeight.value,
      );
      return TextStyle(
        fontSize: fontSize,
        height: lineHeight,
        fontFamily: resolved.fontFamily,
        fontFamilyFallback: resolved.fontFamilyFallback,
        fontWeight: resolved.fontWeight,
        letterSpacing: wordSpacing,
        wordSpacing: null,
        locale: Locale(primaryLang),
      );
    }

    final baseStyle = resolveTextStyle(
      fontFamily: fontFamily,
      fontSize: fontSize,
      lineHeight: lineHeight,
      fontWeight: fontWeight,
      wordSpacing: wordSpacing,
    );

    // Intrinsic font line height: probe with TextPainter to match Skia/flutter_html actual line box height
    final textPainterProbe = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      locale: Locale(primaryLang),
      text: TextSpan(text: 'M', style: baseStyle),
    );
    textPainterProbe.layout();
    final intrinsicLineHeight = textPainterProbe.preferredLineHeight;
    final singleLineHeight = math.max(fontSize * lineHeight, intrinsicLineHeight);

    // Exact page budget with a tight fixed subpixel epsilon (Layer 2 PageOverflowGuard handles any rare edge case)
    const double subpixelSafetyEpsilon = 16.0;
    final double maxPageHeight = math.max(
      singleLineHeight,
      availableHeight - subpixelSafetyEpsilon,
    );

    final indentWidth = ReaderTypographyMetrics.computeIndentWidth(fontSize);
    final indentPlaceholder = PlaceholderDimensions(
      size: Size(indentWidth, 1.0),
      alignment: PlaceholderAlignment.middle,
    );

    double measureBlockHeight(
      dom.Element element, {
      required TextStyle blockStyle,
      required TextAlign blockTextAlign,
      required bool applyIndent,
      required bool isPre,
      required double layoutWidth,
      double extraTopPadding = 0.0,
      double extraBottomPadding = 0.0,
    }) {
      final cloned = element.clone(true);
      normalizeBlockTextNodes(cloned, isPre: isPre);
      final spanResult = _buildBlockInlineSpans(
        cloned,
        baseStyle: blockStyle,
        fontFamily: fontFamily,
        baseFontWeight: fontWeight,
        isPre: isPre,
        applyIndent: applyIndent,
        indentWidth: indentWidth,
        hyphenation: hyphenation,
        cssRules: cssRules,
      );
      if (spanResult.spans.isEmpty ||
          element.text.replaceAll('\u00A0', '').trim().isEmpty) {
        final brCount = element.querySelectorAll('br').length;
        final lines = math.max(1, brCount > 0 ? (brCount + 1) : 1);
        final lineH = (blockStyle.fontSize ?? fontSize) * (blockStyle.height ?? lineHeight);
        return (lines * lineH) + extraTopPadding + extraBottomPadding;
      }

      final tp = TextPainter(
        textDirection: TextDirection.ltr,
        textAlign: blockTextAlign,
        textScaler: TextScaler.noScaling,
        locale: Locale(primaryLang),
        text: TextSpan(style: blockStyle, children: spanResult.spans),
      );
      if (spanResult.hasLeadingIndentSpan) {
        tp.setPlaceholderDimensions([indentPlaceholder]);
      } else {
        tp.setPlaceholderDimensions(const []);
      }
      final effectiveMaxWidth = (layoutWidth.isFinite && layoutWidth > 0)
          ? layoutWidth
          : availableWidth;
      tp.layout(maxWidth: effectiveMaxWidth);
      return tp.height + extraTopPadding + extraBottomPadding;
    }

    final pages = <PageSlice>[];
    final pageHeights = <double>[];
    final currentBuffer = StringBuffer();
    final openAncestors = <dom.Element>[];
    double currentContentBottom = 0.0;
    double pendingBottomMargin = 0.0;
    int runningCharOffset = 0;
    int pageStartCharOffset = 0;

    bool hasSubstantiveContent(dom.Element container) {
      if (container.text.trim().isNotEmpty) return true;
      return container.querySelector('img, svg, image, canvas, video, hr, table') != null;
    }

    void flushPage({bool isEndOfChapter = false}) {
      if (currentContentBottom == 0 &&
          runningCharOffset == pageStartCharOffset &&
          currentBuffer.isEmpty) {
        return;
      }

      final closeBuffer = StringBuffer();
      for (final el in openAncestors.reversed) {
        closeBuffer.write('</${el.localName ?? 'div'}>');
      }

      final wellFormedFragmentHtml = '${currentBuffer.toString()}$closeBuffer';
      final testContainer = dom.Element.html('<div>$wellFormedFragmentHtml</div>');

      if (!hasSubstantiveContent(testContainer)) {
        if (!isEndOfChapter) {
          // Mid-chapter: keep reopened ancestor wrappers and leading anchors in currentBuffer,
          // but zero out height so the incoming block gets the full page height budget.
          currentContentBottom = 0.0;
          pendingBottomMargin = 0.0;
          return;
        }

        // End-of-chapter: splice into pages.last if there is an anchor target to preserve,
        // and always advance pages.last.endCharOffset to cover trailing non-substantive text/closers.
        if (pages.isNotEmpty) {
          final lastSlice = pages.last;
          final hasAnchor = testContainer.querySelector('[id], [name]') != null;
          if (hasAnchor || runningCharOffset > lastSlice.endCharOffset) {
            final updatedHtml = hasAnchor
                ? lastSlice.html.replaceFirst(
                    '</body>',
                    '$wellFormedFragmentHtml</body>',
                  )
                : lastSlice.html;
            pages[pages.length - 1] = PageSlice(
              html: updatedHtml,
              startCharOffset: lastSlice.startCharOffset,
              endCharOffset: math.max(lastSlice.endCharOffset, runningCharOffset),
              pageIndex: lastSlice.pageIndex,
              estimatedHeight: lastSlice.estimatedHeight,
            );
          }
        }
        currentBuffer.clear();
        currentContentBottom = 0.0;
        pendingBottomMargin = 0.0;
        pageStartCharOffset = runningCharOffset;
        return;
      }

      _stampLastBlockMarginZero(testContainer);

      final cleanFragment = testContainer.innerHtml
          .trim()
          .replaceAllMapped(
            RegExp(
              r'(</(?:p|div|h[1-6]|blockquote|li|ul|ol|table|tr|td|th)>)\s+(<(?:p|div|h[1-6]|blockquote|li|ul|ol|table|tr|td|th))',
              caseSensitive: false,
            ),
            (m) => '${m[1]}${m[2]}',
          );

      final sliceHtml =
          '<!DOCTYPE html><html>$headHtml<body$bodyAttrs>$cleanFragment</body></html>';
      pageHeights.add(currentContentBottom);
      pages.add(
        PageSlice(
          html: sliceHtml,
          startCharOffset: pageStartCharOffset,
          endCharOffset: runningCharOffset,
          pageIndex: pages.length,
          estimatedHeight: currentContentBottom,
        ),
      );
      currentBuffer.clear();
      currentContentBottom = 0.0;
      pendingBottomMargin = 0.0;
      pageStartCharOffset = runningCharOffset;

      // Re-open active ancestors for next page slice using merged attributes (never duplicate style="")
      for (final el in openAncestors) {
        final tag = el.localName ?? 'div';
        final mergedAttrs = _mergeElementAttrs(
          el,
          stripId: true,
          extraStyle:
              'margin-top: 0px !important; padding-top: 0px !important; margin-bottom: 0px !important; padding-bottom: 0px !important;',
        );
        currentBuffer.write('<$tag$mergedAttrs>');
      }
    }

    late final void Function(List<dom.Node>) processNodes;

    void processBlockElement(
      dom.Element node, {
      bool isAnonymous = false,
      int? rawTextLenOverride,
    }) {
      // Intercept explicit MOBI / EPUB pagebreaks
      if (node.classes.contains('ferrous-pagebreak') ||
          node.attributes['data-pagebreak'] == 'true') {
        runningCharOffset += rawTextLenOverride ?? DomTextUtils.extractPlainText(node).length;
        flushPage();
        return;
      }

      final tag = node.localName?.toLowerCase() ?? '';

      // Row-aware table measurement and rowspan-safe pagination
      if (!isAnonymous && tag == 'table') {
        final totalTableTextLen =
            rawTextLenOverride ?? DomTextUtils.extractPlainText(node).length;

        dom.Element normalizedTable = node;
        if (!node.attributes.containsKey(TableDomNormalizer.roleAttribute)) {
          final tempWrapper = dom.Element.tag('div');
          final tempClone = node.clone(true);
          tempWrapper.append(tempClone);
          TableDomNormalizer.normalize(tempWrapper, cssRules);
          normalizedTable = tempWrapper.querySelector('table') ?? tempClone;
        }

        final ir = TableIrBuilder.fromElement(normalizedTable);
        if (ir.isEmpty) {
          runningCharOffset += totalTableTextLen;
          return;
        }

        final tableFontSize = (fontSize * 0.88).clamp(11.0, fontSize);
        final tableBold =
            ReaderFontHelper.resolveBoldFont(fontFamily ?? '', fontWeight.value);
        final tableBodyStyle = baseStyle.copyWith(
          fontSize: tableFontSize,
          height: 1.32,
        );
        final tableHeaderStyle = baseStyle.copyWith(
          fontSize: tableFontSize,
          height: 1.32,
          fontFamily: tableBold.fontFamily,
          fontFamilyFallback: tableBold.fontFamilyFallback,
          fontWeight: tableBold.fontWeight,
        );
        final cellPadH = ir.isLayout ? 6.0 : 10.0;
        final cellPadV = ir.isLayout ? 4.0 : 7.0;
        final tableMargin = ir.isLayout ? 6.0 : (ir.isCallout ? 10.0 : 12.0);
        // Full top+bottom outer margin (24.0 for data tables) plus live chrome:
        // Tier 3 uses HtmlTableViewer header (~36.0) replacing separate caption height;
        // Tier 2 adds subtle expand row (~28.0) when shown without caption.
        final probeMetrics = TableColumnSizer.compute(
          ir: ir,
          availableWidth: availableWidth,
          bodyStyle: tableBodyStyle,
          headerStyle: tableHeaderStyle,
          cellHorizontalPadding: cellPadH,
          cellVerticalPadding: cellPadV,
          borderWidth: 0.75,
          includeCardChrome: false,
        );
        final hasCaption = ir.captionText.isNotEmpty;
        final bool tier2ShowsExpandRow = ir.isData &&
            !probeMetrics.isScrollable &&
            !hasCaption &&
            (ir.rowCount >= 4 || ir.columnCount >= 3);
        final double liveChromeHeight = !ir.isData
            ? tableMargin * 2.0
            : (probeMetrics.isScrollable
                ? (tableMargin * 2.0 + 36.0)
                : (tableMargin * 2.0 + (tier2ShowsExpandRow ? 28.0 : 0.0)));
        final double effectiveWholeTableHeight = probeMetrics.totalTableHeight -
            ((ir.isData && probeMetrics.isScrollable)
                ? probeMetrics.captionHeight
                : 0.0) +
            liveChromeHeight;
        final tableMetrics = probeMetrics;

        double tableGap = currentContentBottom == 0.0
            ? 0.0
            : math.max(pendingBottomMargin, tableMargin);

        // 1. Whole table fits on current page
        if (currentContentBottom + tableGap + effectiveWholeTableHeight <=
            maxPageHeight) {
          currentBuffer.write(normalizedTable.outerHtml);
          currentContentBottom += tableGap + effectiveWholeTableHeight;
          pendingBottomMargin = tableMargin;
          runningCharOffset += totalTableTextLen;
          return;
        }

        // 2. Whole table fits on a fresh full page
        if (effectiveWholeTableHeight <= maxPageHeight) {
          if (currentContentBottom > 0.0) {
            flushPage();
            tableGap = 0.0;
          }
          currentBuffer.write(normalizedTable.outerHtml);
          currentContentBottom += effectiveWholeTableHeight;
          pendingBottomMargin = tableMargin;
          runningCharOffset += totalTableTextLen;
          return;
        }

        final theadRows = ir.rows
            .where((r) => r.section == TableSectionKind.thead)
            .toList();
        final tbodyRows = ir.rows
            .where((r) => r.section == TableSectionKind.tbody)
            .toList();
        final tfootRows = ir.rows
            .where((r) => r.section == TableSectionKind.tfoot)
            .toList();

        // 3. Layout/callout or single-row tables cannot be split across rows
        if (!ir.isData || tbodyRows.length <= 1) {
          if (currentContentBottom > 0.0) {
            flushPage();
          }
          final tallClone = normalizedTable.clone(true);
          tallClone.attributes[TableDomNormalizer.tallTableAttribute] = 'true';
          currentBuffer.write(tallClone.outerHtml);
          currentContentBottom +=
              math.min(effectiveWholeTableHeight, maxPageHeight);
          pendingBottomMargin = tableMargin;
          runningCharOffset += totalTableTextLen;
          if (effectiveWholeTableHeight >= maxPageHeight * 0.6) {
            flushPage();
          }
          return;
        }

        // 4. Split multi-row data table into atomic rowspan-safe row clusters
        final clusters = <List<TableIrRow>>[];
        var rowIdx = 0;
        while (rowIdx < tbodyRows.length) {
          var clusterEnd = rowIdx;
          var cursor = rowIdx;
          while (cursor <= clusterEnd) {
            for (final cell in tbodyRows[cursor].cells) {
              final int targetEnd = math.min<int>(
                tbodyRows.length - 1,
                cursor + math.max<int>(0, cell.rowSpan - 1),
              );
              if (targetEnd > clusterEnd) {
                clusterEnd = targetEnd;
              }
            }
            cursor++;
          }
          clusters.add(tbodyRows.sublist(rowIdx, clusterEnd + 1));
          rowIdx = clusterEnd + 1;
        }

        // Record exact starting plain-text offset of every direct <tr> using
        // the exact same traversal order as DomTextUtils._walkNode so
        // inter-<tr> whitespace nodes never cause fragment offset drift.
        final rowStartOffsets = <dom.Element, int>{};
        var walkOffset = 0;
        void recordRowOffsets(dom.Node n) {
          if (n is dom.Text) {
            var data = n.data;
            if (data.contains('\u00AD')) {
              data = data.replaceAll('\u00AD', '');
            }
            if (data.contains('&shy;')) {
              data = data.replaceAll('&shy;', '');
            }
            walkOffset += data.length;
            return;
          }
          if (n is dom.Element) {
            final t = n.localName?.toLowerCase();
            if (t == 'script' || t == 'style' || t == 'noscript') return;
            if (n.attributes[TableDomNormalizer.repeatedAttribute] == 'true') {
              return;
            }
            if (t == 'tr') {
              rowStartOffsets.putIfAbsent(n, () => walkOffset);
            }
            if (t == 'br') {
              walkOffset += 1;
              return;
            }
            for (final c in n.nodes) {
              recordRowOffsets(c);
            }
            if (DomTextUtils.isBlockTag(t)) {
              walkOffset += 1;
            }
          } else {
            for (final c in n.nodes) {
              recordRowOffsets(c);
            }
          }
        }
        recordRowOffsets(normalizedTable);

        final bw = tableMetrics.borderWidth;
        final colgroupEls = normalizedTable.children
            .where((c) => {
                  'colgroup',
                  'col',
                }.contains(c.localName?.toLowerCase()))
            .toList();
        final captionEl = ir.captionElement;
        final clusterHeights = clusters
            .map(
              (c) => c.fold<double>(
                0.0,
                (sum, r) => sum + tableMetrics.rowHeights[r.rowIndex] + bw,
              ),
            )
            .toList();
        final theadHeight = theadRows.fold<double>(
          0.0,
          (sum, r) => sum + tableMetrics.rowHeights[r.rowIndex] + bw,
        );
        final tfootHeight = tfootRows.fold<double>(
          0.0,
          (sum, r) => sum + tableMetrics.rowHeights[r.rowIndex] + bw,
        );
        final baseChrome = liveChromeHeight + bw;

        dom.Element buildFragmentTable({
          required bool isFirstFragment,
          required bool isLastFragment,
          required bool isTallAtomic,
          required List<TableIrRow> fragmentBodyRows,
          required bool includeTfoot,
        }) {
          final frag = dom.Element.tag('table');
          normalizedTable.attributes.forEach((key, value) {
            final k = key.toString();
            if (!isFirstFragment && k == 'id') return;
            frag.attributes[k] = value;
          });
          if (isTallAtomic) {
            frag.attributes[TableDomNormalizer.tallTableAttribute] = 'true';
          }
          for (final cg in colgroupEls) {
            frag.append(cg.clone(true));
          }
          if (isFirstFragment && captionEl != null) {
            frag.append(captionEl.clone(true));
          }
          if (theadRows.isNotEmpty) {
            final thead = dom.Element.tag('thead');
            if (!isFirstFragment) {
              thead.attributes[TableDomNormalizer.repeatedAttribute] = 'true';
            }
            for (final r in theadRows) {
              thead.append(r.element.clone(true));
            }
            frag.append(thead);
          }
          if (fragmentBodyRows.isNotEmpty) {
            final tbody = dom.Element.tag('tbody');
            for (final r in fragmentBodyRows) {
              tbody.append(r.element.clone(true));
            }
            frag.append(tbody);
          }
          if (includeTfoot && tfootRows.isNotEmpty) {
            final tfoot = dom.Element.tag('tfoot');
            for (final r in tfootRows) {
              tfoot.append(r.element.clone(true));
            }
            frag.append(tfoot);
          }
          return frag;
        }

        var emittedChars = 0;
        var emittedTfoot = false;
        var fragmentIndex = 0;
        var clusterCursor = 0;

        while (clusterCursor < clusters.length) {
          final isFirstFrag = fragmentIndex == 0;
          final fragGap = currentContentBottom == 0.0
              ? 0.0
              : math.max(pendingBottomMargin, tableMargin);
          final captionBudget =
              (isFirstFrag && !tableMetrics.isScrollable)
                  ? tableMetrics.captionHeight
                  : 0.0;
          final fixedHeaderH = baseChrome + theadHeight + captionBudget;
          final availH = maxPageHeight - (currentContentBottom + fragGap);

          // If not even header + next cluster fits on remaining page space, flush first.
          if (currentContentBottom > 0.0 &&
              fixedHeaderH + clusterHeights[clusterCursor] > availH) {
            flushPage();
            continue;
          }

          final fragRows = <TableIrRow>[];
          var fragHeight = fixedHeaderH;
          var isTallAtomic = false;

          while (clusterCursor < clusters.length) {
            final nextH = clusterHeights[clusterCursor];
            if (fragRows.isNotEmpty && fragHeight + nextH > availH) {
              break;
            }
            fragRows.addAll(clusters[clusterCursor]);
            fragHeight += nextH;
            clusterCursor++;

            if (fragRows.length == clusters[clusterCursor - 1].length &&
                fragHeight > maxPageHeight) {
              isTallAtomic = true;
              break;
            }
          }

          final isLastCluster = clusterCursor >= clusters.length;
          var includeTfoot = false;
          if (isLastCluster && tfootRows.isNotEmpty) {
            if (fragHeight + tfootHeight <= availH || fragRows.isEmpty) {
              includeTfoot = true;
              emittedTfoot = true;
              fragHeight += tfootHeight;
            }
          }

          final isVeryFinal =
              isLastCluster && (tfootRows.isEmpty || includeTfoot);
          final fragEl = buildFragmentTable(
            isFirstFragment: isFirstFrag,
            isLastFragment: isVeryFinal,
            isTallAtomic: isTallAtomic,
            fragmentBodyRows: fragRows,
            includeTfoot: includeTfoot,
          );

          final int charDelta;
          if (isVeryFinal) {
            charDelta = math.max(0, totalTableTextLen - emittedChars);
          } else {
            final nextBoundaryRow = clusterCursor < clusters.length
                ? clusters[clusterCursor].first.element
                : (tfootRows.isNotEmpty ? tfootRows.first.element : null);
            final boundaryOffset = nextBoundaryRow != null
                ? (rowStartOffsets[nextBoundaryRow] ?? totalTableTextLen)
                : totalTableTextLen;
            final rawDelta = boundaryOffset - emittedChars;
            charDelta = rawDelta.clamp(0, math.max(0, totalTableTextLen - emittedChars));
          }

          currentBuffer.write(fragEl.outerHtml);
          currentContentBottom += fragGap + math.min(fragHeight, maxPageHeight);
          pendingBottomMargin = tableMargin;
          runningCharOffset += charDelta;
          emittedChars += charDelta;
          fragmentIndex++;

          if (!isVeryFinal) {
            flushPage();
          }
        }

        // Explicitly emit pending tfoot even if it contains only empty/image cells.
        if (tfootRows.isNotEmpty && !emittedTfoot) {
          if (currentContentBottom > 0.0) {
            flushPage();
          }
          final tfootFrag = buildFragmentTable(
            isFirstFragment: false,
            isLastFragment: true,
            isTallAtomic: false,
            fragmentBodyRows: const [],
            includeTfoot: true,
          );
          currentBuffer.write(tfootFrag.outerHtml);
          currentContentBottom += math.min(
            baseChrome + theadHeight + tfootHeight,
            maxPageHeight,
          );
          pendingBottomMargin = tableMargin;
        }
        if (emittedChars < totalTableTextLen) {
          runningCharOffset += totalTableTextLen - emittedChars;
        }
        return;
      }

      // Structural container elements with block children
      final hasBlockChildren = !isAnonymous &&
          tag != 'table' &&
          tag != 'p' &&
          node.children.any((c) => _blockTags.contains(c.localName?.toLowerCase()));

      if (hasBlockChildren) {
        final id = (node.attributes['id'] ?? '').trim();
        if (id.isNotEmpty) {
          final escapedId = const HtmlEscape(HtmlEscapeMode.attribute).convert(id);
          currentBuffer.write('<span id="$escapedId"></span>');
        }

        final isPageContainer = tag == 'article' || tag == 'section' || tag == 'main';
        final containerBox = !isPageContainer
            ? CssRuleResolver.resolveVerticalBox(node, cssRules, baseFontSize: fontSize)
            : (
                marginTop: 0.0,
                marginBottom: 0.0,
                paddingTop: 0.0,
                paddingBottom: 0.0,
                borderTop: 0.0,
                borderBottom: 0.0,
                explicitHeight: null,
                hasExplicitTop: false,
                hasExplicitBottom: false,
              );

        final containerTopChrome = containerBox.paddingTop + containerBox.borderTop;
        if (containerTopChrome > 0) {
          currentContentBottom += containerTopChrome;
        }
        if (currentContentBottom > 0 && containerBox.marginTop > 0) {
          pendingBottomMargin = math.max(pendingBottomMargin, containerBox.marginTop);
        }

        if (isPageContainer) {
          final mergedAttrs = _mergeElementAttrs(
            node,
            stripId: false,
            extraStyle: 'margin: 0px !important; padding: 0px !important;',
          );
          currentBuffer.write('<$tag$mergedAttrs>');
        } else {
          final containerAttrs = _serializeAttributes(node, stripId: false);
          currentBuffer.write('<$tag$containerAttrs>');
        }
        openAncestors.add(node);

        processNodes(node.nodes);

        if (openAncestors.isNotEmpty && openAncestors.last == node) {
          openAncestors.removeLast();
          currentBuffer.write('</$tag>');
          final containerBottomChrome = containerBox.paddingBottom + containerBox.borderBottom;
          if (containerBottomChrome > 0) {
            currentContentBottom += containerBottomChrome;
          }
          if (containerBox.marginBottom > 0) {
            pendingBottomMargin = math.max(pendingBottomMargin, containerBox.marginBottom);
          }
        }
        if (DomTextUtils.isBlockTag(tag)) {
          runningCharOffset += 1;
        }
        return;
      }

      final isHeading = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(tag);
      final hasImage = tag == 'img' ||
          tag == 'svg' ||
          tag == 'image' ||
          node.querySelector('img, svg, image') != null;

      // Measure plain-text length from the pre-processed DOM node so space-collapsing
      // inside HyphenationHelper.processElement cannot drift slice offsets behind chapterPlainText.
      final textLen = rawTextLenOverride ?? DomTextUtils.extractPlainText(node).length;

      final dom.Element targetElement;
      if (!hasImage && !isHeading) {
        final cloned = node.clone(true);
        HyphenationHelper.processElement(
          cloned,
          applyHyphenation: hyphenation && tag != 'pre',
          applyIndent: !isAnonymous && paragraphIndent && tag != 'pre',
          languageCode: primaryLang,
          cssRules: cssRules,
        );
        targetElement = cloned;
      } else {
        targetElement = node;
      }

      final nodeText = _extractMeasurementText(targetElement, isPre: tag == 'pre');

      // Always evaluate inline style="..." + CSS rules even when cssRules is empty (TXT & Publisher Styles OFF)
      double lateralInsets = CssRuleResolver.resolveLateralInsets(
        targetElement,
        cssRules,
        fontSize,
        availableWidth,
        ancestors: openAncestors,
      );
      void addDefaultBlockquoteMargins(dom.Element el) {
        final rule = CssRuleResolver.resolveRule(el, cssRules, baseFontSize: fontSize);
        final hasLeft = rule != null &&
            (rule.marginLeft != null || rule.marginLeftEm != null || rule.isMarginLeftPercentage);
        final hasRight = rule != null &&
            (rule.marginRight != null || rule.marginRightEm != null || rule.isMarginRightPercentage);
        if (!hasLeft) lateralInsets += PagedHtmlStyleContract.blockquoteSingleSideInset;
        if (!hasRight) lateralInsets += PagedHtmlStyleContract.blockquoteSingleSideInset;
      }
      if (tag == 'blockquote') {
        addDefaultBlockquoteMargins(targetElement);
      }
      for (final anc in openAncestors) {
        if (anc.localName?.toLowerCase() == 'blockquote') {
          addDefaultBlockquoteMargins(anc);
        }
      }
      final isInsideList = openAncestors.any((a) => a.localName == 'ul' || a.localName == 'ol') || tag == 'li';
      final listIndent = isInsideList ? PagedHtmlStyleContract.listLeftPadding : 0.0;
      final effectiveBlockWidth = math.max(100.0, availableWidth - lateralInsets - listIndent);

      final verticalBox = CssRuleResolver.resolveVerticalBox(
        targetElement,
        cssRules,
        baseFontSize: fontSize,
      );

      // Empty CSS-height spacers (like TXT <div style='height: 12px;'></div>) with no child nodes
      // are collapsed to 0px by flutter_html, so skip them to maintain 1:1 height parity.
      if (!hasImage &&
          tag == 'div' &&
          node.children.isEmpty &&
          nodeText.trim().isEmpty &&
          verticalBox.explicitHeight != null) {
        runningCharOffset += textLen;
        return;
      }

      final isProse = targetElement.classes.contains('ferrous-prose');
      final isTopZeroTag = const {'div', 'p', 'blockquote', 'section', 'article'}.contains(tag);
      final effectiveTopMargin = (isAnonymous || isProse || isTopZeroTag)
          ? 0.0
          : verticalBox.marginTop;
      final effectiveBottomMargin = isAnonymous
          ? 0.0
          : (isProse
              ? paragraphSpacing
              : (tag == 'li'
                  ? PagedHtmlStyleContract.listItemBottomMargin
                  : (verticalBox.hasExplicitBottom
                      ? verticalBox.marginBottom
                      : ((tag == 'p' || tag == 'pre' || tag == 'ul' || tag == 'ol' || tag == 'blockquote' || isHeading)
                          ? paragraphSpacing
                          : 0.0))));

      double effectiveFontScale = 1.0;
      FontStyle? inheritedFontStyle;
      FontWeight? inheritedFontWeight;
      String? inheritedTextAlign;

      for (final ancestor in openAncestors) {
        final ancRule = CssRuleResolver.resolveRule(ancestor, cssRules, baseFontSize: fontSize);
        if (ancRule != null) {
          if (ancRule.fontSizeScale != null) {
            effectiveFontScale *= ancRule.fontSizeScale!;
          }
          if (ancRule.fontStyle != null) {
            inheritedFontStyle = ancRule.fontStyle;
          }
          if (ancRule.fontWeight != null) {
            inheritedFontWeight = ancRule.fontWeight;
          }
          if (ancRule.textAlign != null && ancRule.textAlign!.isNotEmpty) {
            inheritedTextAlign = ancRule.textAlign;
          }
        }
      }

      final resolvedRule = CssRuleResolver.resolveRule(targetElement, cssRules, baseFontSize: fontSize);
      if (resolvedRule?.fontSizeScale != null) {
        effectiveFontScale *= resolvedRule!.fontSizeScale!;
      }
      final cssFontScale = effectiveFontScale;

      final rawTextAlign = resolvedRule?.textAlign ?? inheritedTextAlign;
      final blockTextAlign = (rawTextAlign != null && rawTextAlign.isNotEmpty)
          ? _parseTextAlign(rawTextAlign)
          : textAlign;

      final bool blockBold = (resolvedRule?.fontWeight ?? inheritedFontWeight) == FontWeight.bold;
      final bool blockItalic = (resolvedRule?.fontStyle ?? inheritedFontStyle) == FontStyle.italic;

      final double verticalChromePadding =
          verticalBox.paddingTop + verticalBox.paddingBottom + verticalBox.borderTop + verticalBox.borderBottom;

      double resolveImageBoxHeight(dom.Element el) {
        final isStandaloneImg =
            el.localName?.toLowerCase() == 'img' || el.localName?.toLowerCase() == 'image';
        final imgChrome = isStandaloneImg ? PagedHtmlStyleContract.imageVerticalChrome : 16.0;
        final imgEl = isStandaloneImg ? el : el.querySelector('img');
        if (imgEl == null) {
          return (maxPageHeight * 0.72) + imgChrome;
        }

        final hAttr = double.tryParse(imgEl.attributes['height'] ?? '');
        final wAttr = double.tryParse(imgEl.attributes['width'] ?? '');
        if (hAttr != null && hAttr > 0) {
          final scaledH = (wAttr != null && wAttr > 0 && wAttr > availableWidth)
              ? (hAttr * (availableWidth / wAttr))
              : hAttr;
          final effectiveH = scaledH > 0 ? scaledH : singleLineHeight;
          return effectiveH + imgChrome;
        }

        final src = imgEl.attributes['src'] ?? '';
        if (src.startsWith('data:image')) {
          final comma = src.indexOf(',');
          if (comma != -1) {
            try {
              final bytes = base64Decode(src.substring(comma + 1).trim());
              final probed = _probeImageDimensions(bytes);
              final imgWidth = probed?.width ?? (img.decodeImage(bytes)?.width.toDouble() ?? 0.0);
              final imgHeight = probed?.height ?? (img.decodeImage(bytes)?.height.toDouble() ?? 0.0);
              if (imgWidth > 0 && imgHeight > 0) {
                final scale = math.min(1.0, availableWidth / imgWidth);
                final scaledH = imgHeight * scale;
                final effectiveH = scaledH > 0 ? scaledH : singleLineHeight;
                return effectiveH + imgChrome;
              }
            } catch (_) {}
          }
        }
        return (maxPageHeight * 0.72) + imgChrome;
      }

      final blockBoldResolved = (isHeading || blockBold)
          ? ReaderFontHelper.resolveBoldFont(fontFamily ?? '', fontWeight.value)
          : null;
      final effectiveScale = isHeading
          ? ((cssRules.isNotEmpty && resolvedRule?.fontSizeScale != null)
              ? resolvedRule!.fontSizeScale!
              : ReaderTypographyMetrics.headingScale(tag))
          : cssFontScale;

      final blockStyle = isHeading
          ? baseStyle.copyWith(
              fontSize: fontSize * effectiveScale,
              fontFamily: blockBoldResolved!.fontFamily,
              fontFamilyFallback: blockBoldResolved.fontFamilyFallback,
              fontWeight: blockBoldResolved.fontWeight,
              fontStyle: blockItalic ? FontStyle.italic : FontStyle.normal,
            )
          : (tag == 'pre'
              ? baseStyle.copyWith(
                  fontFamily: 'monospace',
                  fontFamilyFallback: const ['monospace'],
                  fontSize: effectiveScale == 1.0 ? fontSize : fontSize * effectiveScale,
                  fontWeight: blockBold ? blockBoldResolved!.fontWeight : fontWeight,
                  fontStyle: blockItalic ? FontStyle.italic : FontStyle.normal,
                )
              : baseStyle.copyWith(
                  fontSize: effectiveScale == 1.0 ? fontSize : fontSize * effectiveScale,
                  fontFamily: blockBold ? blockBoldResolved!.fontFamily : baseStyle.fontFamily,
                  fontFamilyFallback: blockBold
                      ? blockBoldResolved!.fontFamilyFallback
                      : baseStyle.fontFamilyFallback,
                  fontWeight: blockBold ? blockBoldResolved!.fontWeight : fontWeight,
                  fontStyle: blockItalic ? FontStyle.italic : FontStyle.normal,
                ));

      final bool hasIndent = !isAnonymous &&
          !isHeading &&
          tag != 'pre' &&
          paragraphIndent &&
          targetElement.querySelector('p-indent') != null;

      final double blockBoxHeight;
      if (hasImage) {
        blockBoxHeight = resolveImageBoxHeight(targetElement) + verticalChromePadding;
      } else if (tag == 'hr') {
        blockBoxHeight = PagedHtmlStyleContract.hrBoxHeight;
      } else if (nodeText.trim().isEmpty && verticalBox.explicitHeight != null) {
        blockBoxHeight = verticalBox.explicitHeight! + verticalChromePadding;
      } else {
        blockBoxHeight = measureBlockHeight(
          targetElement,
          blockStyle: blockStyle,
          blockTextAlign: blockTextAlign,
          applyIndent: hasIndent,
          isPre: tag == 'pre',
          layoutWidth: effectiveBlockWidth,
          extraTopPadding: verticalBox.paddingTop + verticalBox.borderTop,
          extraBottomPadding: verticalBox.paddingBottom + verticalBox.borderBottom,
        );
      }

      // True CSS 2.2 vertical margin collapsing between previous block's bottom and this block's top
      double gap = (currentContentBottom == 0.0)
          ? 0.0
          : math.max(pendingBottomMargin, effectiveTopMargin);

      // Keep headings attached to at least 1 full line of following body text
      if (isHeading &&
          currentContentBottom > 0.0 &&
          (currentContentBottom + gap + blockBoxHeight + singleLineHeight) > maxPageHeight) {
        flushPage();
        gap = 0.0;
      }

      // Standalone image handling
      if (hasImage) {
        if (currentContentBottom > 0.0 && (currentContentBottom + gap + blockBoxHeight) > maxPageHeight) {
          flushPage();
          gap = 0.0;
        }
        currentBuffer.write(node.outerHtml);
        currentContentBottom += gap + blockBoxHeight;
        pendingBottomMargin = effectiveBottomMargin;
        runningCharOffset += textLen;
        if (blockBoxHeight >= maxPageHeight * 0.6) {
          flushPage();
        }
        return;
      }

      // If whole block fits on current page, append directly
      if (currentContentBottom + gap + blockBoxHeight <= maxPageHeight) {
        currentBuffer.write(isAnonymous ? targetElement.innerHtml : targetElement.outerHtml);
        currentContentBottom += gap + blockBoxHeight;
        pendingBottomMargin = effectiveBottomMargin;
        runningCharOffset += textLen;
        return;
      }

      // Multi-page paragraph/block splitting
      final canSplit = (tag == 'p' || tag == 'blockquote' || tag == 'div' || tag == 'pre' || tag == 'li') &&
          !hasImage &&
          !(nodeText.trim().isEmpty && verticalBox.explicitHeight != null);

      if (canSplit) {
        final double blockLineHeight = (fontSize * effectiveScale) * lineHeight;
        double remainingHeight = maxPageHeight - (currentContentBottom + gap);

        // If not even 1 line + top padding fits in remaining space, flush page first
        if (currentContentBottom > 0.0 &&
            remainingHeight < blockLineHeight + verticalBox.paddingTop + verticalBox.borderTop) {
          flushPage();
          gap = 0.0;
          remainingHeight = maxPageHeight;
          if (blockBoxHeight <= maxPageHeight) {
            currentBuffer.write(isAnonymous ? targetElement.innerHtml : targetElement.outerHtml);
            currentContentBottom += blockBoxHeight;
            pendingBottomMargin = effectiveBottomMargin;
            runningCharOffset += textLen;
            return;
          }
        }

        var splitParts = _splitBlockAcrossPages(
          node: targetElement,
          firstBudget: remainingHeight,
          maxPageHeight: maxPageHeight,
          textStyle: blockStyle,
          textAlign: blockTextAlign,
          effectiveBlockWidth: effectiveBlockWidth,
          hasIndent: hasIndent,
          indentWidth: indentWidth,
          indentPlaceholder: indentPlaceholder,
          primaryLang: primaryLang,
          fontFamily: fontFamily,
          baseFontWeight: fontWeight,
          hyphenation: hyphenation,
          topChromeHeight: verticalBox.paddingTop + verticalBox.borderTop,
          bottomChromeHeight: verticalBox.paddingBottom + verticalBox.borderBottom,
          cssRules: cssRules,
          isPre: tag == 'pre',
          rawTotalTextLen: textLen,
        );

        if (splitParts.isEmpty && currentContentBottom > 0.0) {
          flushPage();
          gap = 0.0;
          if (blockBoxHeight <= maxPageHeight) {
            currentBuffer.write(isAnonymous ? targetElement.innerHtml : targetElement.outerHtml);
            currentContentBottom += blockBoxHeight;
            pendingBottomMargin = effectiveBottomMargin;
            runningCharOffset += textLen;
            return;
          }
          splitParts = _splitBlockAcrossPages(
            node: targetElement,
            firstBudget: maxPageHeight,
            maxPageHeight: maxPageHeight,
            textStyle: blockStyle,
            textAlign: blockTextAlign,
            effectiveBlockWidth: effectiveBlockWidth,
            hasIndent: hasIndent,
            indentWidth: indentWidth,
            indentPlaceholder: indentPlaceholder,
            primaryLang: primaryLang,
            fontFamily: fontFamily,
            baseFontWeight: fontWeight,
            hyphenation: hyphenation,
            topChromeHeight: verticalBox.paddingTop + verticalBox.borderTop,
            bottomChromeHeight: verticalBox.paddingBottom + verticalBox.borderBottom,
            cssRules: cssRules,
            isPre: tag == 'pre',
            rawTotalTextLen: textLen,
          );
        }

        for (int partIdx = 0; partIdx < splitParts.length; partIdx++) {
          final part = splitParts[partIdx];
          final partGap = (partIdx == 0) ? gap : 0.0;
          if (partIdx > 0 ||
              (currentContentBottom > 0.0 && currentContentBottom + partGap + part.height > maxPageHeight)) {
            flushPage();
          }
          final effectivePartGap = (currentContentBottom == 0.0) ? 0.0 : partGap;
          currentBuffer.write(part.html);
          currentContentBottom += effectivePartGap + part.height;
          pendingBottomMargin = (partIdx == splitParts.length - 1) ? effectiveBottomMargin : 0.0;
          runningCharOffset += part.charLength;
        }
        return;
      }

      // Standard atomic block doesn't fit on current page -> flush and start new page
      if (currentContentBottom > 0.0) {
        flushPage();
      }
      currentBuffer.write(isAnonymous ? targetElement.innerHtml : targetElement.outerHtml);
      currentContentBottom += blockBoxHeight;
      pendingBottomMargin = effectiveBottomMargin;
      runningCharOffset += textLen;
    }

    void doProcessNodes(List<dom.Node> nodes) {
      int i = 0;
      while (i < nodes.length) {
        final node = nodes[i];

        // Group contiguous inline nodes (Text nodes and non-block Elements)
        if (node is dom.Text || (node is dom.Element && !_isBlockNode(node))) {
          final inlineRun = <dom.Node>[];
          while (i < nodes.length &&
              (nodes[i] is dom.Text ||
                  (nodes[i] is dom.Element && !_isBlockNode(nodes[i])))) {
            inlineRun.add(nodes[i]);
            i++;
          }

          // Use a neutral <div> wrapper so CSS <p> text-indent/margins aren't injected
          final anonBlock = dom.Element.tag('div');
          for (final n in inlineRun) {
            anonBlock.nodes.add(n.clone(true));
          }

          final rawInlineLen = inlineRun.fold<int>(
            0,
            (sum, n) => sum + DomTextUtils.extractPlainText(n).length,
          );
          final plainText =
              DomTextUtils.extractPlainText(anonBlock);
          final hasVisibleText = plainText.replaceAll('\u00A0', ' ').trim().isNotEmpty;

          if (!hasVisibleText) {
            // Preserve empty anchors (<a id="chap01"></a>) or <br/> tags without losing them
            if (_hasMeaningfulNonTextContent(anonBlock)) {
              currentBuffer.write(anonBlock.innerHtml);
              // Count <br> vertical height so spacer lines aren't ignored
              final brCount = anonBlock.querySelectorAll('br').length;
              if (brCount > 0) {
                final hasNbsp = plainText.contains('\u00A0') || anonBlock.innerHtml.contains('&nbsp;');
                final lines = math.max(1, brCount + (hasNbsp ? 1 : 0));
                double scale = 1.0;
                for (final anc in openAncestors) {
                  final ancRule = CssRuleResolver.resolveRule(anc, cssRules, baseFontSize: fontSize);
                  if (ancRule?.fontSizeScale != null) {
                    scale *= ancRule!.fontSizeScale!;
                  }
                }
                final addedH = lines * (fontSize * scale * lineHeight);
                currentContentBottom += addedH;
              }
            } else if (rawInlineLen > 0 &&
                currentBuffer.isNotEmpty &&
                !currentBuffer.toString().endsWith(' ')) {
              final isAdjoiningBlock = i < nodes.length &&
                  nodes[i] is dom.Element &&
                  _isBlockNode(nodes[i] as dom.Element);
              if (!isAdjoiningBlock) {
                currentBuffer.write(' ');
              }
            }
            runningCharOffset += rawInlineLen;
            continue;
          }

          // Measure and paginate the aggregated inline run as an anonymous block
          processBlockElement(anonBlock, isAnonymous: true, rawTextLenOverride: rawInlineLen);
          continue;
        }

        // Block element or replaced media element
        i++;
        if (node is dom.Element) {
          processBlockElement(node);
        }
      }
    }
    processNodes = doProcessNodes;

    processNodes(body.nodes);
    flushPage(isEndOfChapter: true);

    // Prevent 1-page short chapters from splitting into a tiny page-2 tail only if it genuinely fits
    if (pages.length == 2 && pageHeights.length == 2) {
      final combinedHeight = pageHeights[0] + paragraphSpacing + pageHeights[1];
      if (combinedHeight <= maxPageHeight) {
        pages.clear();
        pages.add(
          PageSlice(
            html:
                '<!DOCTYPE html><html>$headHtml<body$bodyAttrs>${body.innerHtml}</body></html>',
            startCharOffset: 0,
            endCharOffset: chapterPlainText.length,
            pageIndex: 0,
            estimatedHeight: combinedHeight,
          ),
        );
      }
    }

    // Drop blank-ish footer pages with < 25 chars and no media ONLY when prevSlice has vertical room
    if (pages.length > 1) {
      final lastSlice = pages.last;
      final lastDoc = html_parser.parse(lastSlice.html);
      final lastText = DomTextUtils.extractPlainText(lastDoc.body).trim();
      final hasMedia = lastDoc.body?.querySelector('img, svg, table, canvas, image') != null;
      final prevEst = pages[pages.length - 2].estimatedHeight ?? maxPageHeight;
      final lastEst = lastSlice.estimatedHeight ?? singleLineHeight;
      if (!hasMedia &&
          lastText.length < 25 &&
          (prevEst + paragraphSpacing + lastEst) <= maxPageHeight) {
        final prevSlice = pages[pages.length - 2];
        pages.removeLast();
        final lastBodyInner = lastDoc.body?.innerHtml ?? '';
        final mergedHtml = prevSlice.html.replaceFirst(
          '</body>',
          '$lastBodyInner</body>',
        );
        pages[pages.length - 1] = PageSlice(
          html: mergedHtml,
          startCharOffset: prevSlice.startCharOffset,
          endCharOffset: lastSlice.endCharOffset,
          pageIndex: prevSlice.pageIndex,
          estimatedHeight: prevEst + paragraphSpacing + lastEst,
        );
      }
    }

    final result = pages.isNotEmpty
        ? pages
        : [
            PageSlice(
              html: chapterHtml,
              startCharOffset: 0,
              endCharOffset: chapterPlainText.length,
              pageIndex: 0,
            ),
          ];

    if (_cache.length >= 12) {
      _cache.remove(_cache.keys.first);
    }
    _cache[cacheKey] = result;
    return result;
  }

  /// Distinguishes standard body paragraphs from non-narrative elements (headings, epigraphs, blockquotes, media).
  static void stampProseMarkers(dom.Element? body, Map<String, ResolvedCssRule> rules) {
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

  /// Public access for testing and DOM text extraction
  static String extractMeasurementText(dom.Node node, {bool isPre = false}) => _extractMeasurementText(node, isPre: isPre);
  static void normalizeBlockTextNodes(dom.Element element, {bool isPre = false}) => _normalizeBlockTextNodes(element, isPre: isPre);
  static String sliceNodeInnerHtmlForRange(
    dom.Element element,
    int startOffset,
    int endOffset, {
    bool isPre = false,
    int? rawTextLength,
  }) =>
      _sliceNodeInnerHtmlForRange(
        element,
        startOffset,
        endOffset,
        isPre: isPre,
        rawTextLength: rawTextLength,
      );

  /// Extracts measurement text: collapses \s+ to ' ' in dom.Text, preserves forced '\n' from <br>
  static String _extractMeasurementText(dom.Node node, {bool isPre = false}) {
    if (isPre) return node.text ?? '';
    final buffer = StringBuffer();
    void walk(dom.Node current) {
      if (current is dom.Text) {
        final collapsed = current.data.replaceAll(RegExp(r'\s+'), ' ');
        buffer.write(collapsed);
      } else if (current is dom.Element) {
        final tag = current.localName?.toLowerCase();
        if (tag == 'br') {
          buffer.write('\n');
        } else {
          for (final child in current.nodes) {
            walk(child);
          }
        }
      }
    }
    walk(node);
    return buffer.toString().replaceAll(RegExp(r'[ \t]*\n[ \t]*'), '\n').trim();
  }

  /// Normalizes DOM text nodes in-place so DOM character offsets match
  /// `_extractMeasurementText` 1:1 without stripping inline element boundary spaces.
  static void _normalizeBlockTextNodes(dom.Element element, {bool isPre = false}) {
    if (isPre) return;
    final nodes = <dom.Node>[];

    void collect(dom.Node node) {
      if (node is dom.Text) {
        nodes.add(node);
      } else if (node is dom.Element) {
        final tag = node.localName?.toLowerCase();
        if (tag == 'br') {
          nodes.add(node);
        } else if (tag != 'pre' && tag != 'p-indent' && tag != 'indent') {
          for (final c in node.nodes) {
            collect(c);
          }
        }
      }
    }

    collect(element);
    final textNodes = nodes.whereType<dom.Text>().toList();
    if (textNodes.isEmpty) return;

    // 1. Collapse internal whitespace runs in each text node
    for (final t in textNodes) {
      t.data = t.data.replaceAll(RegExp(r'\s+'), ' ');
    }

    // 2. Strip leading whitespace across initial text nodes until first non-space char
    for (int i = 0; i < textNodes.length; i++) {
      final trimmed = textNodes[i].data.replaceFirst(RegExp(r'^\s+'), '');
      textNodes[i].data = trimmed;
      if (trimmed.isNotEmpty) break;
    }

    // 3. Strip trailing whitespace across final text nodes until last non-space char
    for (int i = textNodes.length - 1; i >= 0; i--) {
      final trimmed = textNodes[i].data.replaceFirst(RegExp(r'\s+$'), '');
      textNodes[i].data = trimmed;
      if (trimmed.isNotEmpty) break;
    }

    // 4. Deduplicate adjacent spaces across inline boundaries and strip spaces around <br>
    bool stripLeadingSpace = false;
    for (int i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      if (n is dom.Element) {
        // Current node is <br>: strip trailing space from nearest preceding non-empty text node
        for (int j = i - 1; j >= 0; j--) {
          final prev = nodes[j];
          if (prev is dom.Element) break;
          if (prev is dom.Text && prev.data.isNotEmpty) {
            prev.data = prev.data.replaceFirst(RegExp(r' +$'), '');
            break;
          }
        }
        stripLeadingSpace = true;
      } else if (n is dom.Text) {
        var data = n.data;
        if (data.isEmpty) continue;
        if (stripLeadingSpace && data.startsWith(' ')) {
          data = data.substring(1);
          n.data = data;
        }
        if (data.isNotEmpty) {
          stripLeadingSpace = data.endsWith(' ');
        }
      }
    }
  }

  /// Measures the exact character length of an inline or block node after
  /// `_normalizeBlockTextNodes` WITHOUT calling `.trim()`, preserving internal
  /// boundary spaces on inline elements like `<i>I </i>`.
  static int _measureNormalizedNodeLength(dom.Node node, {bool isPre = false}) {
    if (node is dom.Text) {
      return isPre ? node.data.length : node.data.replaceAll(RegExp(r'\s+'), ' ').length;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase() ?? '';
      if (tag == 'p-indent' || tag == 'indent' || tag == 'img' || tag == 'image' || tag == 'hr') {
        return 0;
      }
      if (tag == 'br') {
        return 1;
      }
      final childPre = isPre || tag == 'pre';
      int total = 0;
      for (final c in node.nodes) {
        total += _measureNormalizedNodeLength(c, isPre: childPre);
      }
      return total;
    }
    return 0;
  }

  /// Splits an oversized element into multiple continuous pieces across 2, 3, or more pages
  static List<_BlockPart> _splitBlockAcrossPages({
    required dom.Element node,
    required double firstBudget,
    required double maxPageHeight,
    required TextStyle textStyle,
    required TextAlign textAlign,
    required double effectiveBlockWidth,
    required bool hasIndent,
    required double indentWidth,
    required PlaceholderDimensions indentPlaceholder,
    required String primaryLang,
    required String? fontFamily,
    required FontWeight baseFontWeight,
    required bool hyphenation,
    required double topChromeHeight,
    required double bottomChromeHeight,
    required Map<String, ResolvedCssRule> cssRules,
    bool isPre = false,
    int? rawTotalTextLen,
  }) {
    // Normalize text nodes first so DOM offsets and extractMeasurementText are 1:1
    normalizeBlockTextNodes(node, isPre: isPre);

    final rawText = extractMeasurementText(node, isPre: isPre);
    final totalBlockTextLen = rawTotalTextLen ?? DomTextUtils.extractPlainText(node).length;
    if (rawText.trim().isEmpty) {
      // Match measureBlockHeight's empty path: <br> content occupies
      // brCount + 1 lines, not a single line.
      final brCount = node.querySelectorAll('br').length;
      final lines = math.max(1, brCount > 0 ? brCount + 1 : 1);
      return [
        _BlockPart(
          html: node.outerHtml,
          height: lines * textStyle.fontSize! * (textStyle.height ?? 1.4) + topChromeHeight + bottomChromeHeight,
          charLength: totalBlockTextLen,
        )
      ];
    }

    final tag = node.localName ?? 'p';

    final textPainter = TextPainter(
      textDirection: TextDirection.ltr,
      textAlign: textAlign,
      textScaler: TextScaler.noScaling,
      locale: Locale(primaryLang),
    );

    final parts = <_BlockPart>[];
    int currentOffset = 0;
    int consumedRawChars = 0;
    final int effectiveBodyRawLen = (DomTextUtils.isBlockTag(tag) && totalBlockTextLen > 0)
        ? totalBlockTextLen - 1
        : totalBlockTextLen;
    double currentBudget = firstBudget;
    bool isFirstPart = true;

    while (currentOffset < rawText.length) {
      final remainingText = rawText.substring(currentOffset);
      if (remainingText.trim().isEmpty) {
        break;
      }

      final bool applyIndentThisPart = isFirstPart && hasIndent && !isPre;
      final double chromeTop = isFirstPart ? topChromeHeight : 0.0;
      final spanResult = _buildBlockInlineSpans(
        node,
        baseStyle: textStyle,
        fontFamily: fontFamily,
        baseFontWeight: baseFontWeight,
        isPre: isPre,
        applyIndent: applyIndentThisPart,
        indentWidth: indentWidth,
        hyphenation: hyphenation,
        cssRules: cssRules,
        startOffset: currentOffset,
      );

      textPainter.text = TextSpan(
        style: textStyle,
        children: spanResult.spans,
      );
      if (spanResult.hasLeadingIndentSpan) {
        textPainter.setPlaceholderDimensions([indentPlaceholder]);
      } else {
        textPainter.setPlaceholderDimensions(const []);
      }
      textPainter.layout(maxWidth: effectiveBlockWidth);
      final lineMetrics = textPainter.computeLineMetrics();

      if (lineMetrics.isEmpty) break;

      final fullContentHeight = chromeTop + textPainter.height + bottomChromeHeight;
      if (fullContentHeight <= currentBudget) {
        final partInnerHtml = (currentOffset == 0)
            ? node.innerHtml
            : sliceNodeInnerHtmlForRange(
                node,
                currentOffset,
                rawText.length,
                isPre: isPre,
                rawTextLength: rawText.length,
              );
        final String mergedAttrs = isFirstPart
            ? _mergeElementAttrs(node, stripId: false)
            : _mergeElementAttrs(
                node,
                stripId: true,
                extraClasses: const ['page-continuation'],
                extraStyle: 'text-indent: 0px !important; margin-top: 0px !important;',
              );
        final remainingRaw = math.max(0, totalBlockTextLen - consumedRawChars);
        consumedRawChars = totalBlockTextLen;
        parts.add(_BlockPart(
          html: '<$tag$mergedAttrs>$partInnerHtml</$tag>',
          height: fullContentHeight,
          charLength: remainingRaw,
        ));
        break;
      }

      // Line-exact cutoff: count every full line that strictly fits within usableLineBudget
      final usableLineBudget = currentBudget - chromeTop;
      int fittingLines = 0;
      double accumHeight = 0.0;
      for (int i = 0; i < lineMetrics.length; i++) {
        final lh = lineMetrics[i].height;
        if (accumHeight + lh <= usableLineBudget) {
          accumHeight += lh;
          fittingLines++;
        } else {
          break;
        }
      }

      if (fittingLines == 0) {
        if (isFirstPart && currentBudget < maxPageHeight) {
          return const []; // Signal to flush page and retry with full budget
        }
        fittingLines = 1; // Force at least 1 line to make progress at top of page
      }

      // If all lines fit without bottomChromeHeight (e.g. bottom padding), we still emit all lines
      // and flush before any next block.
      final lastLineIdx = fittingLines - 1;
      final lm = lineMetrics[lastLineIdx];
      double lineY = 0.0;
      for (int i = 0; i < lastLineIdx; i++) {
        lineY += lineMetrics[i].height;
      }
      lineY += lm.height / 2.0;

      final posStart = textPainter.getPositionForOffset(Offset(0.0, lineY));
      final posEnd = textPainter.getPositionForOffset(Offset(effectiveBlockWidth - 1.0, lineY));
      final startRange = textPainter.getLineBoundary(posStart);
      final endRange = textPainter.getLineBoundary(posEnd);

      // startRange.end is the authoritative end of this line; the posEnd
      // boundary can jump to the next line on downstream affinity at
      // (effectiveBlockWidth - 1.0, lineY), so take the min.
      final lineEndOffset = math.min(startRange.end, endRange.end);

      // Account for leading WidgetSpan (\uFFFC at UTF-16 index 0) when mapping back to remainingText
      final int indentOffset = spanResult.hasLeadingIndentSpan ? 1 : 0;
      int splitLength = (lineEndOffset - indentOffset).clamp(0, remainingText.length);
      if (splitLength <= 0) splitLength = remainingText.length;

      final lineStartInRemaining = (startRange.start - indentOffset).clamp(0, splitLength);

      // Verify that candidate slice does not split an unhyphenated word
      if (splitLength < remainingText.length && splitLength > lineStartInRemaining) {
        final prevChar = remainingText[splitLength - 1];
        final nextChar = remainingText[splitLength];
        final isWordChar = RegExp(r'[\w\u00C0-\u024F]');
        if (isWordChar.hasMatch(prevChar) && isWordChar.hasMatch(nextChar)) {
          // Mid-word cut! Retreat to start of word unless the word exceeds the entire line
          final wb = textPainter.getWordBoundary(TextPosition(offset: splitLength + indentOffset - 1));
          final wordStartInRemaining = wb.start - indentOffset;
          if (wordStartInRemaining > lineStartInRemaining) {
            splitLength = wordStartInRemaining;
          }
        }
      }

      // Defensively verify with a layout probe of the actual sliced InlineSpan tree that it does NOT wrap an extra line
      while (splitLength > lineStartInRemaining) {
        final verifySpans = _buildBlockInlineSpans(
          node,
          baseStyle: textStyle,
          fontFamily: fontFamily,
          baseFontWeight: baseFontWeight,
          isPre: isPre,
          applyIndent: applyIndentThisPart,
          indentWidth: indentWidth,
          hyphenation: hyphenation,
          cssRules: cssRules,
          startOffset: currentOffset,
          endOffset: currentOffset + splitLength,
        );
        final tpVerify = TextPainter(
          textDirection: TextDirection.ltr,
          textAlign: textAlign,
          textScaler: TextScaler.noScaling,
          locale: Locale(primaryLang),
          text: TextSpan(style: textStyle, children: verifySpans.spans),
        );
        if (verifySpans.hasLeadingIndentSpan) {
          tpVerify.setPlaceholderDimensions([indentPlaceholder]);
        }
        tpVerify.layout(maxWidth: effectiveBlockWidth);
        if (tpVerify.computeLineMetrics().length <= fittingLines) {
          break; // Confirmed: fits within allocated line count
        }
        // Exceeded fittingLines: retreat to previous word boundary
        final wb = textPainter.getWordBoundary(TextPosition(offset: splitLength + indentOffset - 1));
        final wordStartInRemaining = wb.start - indentOffset;
        if (wordStartInRemaining < splitLength && wordStartInRemaining > lineStartInRemaining) {
          splitLength = wordStartInRemaining;
        } else {
          splitLength--;
        }
      }

      // Expand final split line to 100% width when justified, verifying it never wraps to 2 lines
      double? neededWs;
      if (textAlign == TextAlign.justify && splitLength < remainingText.length) {
        final lineStr = remainingText.substring(lineStartInRemaining, splitLength).trim();
        final spaceCount = ' '.allMatches(lineStr).length;
        if (spaceCount > 0) {
          final bool lineHasIndent = applyIndentThisPart && fittingLines == 1;
          final tailSpans = _buildBlockInlineSpans(
            node,
            baseStyle: textStyle,
            fontFamily: fontFamily,
            baseFontWeight: baseFontWeight,
            isPre: isPre,
            applyIndent: lineHasIndent,
            indentWidth: indentWidth,
            hyphenation: hyphenation,
            cssRules: cssRules,
            startOffset: currentOffset + lineStartInRemaining,
            endOffset: currentOffset + splitLength,
          );
          final tpSingle = TextPainter(
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.left,
            textScaler: TextScaler.noScaling,
            locale: Locale(primaryLang),
            text: TextSpan(style: textStyle, children: tailSpans.spans),
          );
          if (tailSpans.hasLeadingIndentSpan) {
            tpSingle.setPlaceholderDimensions([indentPlaceholder]);
          }
          tpSingle.layout(maxWidth: effectiveBlockWidth);
          final delta = effectiveBlockWidth - tpSingle.width;
          if (delta > 2.0) {
            double candidateWs = ((delta - 2.0) / spaceCount).clamp(0.0, 30.0);
            for (int attempt = 0; attempt < 4; attempt++) {
              final expandedStyle = textStyle.copyWith(wordSpacing: candidateWs);
              final tpExpanded = TextPainter(
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.left,
                textScaler: TextScaler.noScaling,
                locale: Locale(primaryLang),
                text: TextSpan(style: expandedStyle, children: tailSpans.spans),
              );
              if (tailSpans.hasLeadingIndentSpan) {
                tpExpanded.setPlaceholderDimensions([indentPlaceholder]);
              }
              tpExpanded.layout(maxWidth: effectiveBlockWidth);
              if (tpExpanded.computeLineMetrics().length <= 1) {
                neededWs = candidateWs;
                break;
              }
              candidateWs *= 0.80;
            }
          }
        }
      }

      final chunkEndOffset = currentOffset + splitLength;
      final String partInnerHtml;
      if (neededWs != null && neededWs > 0 && lineStartInRemaining > 0) {
        final headSlice = sliceNodeInnerHtmlForRange(
          node,
          currentOffset,
          currentOffset + lineStartInRemaining,
          isPre: isPre,
          rawTextLength: rawText.length,
        );
        final tailSlice = sliceNodeInnerHtmlForRange(
          node,
          currentOffset + lineStartInRemaining,
          chunkEndOffset,
          isPre: isPre,
          rawTextLength: rawText.length,
        );
        partInnerHtml =
            '$headSlice<page-split-tail data-word-spacing="${neededWs.toStringAsFixed(2)}">$tailSlice</page-split-tail>';
      } else if (neededWs != null && neededWs > 0) {
        final tailSlice = sliceNodeInnerHtmlForRange(
          node,
          currentOffset,
          chunkEndOffset,
          isPre: isPre,
          rawTextLength: rawText.length,
        );
        partInnerHtml =
            '<page-split-tail data-word-spacing="${neededWs.toStringAsFixed(2)}">$tailSlice</page-split-tail>';
      } else {
        partInnerHtml = sliceNodeInnerHtmlForRange(
          node,
          currentOffset,
          chunkEndOffset,
          isPre: isPre,
          rawTextLength: rawText.length,
        );
      }

      final String mergedAttrs = isFirstPart
          ? _mergeElementAttrs(
              node,
              stripId: false,
              extraClasses: const ['ferrous-prose-split-tail'],
              extraStyle: 'margin-bottom: 0px !important;',
            )
          : _mergeElementAttrs(
              node,
              stripId: true,
              extraClasses: const ['page-continuation', 'ferrous-prose-split-tail'],
              extraStyle:
                  'text-indent: 0px !important; margin-top: 0px !important; margin-bottom: 0px !important;',
            );
      final String partHtml = '<$tag$mergedAttrs>$partInnerHtml</$tag>';

      double chunkHeight = chromeTop;
      for (int i = 0; i < fittingLines; i++) {
        chunkHeight += lineMetrics[i].height;
      }

      final remainingRaw = math.max(0, totalBlockTextLen - consumedRawChars);
      final int partRawLen;
      if (chunkEndOffset >= rawText.length) {
        partRawLen = remainingRaw;
      } else if (rawText.isNotEmpty && effectiveBodyRawLen != rawText.length) {
        partRawLen = ((splitLength / rawText.length) * effectiveBodyRawLen)
            .round()
            .clamp(0, remainingRaw);
      } else {
        partRawLen = splitLength.clamp(0, remainingRaw);
      }
      consumedRawChars += partRawLen;

      parts.add(_BlockPart(
        html: partHtml,
        height: chunkHeight,
        charLength: partRawLen,
      ));

      currentOffset = chunkEndOffset;
      isFirstPart = false;
      currentBudget = maxPageHeight;
    }

    if (parts.isNotEmpty) {
      if (consumedRawChars < totalBlockTextLen) {
        final last = parts.removeLast();
        parts.add(_BlockPart(
          html: last.html,
          height: last.height,
          charLength: last.charLength + (totalBlockTextLen - consumedRawChars),
        ));
      }
      return parts;
    }
    final fallbackBrCount = node.querySelectorAll('br').length;
    final fallbackLines = math.max(1, fallbackBrCount > 0 ? fallbackBrCount + 1 : 1);
    return [
      _BlockPart(
        html: node.outerHtml,
        height: fallbackLines * textStyle.fontSize! * (textStyle.height ?? 1.4) + topChromeHeight + bottomChromeHeight,
        charLength: totalBlockTextLen,
      ),
    ];
  }

  /// Builds a true recursive [InlineSpan] tree from a normalized DOM block element
  /// so TextPainter measurement matches flutter_html's Text.rich output for mixed
  /// bold, italic, monospace code, sub/sup/small/big, `<br>`, and `<p-indent>` spans.
  static ({List<InlineSpan> spans, bool hasLeadingIndentSpan}) _buildBlockInlineSpans(
    dom.Element element, {
    required TextStyle baseStyle,
    required String? fontFamily,
    required FontWeight baseFontWeight,
    required bool isPre,
    required bool applyIndent,
    required double indentWidth,
    required bool hyphenation,
    required Map<String, ResolvedCssRule> cssRules,
    int startOffset = 0,
    int? endOffset,
  }) {
    final spans = <InlineSpan>[];
    bool hasLeadingIndentSpan = false;
    int cursor = 0;
    final int effectiveEnd = endOffset ?? (1 << 30);

    void walk(dom.Node node, TextStyle currentStyle) {
      if (cursor >= effectiveEnd) return;

      if (node is dom.Text) {
        final txt = node.text;
        if (txt.isEmpty) return;
        final nodeStart = cursor;
        final nodeEnd = cursor + txt.length;
        cursor = nodeEnd;

        if (nodeEnd <= startOffset || nodeStart >= effectiveEnd) return;
        final localStart = (startOffset - nodeStart).clamp(0, txt.length);
        final localEnd = (effectiveEnd - nodeStart).clamp(localStart, txt.length);
        if (localEnd > localStart) {
          spans.add(TextSpan(
            text: txt.substring(localStart, localEnd),
            style: currentStyle,
          ));
        }
        return;
      }

      if (node is dom.Element) {
        final tag = node.localName?.toLowerCase() ?? '';
        if (tag == 'p-indent' || tag == 'indent') {
          if (applyIndent && !hasLeadingIndentSpan && spans.isEmpty && cursor >= startOffset) {
            spans.add(WidgetSpan(child: SizedBox(width: indentWidth, height: 1.0)));
            hasLeadingIndentSpan = true;
          }
          return;
        }
        if (tag == 'br') {
          final nodeStart = cursor;
          cursor += 1;
          if (nodeStart >= startOffset && nodeStart < effectiveEnd) {
            spans.add(TextSpan(text: '\n', style: currentStyle));
          }
          return;
        }
        if (tag == 'img' || tag == 'image' || tag == 'hr' || tag == 'svg') {
          return;
        }

        var nextStyle = currentStyle;
        final baseSize = currentStyle.fontSize ?? 14.0;
        if (tag == 'b' || tag == 'strong') {
          final boldResolved = ReaderFontHelper.resolveBoldFont(
            fontFamily ?? '',
            baseFontWeight.value,
          );
          nextStyle = nextStyle.copyWith(
            fontFamily: boldResolved.fontFamily,
            fontFamilyFallback: boldResolved.fontFamilyFallback,
            fontWeight: boldResolved.fontWeight,
          );
        } else if (tag == 'i' || tag == 'em' || tag == 'cite' || tag == 'address' || tag == 'var') {
          nextStyle = nextStyle.copyWith(fontStyle: FontStyle.italic);
        } else if (tag == 'code' || tag == 'tt' || tag == 'kbd' || tag == 'samp') {
          nextStyle = nextStyle.copyWith(
            fontFamily: 'monospace',
            fontFamilyFallback: const ['monospace'],
          );
        } else if (tag == 'small') {
          nextStyle = nextStyle.copyWith(fontSize: baseSize * 0.83);
        } else if (tag == 'sub' || tag == 'sup') {
          nextStyle = nextStyle.copyWith(fontSize: baseSize * 0.75);
        } else if (tag == 'big') {
          nextStyle = nextStyle.copyWith(fontSize: baseSize * 1.2);
        }

        final inlineRule = CssRuleResolver.resolveRule(node, cssRules, baseFontSize: baseSize);
        if (inlineRule != null) {
          if (inlineRule.fontWeight == FontWeight.bold) {
            final boldResolved = ReaderFontHelper.resolveBoldFont(
              fontFamily ?? '',
              baseFontWeight.value,
            );
            nextStyle = nextStyle.copyWith(
              fontFamily: boldResolved.fontFamily,
              fontFamilyFallback: boldResolved.fontFamilyFallback,
              fontWeight: boldResolved.fontWeight,
            );
          }
          if (inlineRule.fontStyle != null) {
            nextStyle = nextStyle.copyWith(fontStyle: inlineRule.fontStyle);
          }
          if (inlineRule.fontSizeScale != null) {
            nextStyle = nextStyle.copyWith(fontSize: baseSize * inlineRule.fontSizeScale!);
          }
        }

        for (final child in node.nodes) {
          walk(child, nextStyle);
        }
      }
    }

    for (final child in element.nodes) {
      walk(child, baseStyle);
    }

    return (spans: spans, hasLeadingIndentSpan: hasLeadingIndentSpan);
  }

  /// Stamps `ferrous-page-last-block` and `margin-bottom: 0px !important;` on the
  /// final block element of a flushed page slice so flutter_html renders zero
  /// trailing paragraphSpacing at the bottom edge.
  static void _stampLastBlockMarginZero(dom.Element container) {
    // Containers that can enclose the trailing leaf block; their own bottom
    // margins collapse with the leaf's in flutter_html, so every element on
    // the trailing path (not just the leaf) needs margin-bottom: 0.
    const containerTags = {
      'article', 'section', 'main', 'div', 'aside', 'header', 'footer',
      'blockquote', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'figure', 'figcaption',
    };

    final chain = <dom.Element>[];
    dom.Element current = container;
    while (true) {
      dom.Element? next;
      String? nextTag;
      for (final child in current.children.reversed) {
        final tag = child.localName?.toLowerCase() ?? '';
        if (_blockTags.contains(tag)) {
          next = child;
          nextTag = tag;
          break;
        }
      }
      if (next == null) break;
      chain.add(next);
      if (!containerTags.contains(nextTag)) break;
      current = next;
    }

    for (final el in chain) {
      el.classes.add('ferrous-page-last-block');
      final existingStyle = (el.attributes['style'] ?? '').trim();
      if (existingStyle.contains('margin-bottom: 0px')) continue;
      if (existingStyle.isEmpty) {
        el.attributes['style'] = 'margin-bottom: 0px !important;';
      } else {
        final sep = existingStyle.endsWith(';') ? ' ' : '; ';
        el.attributes['style'] = '$existingStyle${sep}margin-bottom: 0px !important;';
      }
    }
  }

  /// Serializes an element's attributes while cleanly merging [extraClasses] and [extraStyle]
  /// into a single `class="..."` and single `style="..."` attribute (never emitting duplicates).
  static String _mergeElementAttrs(
    dom.Element el, {
    bool stripId = false,
    List<String> extraClasses = const [],
    String? extraStyle,
  }) {
    final parts = <String>[];
    String existingClass = '';
    String existingStyle = '';

    el.attributes.forEach((key, value) {
      final k = key.toString().toLowerCase();
      if (stripId && k == 'id') return;
      if (k == 'class') {
        existingClass = value;
        return;
      }
      if (k == 'style') {
        existingStyle = value;
        return;
      }
      final escapedVal = const HtmlEscape(HtmlEscapeMode.attribute).convert(value);
      parts.add('$key="$escapedVal"');
    });

    final classTokens = <String>{
      ...existingClass.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty),
      ...extraClasses.where((s) => s.isNotEmpty),
    };
    if (classTokens.isNotEmpty) {
      final escapedCls = const HtmlEscape(HtmlEscapeMode.attribute).convert(classTokens.join(' '));
      parts.add('class="$escapedCls"');
    }

    final cleanExistingStyle = existingStyle.trim();
    final cleanExtraStyle = (extraStyle ?? '').trim();
    if (cleanExistingStyle.isNotEmpty || cleanExtraStyle.isNotEmpty) {
      final String combinedStyle;
      if (cleanExistingStyle.isEmpty) {
        combinedStyle = cleanExtraStyle;
      } else if (cleanExtraStyle.isEmpty) {
        combinedStyle = cleanExistingStyle;
      } else {
        final sep = cleanExistingStyle.endsWith(';') ? ' ' : '; ';
        combinedStyle = '$cleanExistingStyle$sep$cleanExtraStyle';
      }
      final escapedStyle = const HtmlEscape(HtmlEscapeMode.attribute).convert(combinedStyle);
      parts.add('style="$escapedStyle"');
    }

    return parts.isEmpty ? '' : ' ${parts.join(' ')}';
  }

  /// Slices child DOM tree matching the exact character range [startOffset, endOffset),
  /// preserving inline tags (`<i>`, `<b>`, `<a>`, `<annotation-highlight>`), `<p-indent>`, and void elements.
  static String _sliceNodeInnerHtmlForRange(
    dom.Element element,
    int startOffset,
    int endOffset, {
    bool isPre = false,
    int? rawTextLength,
  }) {
    if (startOffset >= endOffset) return '';
    if (element.nodes.isEmpty) return '';

    final totalLen = rawTextLength ?? _measureNormalizedNodeLength(element, isPre: isPre);
    final bool isTerminalSlice = endOffset >= totalLen || endOffset >= (1 << 29);
    if (startOffset == 0 && isTerminalSlice) {
      return element.innerHtml;
    }

    final buffer = StringBuffer();
    int nodeStart = 0;

    for (final child in element.nodes) {
      if (child is dom.Text) {
        final text = isPre ? child.data : child.data.replaceAll(RegExp(r'\s+'), ' ');
        final int nodeLen = text.length;
        final int nodeEnd = nodeStart + nodeLen;

        if (nodeEnd <= startOffset) {
          nodeStart = nodeEnd;
          continue;
        }
        if (!isTerminalSlice && nodeStart >= endOffset) {
          break;
        }

        final localStart = (startOffset - nodeStart).clamp(0, nodeLen);
        final localEnd = isTerminalSlice
            ? nodeLen
            : (endOffset - nodeStart).clamp(localStart, nodeLen);

        var textSlice = text.substring(localStart, localEnd);

        // Bi-directional affinity check at soft-hyphen slice points:
        final brokeAtSoftHyphen = textSlice.endsWith('\u00AD') ||
            (localEnd < nodeLen && text.startsWith('\u00AD', localEnd));
        if (brokeAtSoftHyphen) {
          if (textSlice.endsWith('\u00AD')) {
            textSlice = '${textSlice.substring(0, textSlice.length - 1)}\u2010';
          } else {
            textSlice = '$textSlice\u2010';
          }
        }
        if (localStart > 0 && text.startsWith('\u00AD', localStart - 1) && textSlice.startsWith('\u00AD')) {
          textSlice = textSlice.substring(1);
        } else if (localStart == 0 && textSlice.startsWith('\u00AD')) {
          textSlice = textSlice.substring(1);
        }

        buffer.write(const HtmlEscape().convert(textSlice));
        nodeStart = nodeEnd;
      } else if (child is dom.Element) {
        final childTag = child.localName?.toLowerCase() ?? 'span';

        // Custom first-line indent element: emit on Part 1 (startOffset == 0), omit on continuations
        if (childTag == 'p-indent' || childTag == 'indent') {
          if (startOffset == 0) {
            buffer.write(child.outerHtml);
          }
          continue;
        }

        // Void elements: <br> emits only within slice boundary
        if (childTag == 'br') {
          if (nodeStart >= startOffset && nodeStart < endOffset) {
            buffer.write('<br/>');
          }
          nodeStart += 1;
          continue;
        }

        // Void elements: <img>, <hr>
        if (childTag == 'img' || childTag == 'image' || childTag == 'hr') {
          if (nodeStart >= startOffset && nodeStart < endOffset) {
            buffer.write(child.outerHtml);
          }
          continue;
        }

        final childIsPre = isPre || childTag == 'pre';
        final int nodeLen = _measureNormalizedNodeLength(child, isPre: childIsPre);
        final int nodeEnd = nodeStart + nodeLen;

        if (nodeEnd <= startOffset) {
          nodeStart = nodeEnd;
          continue;
        }
        if (!isTerminalSlice && nodeStart >= endOffset) {
          break;
        }

        final localStart = (startOffset - nodeStart).clamp(0, nodeLen);
        final localEnd = isTerminalSlice
            ? nodeLen
            : (endOffset - nodeStart).clamp(localStart, nodeLen);

        final childAttrs = _serializeAttributes(child, stripId: false);
        final innerSlice = _sliceNodeInnerHtmlForRange(
          child,
          localStart,
          isTerminalSlice ? (1 << 30) : localEnd,
          isPre: childIsPre,
          rawTextLength: nodeLen,
        );
        buffer.write('<$childTag$childAttrs>$innerSlice</$childTag>');

        nodeStart = nodeEnd;
      }
    }

    return buffer.toString();
  }

  static TextAlign _parseTextAlign(String align) {
    switch (align.toLowerCase().trim()) {
      case 'left':
        return TextAlign.left;
      case 'right':
        return TextAlign.right;
      case 'center':
        return TextAlign.center;
      case 'justify':
        return TextAlign.justify;
      default:
        return TextAlign.left;
    }
  }

  static String _serializeAttributes(
    dom.Element el, {
    required bool stripId,
    bool stripClass = false,
  }) {
    if (el.attributes.isEmpty) return '';
    final parts = <String>[];
    el.attributes.forEach((key, value) {
      final k = key.toString().toLowerCase();
      if (stripId && k == 'id') return;
      if (stripClass && k == 'class') return;
      final escapedVal = const HtmlEscape(HtmlEscapeMode.attribute).convert(value);
      parts.add('$key="$escapedVal"');
    });
    return parts.isEmpty ? '' : ' ${parts.join(' ')}';
  }
}

class _BlockPart {
  final String html;
  final double height;
  final int charLength;

  const _BlockPart({
    required this.html,
    required this.height,
    required this.charLength,
  });
}
