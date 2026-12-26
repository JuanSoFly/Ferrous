import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/reader/html_search_highlight_helper.dart';

/// Layout-metric-invariant inline `TagExtension` for Find in Chapter results.
///
/// Mirrors [TtsHighlightExtension]: changes only `backgroundColor`, `color`,
/// and `decoration` so line wrapping and pagination remain strictly identical.
class SearchHighlightExtension {
  SearchHighlightExtension._();

  static const Color activeBackgroundStandard = Color(0xFFFFCA28);
  static const Color activeForegroundStandard = Color(0xFF1A1A18);

  static TextStyle resolveStyle(
    TextStyle baseStyle, {
    required bool isActive,
    required Color primaryColor,
    required bool isEInk,
    AppAmbianceTheme? ambiance,
  }) {
    final bool effectiveEInk = isEInk || (ambiance?.isEInk ?? false);
    if (effectiveEInk) {
      if (isActive) {
        return baseStyle.copyWith(
          backgroundColor: EInkTokens.carbonInk,
          color: EInkTokens.paperSurface,
        );
      }
      return baseStyle.copyWith(
        backgroundColor: EInkTokens.halftoneHighlight,
        color: EInkTokens.carbonInk,
      );
    }

    if (ambiance != null) {
      final hl = ambiance.highlights;
      if (isActive) {
        return baseStyle.copyWith(
          backgroundColor: hl.activeSearchBg,
          color: hl.activeSearchFg,
          decoration: TextDecoration.underline,
          decorationColor: hl.activeSearchFg,
          decorationThickness: 1.5,
        );
      }
      return baseStyle.copyWith(
        backgroundColor: hl.passiveSearchBg,
        color: hl.passiveSearchFg ?? baseStyle.color,
      );
    }

    if (isActive) {
      return baseStyle.copyWith(
        backgroundColor: activeBackgroundStandard.withValues(alpha: 0.72),
        color: activeForegroundStandard,
        decoration: TextDecoration.underline,
        decorationColor: activeForegroundStandard,
        decorationThickness: 1.5,
      );
    }
    return baseStyle.copyWith(
      backgroundColor: primaryColor.withValues(alpha: 0.22),
    );
  }

  static TagExtension build({
    required ChapterSearchController? searchController,
    required bool isPaged,
    required Color primaryColor,
    required bool isEInk,
    AppAmbianceTheme? ambiance,
  }) {
    return TagExtension.inline(
      tagsToExtend: {
        HtmlSearchHighlightHelper.passiveTag,
        HtmlSearchHighlightHelper.activeTag,
      },
      builder: (ctx) {
        final isActive = ctx.elementName == HtmlSearchHighlightHelper.activeTag;
        final baseStyle = ctx.style?.generateTextStyle() ?? const TextStyle();
        final resolvedStyle = resolveStyle(
          baseStyle,
          isActive: isActive,
          primaryColor: primaryColor,
          isEInk: isEInk,
          ambiance: ambiance,
        );

        InlineSpan recolor(InlineSpan span) {
          if (span is TextSpan) {
            final merged = span.style != null
                ? span.style!.copyWith(
                    backgroundColor: resolvedStyle.backgroundColor,
                    color: resolvedStyle.color ?? span.style!.color,
                    decoration: resolvedStyle.decoration,
                    decorationColor: resolvedStyle.decorationColor,
                    decorationThickness: resolvedStyle.decorationThickness,
                  )
                : resolvedStyle;
            return TextSpan(
              text: span.text,
              children: span.children?.map(recolor).toList(),
              style: merged,
              recognizer: span.recognizer,
              semanticsLabel: span.semanticsLabel,
            );
          }
          return span;
        }

        final contentSpan =
            (ctx.inlineSpanChildren != null && ctx.inlineSpanChildren!.isNotEmpty)
                ? TextSpan(
                    children: ctx.inlineSpanChildren!.map(recolor).toList(),
                    style: resolvedStyle,
                  )
                : TextSpan(
                    text: ctx.node.text ?? '',
                    style: resolvedStyle,
                  );

        final wantsAnchor = isActive &&
            !isPaged &&
            searchController != null &&
            !searchController.activeKeyAssigned &&
            (ctx.attributes['data-anchor'] == '1' ||
                !ctx.attributes.containsKey('data-anchor'));

        if (wantsAnchor) {
          searchController.activeKeyAssigned = true;
          return TextSpan(
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: SizedBox(
                  key: searchController.activeMatchKey,
                  width: 0,
                  height: 1,
                ),
              ),
              contentSpan,
            ],
          );
        }

        return contentSpan;
      },
    );
  }
}
