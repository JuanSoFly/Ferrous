import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:ferrous/core/utils/reader_font_helper.dart';
import 'package:ferrous/core/utils/reader_typography_metrics.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/features/reader/html_search_highlight_helper.dart';

typedef ResolvedFontData = ({
  String? fontFamily,
  List<String> fontFamilyFallback,
  FontWeight fontWeight,
});

/// Shared viewport dimensions and padding contract used identically by
/// SafeScreenPaginator, all paged viewers, and all content viewers.
class PagedViewportMetrics {
  final double availableWidth;
  final double availableHeight;
  final EdgeInsets outerPadding;
  final double innerHorizontalMargin;
  final double verticalPadding;

  const PagedViewportMetrics({
    required this.availableWidth,
    required this.availableHeight,
    required this.outerPadding,
    required this.innerHorizontalMargin,
    required this.verticalPadding,
  });

  factory PagedViewportMetrics.compute(
    BoxConstraints constraints,
    ReaderThemeConfig config,
  ) {
    return PagedViewportMetrics.computeFromSize(
      Size(constraints.maxWidth, constraints.maxHeight),
      config,
    );
  }

  factory PagedViewportMetrics.computeFromSize(
    Size size,
    ReaderThemeConfig config,
  ) {
    final innerHorizontalMargin = config.pageMargins ? 16.0 : 0.0;
    final outerHorizontalPadding = size.width < 360.0 ? 12.0 : 16.0;
    final verticalPadding = config.pageMargins ? 16.0 : 10.0;

    final totalHorizontal = (outerHorizontalPadding + innerHorizontalMargin) * 2.0;
    final totalVertical = verticalPadding * 2.0;

    final availWidth = (size.width - totalHorizontal).clamp(50.0, size.width);
    final availHeight = (size.height - totalVertical).clamp(50.0, size.height);

    return PagedViewportMetrics(
      availableWidth: availWidth,
      availableHeight: availHeight,
      outerPadding: EdgeInsets.symmetric(
        horizontal: outerHorizontalPadding,
        vertical: verticalPadding,
      ),
      innerHorizontalMargin: innerHorizontalMargin,
      verticalPadding: verticalPadding,
    );
  }
}

/// Shared CSS stylesheet and flutter_html Style contract for EPUB, MOBI, and TXT.
/// Ensures SafeScreenPaginator's box-model assumptions match flutter_html 100%.
class PagedHtmlStyleContract {
  static const double blockquoteSingleSideInset = 24.0;
  static const double blockquoteHorizontalInset = 48.0;
  static const double listLeftPadding = 24.0;
  static const double listItemBottomMargin = 4.0;
  static const double hrBoxHeight = 18.0;
  static const double imageVerticalChrome = 40.0;

  /// Applies deterministic paged CSS rules with correct cascade ordering:
  /// 1. Base tag defaults (html, body, p, div, blockquote, h1-h6, pre, code, ul, ol, li, hr)
  /// 2. Publisher CSS (when [usePublisherStyles] is true, with normalized font sizes)
  /// 3. Ferrous paged invariants (.ferrous-prose, .page-continuation, .ferrous-prose-split-tail, .ferrous-page-last-block)
  static String applyPagedStyles(
    String html, {
    required bool usePublisherStyles,
    required double paragraphSpacing,
    String? textAlign,
    double? fontSize,
    double? lineHeight,
    String? fontFamily,
  }) {
    final cleanHtml = html
        .replaceAllMapped(
          RegExp(r'(<body\b[^>]*>)\s+', caseSensitive: false),
          (m) => m[1]!,
        )
        .replaceAllMapped(
          RegExp(r'\s+(</body>)', caseSensitive: false),
          (m) => m[1]!,
        )
        .replaceAllMapped(
          RegExp(
            r'(</(?:p|div|h[1-6]|blockquote|li|ul|ol|table|tr|td|th)>)\s+(<(?:p|div|h[1-6]|blockquote|li|ul|ol|table|tr|td|th))',
            caseSensitive: false,
          ),
          (m) => '${m[1]}${m[2]}',
        );

    final spacingPx = paragraphSpacing.toStringAsFixed(1);
    final alignRule = (textAlign != null && textAlign.isNotEmpty)
        ? 'text-align: $textAlign !important;'
        : '';

    final baseDefaults = '''
html, body {
  margin: 0px !important;
  padding: 0px !important;
}
article, section, main {
  margin: 0px !important;
  padding: 0px !important;
}
p {
  margin-top: 0px;
  margin-bottom: ${spacingPx}px;
}
blockquote {
  margin-top: 0px;
  margin-bottom: ${spacingPx}px;
  margin-left: ${blockquoteSingleSideInset.toStringAsFixed(0)}px;
  margin-right: ${blockquoteSingleSideInset.toStringAsFixed(0)}px;
}
ul, ol {
  margin-top: 0px !important;
  margin-bottom: ${spacingPx}px !important;
  padding-left: ${listLeftPadding.toStringAsFixed(0)}px !important;
}
li {
  margin-top: 0px !important;
  margin-bottom: ${listItemBottomMargin.toStringAsFixed(0)}px !important;
  padding: 0px !important;
}
pre {
  margin-top: 0px !important;
  margin-bottom: ${spacingPx}px !important;
  padding: 0px !important;
  font-family: monospace;
}
code {
  font-family: monospace;
}
h1, h2, h3, h4, h5, h6 {
  margin-top: 0px;
  margin-bottom: ${spacingPx}px;
}
hr {
  margin-top: 8px !important;
  margin-bottom: 8px !important;
}
table {
  border-collapse: collapse;
  margin-top: 8px;
  margin-bottom: ${spacingPx}px;
}
th, td {
  padding: 6px 8px;
  text-align: left;
  vertical-align: top;
  text-indent: 0px !important;
}
th p, td p {
  margin-top: 0px !important;
  margin-bottom: 4px !important;
  text-align: left;
  text-indent: 0px !important;
}
th p:last-child, td p:last-child {
  margin-bottom: 0px !important;
}
caption {
  font-weight: 600;
  text-align: left;
  margin-bottom: 6px;
}
''';

    final ferrousInvariants = '''
.ferrous-prose {
  margin-top: 0px !important;
  margin-bottom: ${spacingPx}px !important;
  $alignRule
}
.page-continuation {
  text-indent: 0px !important;
  margin-top: 0px !important;
}
.ferrous-prose-split-tail {
  margin-bottom: 0px !important;
}
.ferrous-page-last-block {
  margin-bottom: 0px !important;
}
''';

    final publisherPagedOverrides = '''
div, p, blockquote, section, article {
  margin-top: 0px !important;
}
$ferrousInvariants
''';

    final stylePattern = RegExp(
      r'<style\b[^>]*\bid=["\x27]epub-publisher-styles["\x27][^>]*>([\s\S]*?)<\/style>',
      caseSensitive: false,
    );

    if (!cleanHtml.contains('id="epub-publisher-styles"') &&
        !cleanHtml.contains("id='epub-publisher-styles'")) {
      final injected =
          '<style type="text/css" id="epub-publisher-styles">$baseDefaults\n$ferrousInvariants</style>';
      if (cleanHtml.contains('</head>')) {
        return cleanHtml.replaceFirst('</head>', '$injected</head>');
      }
      return '$injected$cleanHtml';
    }

    return cleanHtml.replaceFirstMapped(stylePattern, (m) {
      if (!usePublisherStyles) {
        return '<style type="text/css" id="epub-publisher-styles">$baseDefaults\n$ferrousInvariants</style>';
      }
      var existingStyles = m.group(1) ?? '';
      // Strip font-family from body and line-height so the user's selected reader font and line-height are respected
      existingStyles = existingStyles
          .replaceAllMapped(
            RegExp(r'(body\s*\{[^}]*?)font-family\s*:\s*[^;]+;', caseSensitive: false),
            (match) => match.group(1)!,
          )
          .replaceAll(
            RegExp(r'line-height\s*:\s*[^;]+;', caseSensitive: false),
            '',
          );
      if (fontSize != null && fontSize > 0) {
        existingStyles = existingStyles
            .replaceAllMapped(
              RegExp(r'font-size\s*:\s*([0-9.]+)\s*em\b', caseSensitive: false),
              (match) {
                final emVal = double.tryParse(match.group(1)!) ?? 1.0;
                final pxVal = (emVal * fontSize).toStringAsFixed(2);
                return 'font-size: ${pxVal}px';
              },
            )
            .replaceAllMapped(
              RegExp(r'font-size\s*:\s*([0-9.]+)\s*rem\b', caseSensitive: false),
              (match) {
                final remVal = double.tryParse(match.group(1)!) ?? 1.0;
                final pxVal = (remVal * fontSize).toStringAsFixed(2);
                return 'font-size: ${pxVal}px';
              },
            )
            .replaceAllMapped(
              RegExp(r'font-size\s*:\s*([0-9.]+)\s*%\b', caseSensitive: false),
              (match) {
                final pctVal = double.tryParse(match.group(1)!) ?? 100.0;
                final pxVal = (pctVal / 100.0 * fontSize).toStringAsFixed(2);
                return 'font-size: ${pxVal}px';
              },
            )
            .replaceAllMapped(
              RegExp(r'font-size\s*:\s*([0-9.]+)\s*pt\b', caseSensitive: false),
              (match) {
                final ptVal = double.tryParse(match.group(1)!) ?? 12.0;
                final pxVal = ((ptVal * 1.333 / 16.0) * fontSize)
                    .clamp(fontSize * 0.70, fontSize * 2.0)
                    .toStringAsFixed(2);
                return 'font-size: ${pxVal}px';
              },
            );
      }
      return '<style type="text/css" id="epub-publisher-styles">$baseDefaults\n$existingStyles\n$publisherPagedOverrides</style>';
    });
  }

  /// Builds the shared `Map<String, Style>` overrides for `Html(style: ...)`
  /// across EPUB, MOBI, and TXT viewers.
  /// Places `.ferrous-prose-split-tail` and `.ferrous-page-last-block` LAST
  /// so flutter_html never overrides `margin-bottom: 0` with tag-level margins.
  static Map<String, Style> buildHtmlStyleMap({
    required ReaderThemeConfig themeConfig,
    required ResolvedFontData fontData,
    required ResolvedFontData boldFontData,
    required Color effectiveTextColor,
    required Color linkColor,
    required bool isEInk,
    required bool isPaged,
    bool forcePlainParagraphMargin = false,
  }) {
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

    final pagedOnlyMargin = isPaged
        ? Margins.only(top: 0.0, bottom: themeConfig.paragraphSpacing)
        : Margins.only(bottom: themeConfig.paragraphSpacing);

    // When publisher styles are on, SafeScreenPaginator measures heading
    // font sizes and blockquote margins from publisher CSS. Hardcoding them
    // here would override that CSS in flutter_html, so defer to the
    // stylesheet (base defaults + publisher CSS); flutter_html builtins
    // match headingScale when publisher CSS is silent on headings.
    final deferToPublisherCss = themeConfig.usePublisherStyles;

    final bgClear = isEInk ? Colors.transparent : null;

    return {
      "html": Style(
        padding: HtmlPaddings.zero,
        margin: Margins.zero,
      ),
      "body": Style(
        fontSize: FontSize(themeConfig.fontSize),
        lineHeight: LineHeight(themeConfig.lineHeight),
        fontFamily: fontData.fontFamily,
        fontFamilyFallback: fontData.fontFamilyFallback,
        fontWeight: fontData.fontWeight,
        textAlign: parseTextAlign(themeConfig.textAlign),
        letterSpacing: themeConfig.wordSpacing,
        color: effectiveTextColor,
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
      "a": Style(color: linkColor),
      "tts-highlight": Style(
        backgroundColor: Colors.transparent,
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
      ),
      "p": Style(
        margin: forcePlainParagraphMargin ? pagedOnlyMargin : null,
        textAlign: forcePlainParagraphMargin ? parseTextAlign(themeConfig.textAlign) : null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "div": Style(
        margin: forcePlainParagraphMargin ? (isPaged ? Margins.zero : pagedOnlyMargin) : null,
        padding: HtmlPaddings.zero,
        textAlign: forcePlainParagraphMargin ? parseTextAlign(themeConfig.textAlign) : null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "section": Style(margin: Margins.zero, padding: HtmlPaddings.zero),
      "article": Style(margin: Margins.zero, padding: HtmlPaddings.zero),
      "main": Style(margin: Margins.zero, padding: HtmlPaddings.zero),
      "span": Style(
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h1": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h1')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h2": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h2')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h3": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h3')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h4": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h4')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h5": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h5')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "h6": Style(
        fontSize: deferToPublisherCss ? null : FontSize(themeConfig.fontSize * ReaderTypographyMetrics.headingScale('h6')),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: deferToPublisherCss ? null : pagedOnlyMargin,
        textAlign: null,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "blockquote": Style(
        margin: (deferToPublisherCss || !isPaged)
            ? null
            : Margins.only(
                top: 0.0,
                bottom: themeConfig.paragraphSpacing,
                left: blockquoteSingleSideInset,
                right: blockquoteSingleSideInset,
              ),
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "pre": Style(
        fontFamily: "monospace",
        fontFamilyFallback: const ["monospace"],
        fontSize: FontSize(themeConfig.fontSize),
        lineHeight: LineHeight(themeConfig.lineHeight),
        margin: pagedOnlyMargin,
        padding: HtmlPaddings.zero,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "ul": Style(
        margin: pagedOnlyMargin,
        padding: HtmlPaddings.only(left: listLeftPadding),
      ),
      "ol": Style(
        margin: pagedOnlyMargin,
        padding: HtmlPaddings.only(left: listLeftPadding),
      ),
      "li": Style(
        margin: Margins.only(bottom: listItemBottomMargin),
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "hr": Style(
        margin: Margins.only(top: 8.0, bottom: 8.0),
      ),
      "img": Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        display: Display.block,
        margin: Margins.only(bottom: 24.0),
      ),
      "image": Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        display: Display.block,
        margin: Margins.only(bottom: 24.0),
      ),
      "svg": Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        display: Display.block,
        margin: Margins.only(bottom: 24.0),
      ),
      "figure": Style(
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
        display: Display.block,
      ),
      "table": Style(
        margin: Margins.only(top: 0.0, bottom: themeConfig.paragraphSpacing),
        padding: HtmlPaddings.zero,
        display: Display.block,
        backgroundColor: bgClear,
      ),
      "caption": Style(
        fontSize: FontSize((themeConfig.fontSize * 0.85).clamp(11.0, themeConfig.fontSize)),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        margin: Margins.only(bottom: 6.0),
        textAlign: TextAlign.left,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "th": Style(
        fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
        lineHeight: LineHeight(1.32),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        padding: HtmlPaddings.symmetric(horizontal: 10.0, vertical: 7.0),
        textAlign: TextAlign.left,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "td": Style(
        fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
        lineHeight: LineHeight(1.32),
        padding: HtmlPaddings.symmetric(horizontal: 10.0, vertical: 7.0),
        textAlign: TextAlign.left,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "td p": Style(
        margin: Margins.only(top: 0.0, bottom: 4.0),
        padding: HtmlPaddings.zero,
        textAlign: TextAlign.left,
        fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
        lineHeight: LineHeight(1.32),
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      "th p": Style(
        margin: Margins.only(top: 0.0, bottom: 4.0),
        padding: HtmlPaddings.zero,
        textAlign: TextAlign.left,
        fontSize: FontSize((themeConfig.fontSize * 0.88).clamp(11.0, themeConfig.fontSize)),
        lineHeight: LineHeight(1.32),
        fontFamily: boldFontData.fontFamily,
        fontFamilyFallback: boldFontData.fontFamilyFallback,
        fontWeight: boldFontData.fontWeight,
        color: effectiveTextColor,
        backgroundColor: bgClear,
      ),
      ".ferrous-prose-split-tail": Style(
        margin: Margins.only(bottom: 0.0),
      ),
      ".ferrous-page-last-block": Style(
        margin: Margins.only(bottom: 0.0),
      ),
    };
  }

  /// Recursively builds an [InlineSpan] tree for `<page-split-tail>` elements,
  /// preserving nested `<b>`, `<i>`, `<code>`, `<small>`, `<sub>`, `<sup>`, `<big>`,
  /// and `<span>` styling while applying [effectiveStyle.wordSpacing].
  static InlineSpan buildPageSplitTailInlineSpan(
    dom.Node rootNode,
    TextStyle effectiveStyle,
    ReaderThemeConfig themeConfig, {
    TextStyle Function(TextStyle baseStyle)? resolveTtsHighlightStyle,
    TextStyle Function(TextStyle baseStyle, {required bool isActive})?
        resolveSearchHighlightStyle,
  }) {
    InlineSpan walk(dom.Node n, TextStyle style) {
      if (n is dom.Text) {
        return TextSpan(text: n.data, style: style);
      }
      if (n is dom.Element) {
        final tag = n.localName?.toLowerCase() ?? '';
        var nextStyle = style;
        final baseSize = style.fontSize ?? themeConfig.fontSize;
        if (tag == 'b' || tag == 'strong') {
          final boldFont = ReaderFontHelper.resolveBoldFont(
            themeConfig.fontFamily,
            themeConfig.fontWeight,
          );
          nextStyle = nextStyle.copyWith(
            fontFamily: boldFont.fontFamily,
            fontFamilyFallback: boldFont.fontFamilyFallback,
            fontWeight: boldFont.fontWeight,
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
        } else if (tag == 'tts-highlight' && resolveTtsHighlightStyle != null) {
          nextStyle = resolveTtsHighlightStyle(nextStyle);
        } else if ((tag == HtmlSearchHighlightHelper.passiveTag ||
                tag == HtmlSearchHighlightHelper.activeTag) &&
            resolveSearchHighlightStyle != null) {
          nextStyle = resolveSearchHighlightStyle(
            nextStyle,
            isActive: tag == HtmlSearchHighlightHelper.activeTag,
          );
        } else if (tag == 'br') {
          return TextSpan(text: '\n', style: nextStyle);
        }

        if (n.nodes.isEmpty) {
          return TextSpan(text: n.text, style: nextStyle);
        }
        return TextSpan(
          children: n.nodes.map((c) => walk(c, nextStyle)).toList(),
          style: nextStyle,
        );
      }
      return TextSpan(text: n.text ?? '', style: style);
    }

    if (rootNode.nodes.isEmpty ||
        (rootNode.nodes.length == 1 && rootNode.nodes.first is dom.Text)) {
      return TextSpan(
        text: rootNode.text ?? '',
        style: effectiveStyle,
      );
    }
    return TextSpan(
      children: rootNode.nodes.map((c) => walk(c, effectiveStyle)).toList(),
      style: effectiveStyle,
    );
  }
}
