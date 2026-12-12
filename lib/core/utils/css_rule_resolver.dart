import 'package:csslib/parser.dart' as cssparser;
import 'package:csslib/visitor.dart' as css;
import 'package:flutter/painting.dart';
import 'package:html/dom.dart' as dom;

class ResolvedCssRule {
  final double? textIndent;
  final String? textAlign;
  final FontWeight? fontWeight;
  final FontStyle? fontStyle;
  final double? marginLeft;
  final double? marginRight;
  final double? marginTop;
  final double? marginBottom;
  final double? paddingLeft;
  final double? paddingRight;
  final double? paddingTop;
  final double? paddingBottom;
  final double? fontSizeScale;
  final double? marginLeftEm;
  final double? marginRightEm;
  final double? marginTopEm;
  final double? marginBottomEm;
  final double? paddingLeftEm;
  final double? paddingRightEm;
  final double? paddingTopEm;
  final double? paddingBottomEm;
  final bool hasExplicitTopMargin;
  final bool hasExplicitBottomMargin;
  final bool isMarginLeftPercentage;
  final bool isMarginRightPercentage;
  final double? marginLeftPercentage;
  final double? marginRightPercentage;
  final bool isPaddingLeftPercentage;
  final bool isPaddingRightPercentage;
  final double? paddingLeftPercentage;
  final double? paddingRightPercentage;
  final double? explicitHeight;
  final double? explicitHeightEm;
  final double? borderTopWidth;
  final double? borderBottomWidth;

  const ResolvedCssRule({
    this.textIndent,
    this.textAlign,
    this.fontWeight,
    this.fontStyle,
    this.marginLeft,
    this.marginRight,
    this.marginTop,
    this.marginBottom,
    this.paddingLeft,
    this.paddingRight,
    this.paddingTop,
    this.paddingBottom,
    this.fontSizeScale,
    this.marginLeftEm,
    this.marginRightEm,
    this.marginTopEm,
    this.marginBottomEm,
    this.paddingLeftEm,
    this.paddingRightEm,
    this.paddingTopEm,
    this.paddingBottomEm,
    this.hasExplicitTopMargin = false,
    this.hasExplicitBottomMargin = false,
    this.isMarginLeftPercentage = false,
    this.isMarginRightPercentage = false,
    this.marginLeftPercentage,
    this.marginRightPercentage,
    this.isPaddingLeftPercentage = false,
    this.isPaddingRightPercentage = false,
    this.paddingLeftPercentage,
    this.paddingRightPercentage,
    this.explicitHeight,
    this.explicitHeightEm,
    this.borderTopWidth,
    this.borderBottomWidth,
  });

  ResolvedCssRule mergeWith(ResolvedCssRule other) {
    return ResolvedCssRule(
      textIndent: other.textIndent ?? textIndent,
      textAlign: other.textAlign ?? textAlign,
      fontWeight: other.fontWeight ?? fontWeight,
      fontStyle: other.fontStyle ?? fontStyle,
      marginLeft: other.marginLeft ?? marginLeft,
      marginRight: other.marginRight ?? marginRight,
      marginTop: other.marginTop ?? marginTop,
      marginBottom: other.marginBottom ?? marginBottom,
      paddingLeft: other.paddingLeft ?? paddingLeft,
      paddingRight: other.paddingRight ?? paddingRight,
      paddingTop: other.paddingTop ?? paddingTop,
      paddingBottom: other.paddingBottom ?? paddingBottom,
      fontSizeScale: other.fontSizeScale ?? fontSizeScale,
      marginLeftEm: other.marginLeftEm ?? marginLeftEm,
      marginRightEm: other.marginRightEm ?? marginRightEm,
      marginTopEm: other.marginTopEm ?? marginTopEm,
      marginBottomEm: other.marginBottomEm ?? marginBottomEm,
      paddingLeftEm: other.paddingLeftEm ?? paddingLeftEm,
      paddingRightEm: other.paddingRightEm ?? paddingRightEm,
      paddingTopEm: other.paddingTopEm ?? paddingTopEm,
      paddingBottomEm: other.paddingBottomEm ?? paddingBottomEm,
      hasExplicitTopMargin: other.hasExplicitTopMargin || hasExplicitTopMargin,
      hasExplicitBottomMargin: other.hasExplicitBottomMargin || hasExplicitBottomMargin,
      isMarginLeftPercentage: other.isMarginLeftPercentage || isMarginLeftPercentage,
      isMarginRightPercentage: other.isMarginRightPercentage || isMarginRightPercentage,
      marginLeftPercentage: other.marginLeftPercentage ?? marginLeftPercentage,
      marginRightPercentage: other.marginRightPercentage ?? marginRightPercentage,
      isPaddingLeftPercentage: other.isPaddingLeftPercentage || isPaddingLeftPercentage,
      isPaddingRightPercentage: other.isPaddingRightPercentage || isPaddingRightPercentage,
      paddingLeftPercentage: other.paddingLeftPercentage ?? paddingLeftPercentage,
      paddingRightPercentage: other.paddingRightPercentage ?? paddingRightPercentage,
      explicitHeight: other.explicitHeight ?? explicitHeight,
      explicitHeightEm: other.explicitHeightEm ?? explicitHeightEm,
      borderTopWidth: other.borderTopWidth ?? borderTopWidth,
      borderBottomWidth: other.borderBottomWidth ?? borderBottomWidth,
    );
  }
}

class CssRuleResolver {
  /// Parses raw CSS text into a lookup map of selector tokens to [ResolvedCssRule].
  static Map<String, ResolvedCssRule> parse(String cssContent, {double baseFontSize = 12.0}) {
    if (cssContent.trim().isEmpty) return const {};

    final rules = <String, ResolvedCssRule>{};
    try {
      final errors = <cssparser.Message>[];
      final styleSheet = cssparser.parse(cssContent, errors: errors);

      for (final topLevel in styleSheet.topLevels) {
        if (topLevel is! css.RuleSet) continue;

        final ruleSet = topLevel;
        double? textIndent;
        String? textAlign;
        FontWeight? fontWeight;
        FontStyle? fontStyle;
        double? marginLeft;
        double? marginRight;
        double? marginTop;
        double? marginBottom;
        double? paddingLeft;
        double? paddingRight;
        double? paddingTop;
        double? paddingBottom;
        double? fontSizeScale;
        double? marginLeftEm;
        double? marginRightEm;
        double? marginTopEm;
        double? marginBottomEm;
        double? paddingLeftEm;
        double? paddingRightEm;
        double? paddingTopEm;
        double? paddingBottomEm;
        bool hasExplicitTopMargin = false;
        bool hasExplicitBottomMargin = false;
        bool isMarginLeftPercentage = false;
        bool isMarginRightPercentage = false;
        double? marginLeftPercentage;
        double? marginRightPercentage;
        bool isPaddingLeftPercentage = false;
        bool isPaddingRightPercentage = false;
        double? paddingLeftPercentage;
        double? paddingRightPercentage;
        double? explicitHeight;
        double? explicitHeightEm;
        double? borderTopWidth;
        double? borderBottomWidth;

        for (final declaration in ruleSet.declarationGroup.declarations) {
          if (declaration is! css.Declaration) continue;
          final property = declaration.property.trim().toLowerCase();
          final expr = declaration.expression;
          if (expr == null) continue;

          switch (property) {
            case 'text-align':
              final val = expr.span?.text.trim().toLowerCase();
              if (val != null && {'left', 'right', 'center', 'justify'}.contains(val)) {
                textAlign = val;
              }
              break;

            case 'text-indent':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null) textIndent = val.pixels;
              break;

            case 'margin':
              final box = _resolveBoxTerms(expr, baseFontSize);
              if (box.top != null) {
                marginTop = box.top!.pixels;
                marginTopEm = box.top!.emValue;
                hasExplicitTopMargin = true;
              }
              if (box.bottom != null) {
                marginBottom = box.bottom!.pixels;
                marginBottomEm = box.bottom!.emValue;
                hasExplicitBottomMargin = true;
              }
              if (box.left != null) {
                if (box.left!.isPercentage) {
                  isMarginLeftPercentage = true;
                  marginLeftPercentage = box.left!.percentage;
                } else {
                  marginLeft = box.left!.pixels;
                  marginLeftEm = box.left!.emValue;
                }
              }
              if (box.right != null) {
                if (box.right!.isPercentage) {
                  isMarginRightPercentage = true;
                  marginRightPercentage = box.right!.percentage;
                } else {
                  marginRight = box.right!.pixels;
                  marginRightEm = box.right!.emValue;
                }
              }
              break;

            case 'padding':
              final box = _resolveBoxTerms(expr, baseFontSize);
              if (box.top != null) {
                paddingTop = box.top!.pixels;
                paddingTopEm = box.top!.emValue;
              }
              if (box.bottom != null) {
                paddingBottom = box.bottom!.pixels;
                paddingBottomEm = box.bottom!.emValue;
              }
              if (box.left != null) {
                if (box.left!.isPercentage) {
                  isPaddingLeftPercentage = true;
                  paddingLeftPercentage = box.left!.percentage;
                } else {
                  paddingLeft = box.left!.pixels;
                  paddingLeftEm = box.left!.emValue;
                }
              }
              if (box.right != null) {
                if (box.right!.isPercentage) {
                  isPaddingRightPercentage = true;
                  paddingRightPercentage = box.right!.percentage;
                } else {
                  paddingRight = box.right!.pixels;
                  paddingRightEm = box.right!.emValue;
                }
              }
              break;

            case 'margin-left':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null) {
                if (val.isPercentage) {
                  isMarginLeftPercentage = true;
                  marginLeftPercentage = val.percentage;
                } else {
                  marginLeft = val.pixels;
                  marginLeftEm = val.emValue;
                }
              }
              break;

            case 'margin-right':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null) {
                if (val.isPercentage) {
                  isMarginRightPercentage = true;
                  marginRightPercentage = val.percentage;
                } else {
                  marginRight = val.pixels;
                  marginRightEm = val.emValue;
                }
              }
              break;

            case 'margin-top':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null && !val.isPercentage) {
                marginTop = val.pixels;
                marginTopEm = val.emValue;
                hasExplicitTopMargin = true;
              }
              break;

            case 'margin-bottom':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null && !val.isPercentage) {
                marginBottom = val.pixels;
                marginBottomEm = val.emValue;
                hasExplicitBottomMargin = true;
              }
              break;

            case 'padding-left':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null) {
                if (val.isPercentage) {
                  isPaddingLeftPercentage = true;
                  paddingLeftPercentage = val.percentage;
                } else {
                  paddingLeft = val.pixels;
                  paddingLeftEm = val.emValue;
                }
              }
              break;

            case 'padding-right':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null) {
                if (val.isPercentage) {
                  isPaddingRightPercentage = true;
                  paddingRightPercentage = val.percentage;
                } else {
                  paddingRight = val.pixels;
                  paddingRightEm = val.emValue;
                }
              }
              break;

            case 'padding-top':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null && !val.isPercentage) {
                paddingTop = val.pixels;
                paddingTopEm = val.emValue;
              }
              break;

            case 'padding-bottom':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null && !val.isPercentage) {
                paddingBottom = val.pixels;
                paddingBottomEm = val.emValue;
              }
              break;

            case 'font-size':
              final scale = _resolveFontSizeScale(expr);
              if (scale != null) fontSizeScale = scale;
              break;

            case 'font-weight':
              final w = _resolveFontWeight(expr);
              if (w != null) fontWeight = w;
              break;

            case 'font-style':
              final s = _resolveFontStyle(expr);
              if (s != null) fontStyle = s;
              break;

            case 'height':
              final val = _resolveLengthOrPercent(expr, baseFontSize);
              if (val != null && !val.isPercentage) {
                explicitHeight = val.pixels;
                explicitHeightEm = val.emValue;
              }
              break;

            case 'border-top':
            case 'border-top-width':
              final val = _resolveBorderWidth(expr, baseFontSize);
              if (val != null) borderTopWidth = val;
              break;

            case 'border-bottom':
            case 'border-bottom-width':
              final val = _resolveBorderWidth(expr, baseFontSize);
              if (val != null) borderBottomWidth = val;
              break;
          }
        }

        final parsedRule = ResolvedCssRule(
          textIndent: textIndent,
          textAlign: textAlign,
          fontWeight: fontWeight,
          fontStyle: fontStyle,
          marginLeft: marginLeft,
          marginRight: marginRight,
          marginTop: marginTop,
          marginBottom: marginBottom,
          paddingLeft: paddingLeft,
          paddingRight: paddingRight,
          paddingTop: paddingTop,
          paddingBottom: paddingBottom,
          fontSizeScale: fontSizeScale,
          marginLeftEm: marginLeftEm,
          marginRightEm: marginRightEm,
          marginTopEm: marginTopEm,
          marginBottomEm: marginBottomEm,
          paddingLeftEm: paddingLeftEm,
          paddingRightEm: paddingRightEm,
          paddingTopEm: paddingTopEm,
          paddingBottomEm: paddingBottomEm,
          hasExplicitTopMargin: hasExplicitTopMargin,
          hasExplicitBottomMargin: hasExplicitBottomMargin,
          isMarginLeftPercentage: isMarginLeftPercentage,
          isMarginRightPercentage: isMarginRightPercentage,
          marginLeftPercentage: marginLeftPercentage,
          marginRightPercentage: marginRightPercentage,
          isPaddingLeftPercentage: isPaddingLeftPercentage,
          isPaddingRightPercentage: isPaddingRightPercentage,
          paddingLeftPercentage: paddingLeftPercentage,
          paddingRightPercentage: paddingRightPercentage,
          explicitHeight: explicitHeight,
          explicitHeightEm: explicitHeightEm,
          borderTopWidth: borderTopWidth,
          borderBottomWidth: borderBottomWidth,
        );

        // Index each selector in the selector group
        final selectorGroup = ruleSet.selectorGroup;
        if (selectorGroup == null) continue;

        for (final selector in selectorGroup.selectors) {
          final rawSel = selector.span?.text.trim().toLowerCase();
          if (rawSel == null || rawSel.isEmpty) continue;

          // Strip pseudo-classes (:first-child, ::first-letter, etc.)
          final cleanSel = rawSel.replaceAll(RegExp(r':{1,2}[a-zA-Z0-9_-]+(\([^)]*\))?'), '').trim();
          if (cleanSel.isEmpty) continue;

          // Normalize child combinators 'a > b' to 'a b'
          final normalizedSel = cleanSel.replaceAll(RegExp(r'\s*>\s*'), ' ').trim();

          // 1. Index under full normalized selector
          _addOrMergeRule(rules, normalizedSel, parsedRule);

          // 2. Extract trailing class or tag token (e.g. 'div.cepiv' -> '.cepiv', '.atx1 .ctag1' -> '.ctag1')
          final tokens = normalizedSel.split(RegExp(r'\s+'));
          final lastToken = tokens.last;
          if (lastToken != normalizedSel) {
            _addOrMergeRule(rules, lastToken, parsedRule);
          }

          // If last token has a class (e.g. 'div.cepiv'), also index under '.cepiv'
          final classDotIdx = lastToken.indexOf('.');
          if (classDotIdx > 0) {
            final pureClass = lastToken.substring(classDotIdx);
            _addOrMergeRule(rules, pureClass, parsedRule);
          }
        }
      }
    } catch (_) {
      // Graceful fallback on malformed CSS
    }

    return rules;
  }

  static void _addOrMergeRule(Map<String, ResolvedCssRule> map, String key, ResolvedCssRule rule) {
    final existing = map[key];
    if (existing != null) {
      map[key] = existing.mergeWith(rule);
    } else {
      map[key] = rule;
    }
  }

  /// Resolves the single merged [ResolvedCssRule] for a given element.
  static ResolvedCssRule? resolveRule(
    dom.Element el,
    Map<String, ResolvedCssRule> rules, {
    double baseFontSize = 12.0,
  }) {
    if (rules.isEmpty) return _parseInlineStyleOnly(el, baseFontSize: baseFontSize);

    ResolvedCssRule? merged;

    // 1. Tag name rule (e.g. 'p', 'div', 'h1')
    final tag = el.localName?.toLowerCase();
    if (tag != null && rules.containsKey(tag)) {
      merged = rules[tag];
    }

    // 2. Class-based rules (e.g. '.cepiv', 'div.cepiv')
    final classAttr = el.attributes['class'];
    if (classAttr != null && classAttr.trim().isNotEmpty) {
      for (final cls in classAttr.trim().split(RegExp(r'\s+'))) {
        final dotCls = '.$cls'.toLowerCase();
        final tagCls = tag != null ? '$tag$dotCls' : dotCls;

        if (rules.containsKey(tagCls)) {
          merged = merged != null ? merged.mergeWith(rules[tagCls]!) : rules[tagCls];
        }
        if (rules.containsKey(dotCls)) {
          merged = merged != null ? merged.mergeWith(rules[dotCls]!) : rules[dotCls];
        }
      }
    }

    // 3. ID-based rule
    final id = el.attributes['id'];
    if (id != null && id.trim().isNotEmpty) {
      final hashId = '#${id.trim().toLowerCase()}';
      if (rules.containsKey(hashId)) {
        merged = merged != null ? merged.mergeWith(rules[hashId]!) : rules[hashId];
      }
    }

    // 4. Inline style overrides (highest specificity)
    final inlineRule = _parseInlineStyleOnly(el, baseFontSize: baseFontSize);
    if (inlineRule != null) {
      merged = merged != null ? merged.mergeWith(inlineRule) : inlineRule;
    }

    return merged;
  }

  /// Resolves total lateral insets (left + right margins + paddings) in pixels,
  /// walking up ancestors to `<body>` to sum nested container margins (e.g. .atx1 > .ctag1).
  static double resolveLateralInsets(
    dom.Element el,
    Map<String, ResolvedCssRule> rules,
    double fontSize,
    double availableWidth, {
    List<dom.Element>? ancestors,
  }) {
    double total = 0.0;
    final visited = <dom.Element>{};
    dom.Element? curr = el;
    while (curr != null) {
      final tag = curr.localName?.toLowerCase();
      if (tag == 'body' || tag == 'html') break;
      visited.add(curr);

      final rule = resolveRule(curr, rules, baseFontSize: fontSize);
      if (rule != null) {
        final fontScale = rule.fontSizeScale ?? 1.0;
        final effectiveFontSize = fontSize * fontScale;

        double left = rule.marginLeftEm != null
            ? rule.marginLeftEm! * effectiveFontSize
            : (rule.marginLeft ?? 0.0);
        if (rule.isMarginLeftPercentage && rule.marginLeftPercentage != null) {
          left = rule.marginLeftPercentage! * availableWidth;
        }

        double right = rule.marginRightEm != null
            ? rule.marginRightEm! * effectiveFontSize
            : (rule.marginRight ?? 0.0);
        if (rule.isMarginRightPercentage && rule.marginRightPercentage != null) {
          right = rule.marginRightPercentage! * availableWidth;
        }

        double padLeft = rule.paddingLeftEm != null
            ? rule.paddingLeftEm! * effectiveFontSize
            : (rule.paddingLeft ?? 0.0);
        if (rule.isPaddingLeftPercentage && rule.paddingLeftPercentage != null) {
          padLeft = rule.paddingLeftPercentage! * availableWidth;
        }

        double padRight = rule.paddingRightEm != null
            ? rule.paddingRightEm! * effectiveFontSize
            : (rule.paddingRight ?? 0.0);
        if (rule.isPaddingRightPercentage && rule.paddingRightPercentage != null) {
          padRight = rule.paddingRightPercentage! * availableWidth;
        }

        total += (left + right + padLeft + padRight);
      }
      curr = curr.parent;
    }

    if (ancestors != null) {
      for (final anc in ancestors.reversed) {
        if (visited.contains(anc)) continue;
        final tag = anc.localName?.toLowerCase();
        if (tag == 'body' || tag == 'html') continue;
        visited.add(anc);

        final rule = resolveRule(anc, rules, baseFontSize: fontSize);
        if (rule != null) {
          final fontScale = rule.fontSizeScale ?? 1.0;
          final effectiveFontSize = fontSize * fontScale;

          double left = rule.marginLeftEm != null
              ? rule.marginLeftEm! * effectiveFontSize
              : (rule.marginLeft ?? 0.0);
          if (rule.isMarginLeftPercentage && rule.marginLeftPercentage != null) {
            left = rule.marginLeftPercentage! * availableWidth;
          }

          double right = rule.marginRightEm != null
              ? rule.marginRightEm! * effectiveFontSize
              : (rule.marginRight ?? 0.0);
          if (rule.isMarginRightPercentage && rule.marginRightPercentage != null) {
            right = rule.marginRightPercentage! * availableWidth;
          }

          double padLeft = rule.paddingLeftEm != null
              ? rule.paddingLeftEm! * effectiveFontSize
              : (rule.paddingLeft ?? 0.0);
          if (rule.isPaddingLeftPercentage && rule.paddingLeftPercentage != null) {
            padLeft = rule.paddingLeftPercentage! * availableWidth;
          }

          double padRight = rule.paddingRightEm != null
              ? rule.paddingRightEm! * effectiveFontSize
              : (rule.paddingRight ?? 0.0);
          if (rule.isPaddingRightPercentage && rule.paddingRightPercentage != null) {
            padRight = rule.paddingRightPercentage! * availableWidth;
          }

          total += (left + right + padLeft + padRight);
        }
      }
    }

    return total;
  }

  /// Resolves vertical margins (top and bottom) for a block element.
  static ({double top, double bottom, bool hasExplicitTop, bool hasExplicitBottom}) resolveVerticalMargins(
    dom.Element el,
    Map<String, ResolvedCssRule> rules, {
    double baseFontSize = 12.0,
  }) {
    final box = resolveVerticalBox(el, rules, baseFontSize: baseFontSize);
    return (
      top: box.marginTop,
      bottom: box.marginBottom,
      hasExplicitTop: box.hasExplicitTop,
      hasExplicitBottom: box.hasExplicitBottom,
    );
  }

  /// Resolves complete vertical box-model properties (margins, paddings, borders, explicit height)
  /// for a block element, evaluating both stylesheet rules and inline `style="..."` attributes.
  static ({
    double marginTop,
    double marginBottom,
    double paddingTop,
    double paddingBottom,
    double borderTop,
    double borderBottom,
    double? explicitHeight,
    bool hasExplicitTop,
    bool hasExplicitBottom,
  }) resolveVerticalBox(
    dom.Element el,
    Map<String, ResolvedCssRule> rules, {
    required double baseFontSize,
  }) {
    final rule = resolveRule(el, rules, baseFontSize: baseFontSize);
    if (rule == null) {
      return (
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
    }
    final fontScale = rule.fontSizeScale ?? 1.0;
    final effectiveFontSize = baseFontSize * fontScale;
    final marginEmBase = effectiveFontSize > baseFontSize ? effectiveFontSize : baseFontSize;

    final marginTop = rule.marginTopEm != null
        ? rule.marginTopEm! * marginEmBase
        : (rule.marginTop ?? 0.0);
    final marginBottom = rule.marginBottomEm != null
        ? rule.marginBottomEm! * marginEmBase
        : (rule.marginBottom ?? 0.0);
    final paddingTop = rule.paddingTopEm != null
        ? rule.paddingTopEm! * effectiveFontSize
        : (rule.paddingTop ?? 0.0);
    final paddingBottom = rule.paddingBottomEm != null
        ? rule.paddingBottomEm! * effectiveFontSize
        : (rule.paddingBottom ?? 0.0);
    final explicitHeight = rule.explicitHeightEm != null
        ? rule.explicitHeightEm! * effectiveFontSize
        : rule.explicitHeight;

    return (
      marginTop: marginTop,
      marginBottom: marginBottom,
      paddingTop: paddingTop,
      paddingBottom: paddingBottom,
      borderTop: rule.borderTopWidth ?? 0.0,
      borderBottom: rule.borderBottomWidth ?? 0.0,
      explicitHeight: explicitHeight,
      hasExplicitTop: rule.hasExplicitTopMargin,
      hasExplicitBottom: rule.hasExplicitBottomMargin,
    );
  }

  static ({double pixels, double? emValue, bool isPercentage, double percentage})? _parseInlineLengthToken(
    String token,
    double baseFontSize,
  ) {
    final cleaned = token.trim().toLowerCase();
    if (cleaned.isEmpty || cleaned == 'auto') return null;
    if (cleaned == '0') {
      return (pixels: 0.0, emValue: null, isPercentage: false, percentage: 0.0);
    }
    final match = RegExp(r'^([+-]?[\d.]+)(em|rem|px|pt|%)?$').firstMatch(cleaned);
    if (match == null) return null;
    final val = double.tryParse(match.group(1)!);
    if (val == null) return null;
    final unit = match.group(2) ?? 'px';
    if (unit == '%') {
      return (pixels: 0.0, emValue: null, isPercentage: true, percentage: val / 100.0);
    }
    if (unit == 'em' || unit == 'rem') {
      return (pixels: val * baseFontSize, emValue: val, isPercentage: false, percentage: 0.0);
    }
    if (unit == 'pt') {
      return (pixels: val * 1.333, emValue: null, isPercentage: false, percentage: 0.0);
    }
    return (pixels: val, emValue: null, isPercentage: false, percentage: 0.0);
  }

  static ({
    ({double pixels, double? emValue, bool isPercentage, double percentage})? top,
    ({double pixels, double? emValue, bool isPercentage, double percentage})? right,
    ({double pixels, double? emValue, bool isPercentage, double percentage})? bottom,
    ({double pixels, double? emValue, bool isPercentage, double percentage})? left,
  }) _parseInlineBoxShorthand(String rawValue, double baseFontSize) {
    final parts = rawValue.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final resolved = parts.map((p) => _parseInlineLengthToken(p, baseFontSize)).toList();
    if (resolved.isEmpty || resolved.every((e) => e == null)) {
      return (top: null, right: null, bottom: null, left: null);
    }
    if (resolved.length == 1) {
      final v = resolved[0];
      return (top: v, right: v, bottom: v, left: v);
    } else if (resolved.length == 2) {
      return (top: resolved[0], right: resolved[1], bottom: resolved[0], left: resolved[1]);
    } else if (resolved.length == 3) {
      return (top: resolved[0], right: resolved[1], bottom: resolved[2], left: resolved[1]);
    } else {
      return (top: resolved[0], right: resolved[1], bottom: resolved[2], left: resolved[3]);
    }
  }

  static ResolvedCssRule? _parseInlineStyleOnly(
    dom.Element el, {
    double baseFontSize = 12.0,
  }) {
    final style = el.attributes['style'];
    if (style == null || style.trim().isEmpty) return null;

    final lower = style.toLowerCase();
    String? textAlign;
    FontWeight? fontWeight;
    FontStyle? fontStyle;
    double? marginLeft;
    double? marginRight;
    double? marginTop;
    double? marginBottom;
    double? marginLeftEm;
    double? marginRightEm;
    double? marginTopEm;
    double? marginBottomEm;
    double? paddingTop;
    double? paddingBottom;
    double? paddingLeft;
    double? paddingRight;
    double? paddingTopEm;
    double? paddingBottomEm;
    double? paddingLeftEm;
    double? paddingRightEm;
    bool isMarginLeftPercentage = false;
    bool isMarginRightPercentage = false;
    double? marginLeftPercentage;
    double? marginRightPercentage;
    bool isPaddingLeftPercentage = false;
    bool isPaddingRightPercentage = false;
    double? paddingLeftPercentage;
    double? paddingRightPercentage;
    double? textIndent;
    double? explicitHeight;
    double? explicitHeightEm;
    double? borderTopWidth;
    double? borderBottomWidth;
    bool hasExplicitTopMargin = false;
    bool hasExplicitBottomMargin = false;

    if (lower.contains('text-align: center') || lower.contains('text-align:center')) {
      textAlign = 'center';
    } else if (lower.contains('text-align: right') || lower.contains('text-align:right')) {
      textAlign = 'right';
    } else if (lower.contains('text-align: justify') || lower.contains('text-align:justify')) {
      textAlign = 'justify';
    } else if (lower.contains('text-align: left') || lower.contains('text-align:left')) {
      textAlign = 'left';
    }

    if (lower.contains('text-indent: 0') || lower.contains('text-indent:0')) {
      textIndent = 0.0;
    }

    // Parse margin shorthand first so specific margin-* declarations override it
    final marginShorthandMatch = RegExp(r'(?:^|;)\s*margin\s*:\s*([^;]+)').firstMatch(lower);
    if (marginShorthandMatch != null) {
      final box = _parseInlineBoxShorthand(marginShorthandMatch.group(1)!, baseFontSize);
      if (box.top != null && !box.top!.isPercentage) {
        marginTop = box.top!.pixels;
        marginTopEm = box.top!.emValue;
        hasExplicitTopMargin = true;
      }
      if (box.bottom != null && !box.bottom!.isPercentage) {
        marginBottom = box.bottom!.pixels;
        marginBottomEm = box.bottom!.emValue;
        hasExplicitBottomMargin = true;
      }
      if (box.left != null) {
        if (box.left!.isPercentage) {
          isMarginLeftPercentage = true;
          marginLeftPercentage = box.left!.percentage;
        } else {
          marginLeft = box.left!.pixels;
          marginLeftEm = box.left!.emValue;
        }
      }
      if (box.right != null) {
        if (box.right!.isPercentage) {
          isMarginRightPercentage = true;
          marginRightPercentage = box.right!.percentage;
        } else {
          marginRight = box.right!.pixels;
          marginRightEm = box.right!.emValue;
        }
      }
    }

    // Parse padding shorthand first so specific padding-* declarations override it
    final paddingShorthandMatch = RegExp(r'(?:^|;)\s*padding\s*:\s*([^;]+)').firstMatch(lower);
    if (paddingShorthandMatch != null) {
      final box = _parseInlineBoxShorthand(paddingShorthandMatch.group(1)!, baseFontSize);
      if (box.top != null && !box.top!.isPercentage) {
        paddingTop = box.top!.pixels;
        paddingTopEm = box.top!.emValue;
      }
      if (box.bottom != null && !box.bottom!.isPercentage) {
        paddingBottom = box.bottom!.pixels;
        paddingBottomEm = box.bottom!.emValue;
      }
      if (box.left != null) {
        if (box.left!.isPercentage) {
          isPaddingLeftPercentage = true;
          paddingLeftPercentage = box.left!.percentage;
        } else {
          paddingLeft = box.left!.pixels;
          paddingLeftEm = box.left!.emValue;
        }
      }
      if (box.right != null) {
        if (box.right!.isPercentage) {
          isPaddingRightPercentage = true;
          paddingRightPercentage = box.right!.percentage;
        } else {
          paddingRight = box.right!.pixels;
          paddingRightEm = box.right!.emValue;
        }
      }
    }

    // Check margin-top
    final mtMatch = RegExp(r'margin-top\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (mtMatch != null) {
      final tok = _parseInlineLengthToken('${mtMatch.group(1)}${mtMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null && !tok.isPercentage) {
        hasExplicitTopMargin = true;
        marginTop = tok.pixels;
        marginTopEm = tok.emValue;
      }
    }

    // Check margin-bottom
    final mbMatch = RegExp(r'margin-bottom\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (mbMatch != null) {
      final tok = _parseInlineLengthToken('${mbMatch.group(1)}${mbMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null && !tok.isPercentage) {
        hasExplicitBottomMargin = true;
        marginBottom = tok.pixels;
        marginBottomEm = tok.emValue;
      }
    }

    final mlMatch = RegExp(r'margin-left\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (mlMatch != null) {
      final tok = _parseInlineLengthToken('${mlMatch.group(1)}${mlMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null) {
        if (tok.isPercentage) {
          isMarginLeftPercentage = true;
          marginLeftPercentage = tok.percentage;
        } else {
          isMarginLeftPercentage = false;
          marginLeft = tok.pixels;
          marginLeftEm = tok.emValue;
        }
      }
    }

    final mrMatch = RegExp(r'margin-right\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (mrMatch != null) {
      final tok = _parseInlineLengthToken('${mrMatch.group(1)}${mrMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null) {
        if (tok.isPercentage) {
          isMarginRightPercentage = true;
          marginRightPercentage = tok.percentage;
        } else {
          isMarginRightPercentage = false;
          marginRight = tok.pixels;
          marginRightEm = tok.emValue;
        }
      }
    }

    // Check padding-top / padding-bottom / padding-left / padding-right
    final ptMatch = RegExp(r'padding-top\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (ptMatch != null) {
      final tok = _parseInlineLengthToken('${ptMatch.group(1)}${ptMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null && !tok.isPercentage) {
        paddingTop = tok.pixels;
        paddingTopEm = tok.emValue;
      }
    }

    final pbMatch = RegExp(r'padding-bottom\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (pbMatch != null) {
      final tok = _parseInlineLengthToken('${pbMatch.group(1)}${pbMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null && !tok.isPercentage) {
        paddingBottom = tok.pixels;
        paddingBottomEm = tok.emValue;
      }
    }

    final plMatch = RegExp(r'padding-left\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (plMatch != null) {
      final tok = _parseInlineLengthToken('${plMatch.group(1)}${plMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null) {
        if (tok.isPercentage) {
          isPaddingLeftPercentage = true;
          paddingLeftPercentage = tok.percentage;
        } else {
          isPaddingLeftPercentage = false;
          paddingLeft = tok.pixels;
          paddingLeftEm = tok.emValue;
        }
      }
    }

    final prMatch = RegExp(r'padding-right\s*:\s*([+-]?[\d.]+)(em|rem|px|pt|%)?').firstMatch(lower);
    if (prMatch != null) {
      final tok = _parseInlineLengthToken('${prMatch.group(1)}${prMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null) {
        if (tok.isPercentage) {
          isPaddingRightPercentage = true;
          paddingRightPercentage = tok.percentage;
        } else {
          isPaddingRightPercentage = false;
          paddingRight = tok.pixels;
          paddingRightEm = tok.emValue;
        }
      }
    }

    // Check explicit height
    final hMatch = RegExp(r'(?:^|;)\s*height\s*:\s*([+-]?[\d.]+)(em|rem|px|pt)?').firstMatch(lower);
    if (hMatch != null) {
      final tok = _parseInlineLengthToken('${hMatch.group(1)}${hMatch.group(2) ?? 'px'}', baseFontSize);
      if (tok != null && !tok.isPercentage) {
        explicitHeight = tok.pixels;
        explicitHeightEm = tok.emValue;
      }
    }

    // Check border-top / border-bottom widths
    final btMatch = RegExp(r'border-top(?:-width)?\s*:\s*([^;]+)').firstMatch(lower);
    if (btMatch != null) {
      final wMatch = RegExp(r'([\d.]+)(px|pt|em|rem)?').firstMatch(btMatch.group(1)!);
      if (wMatch != null) {
        final tok = _parseInlineLengthToken('${wMatch.group(1)}${wMatch.group(2) ?? 'px'}', baseFontSize);
        if (tok != null && !tok.isPercentage) borderTopWidth = tok.pixels;
      }
    }
    final bbMatch = RegExp(r'border-bottom(?:-width)?\s*:\s*([^;]+)').firstMatch(lower);
    if (bbMatch != null) {
      final wMatch = RegExp(r'([\d.]+)(px|pt|em|rem)?').firstMatch(bbMatch.group(1)!);
      if (wMatch != null) {
        final tok = _parseInlineLengthToken('${wMatch.group(1)}${wMatch.group(2) ?? 'px'}', baseFontSize);
        if (tok != null && !tok.isPercentage) borderBottomWidth = tok.pixels;
      }
    }

    if (lower.contains('font-weight: bold') ||
        lower.contains('font-weight:bold') ||
        lower.contains('font-weight: 700') ||
        lower.contains('font-weight:700')) {
      fontWeight = FontWeight.bold;
    } else if (lower.contains('font-weight: normal') ||
        lower.contains('font-weight:normal') ||
        lower.contains('font-weight: 400') ||
        lower.contains('font-weight:400')) {
      fontWeight = FontWeight.normal;
    }

    if (lower.contains('font-style: italic') ||
        lower.contains('font-style:italic') ||
        lower.contains('font-style: oblique') ||
        lower.contains('font-style:oblique')) {
      fontStyle = FontStyle.italic;
    } else if (lower.contains('font-style: normal') ||
        lower.contains('font-style:normal')) {
      fontStyle = FontStyle.normal;
    }

    double? fontSizeScale;
    final fsMatch = RegExp(r'font-size\s*:\s*([^;]+)').firstMatch(lower);
    if (fsMatch != null) {
      final raw = fsMatch.group(1)!.trim();
      final numMatch = RegExp(r'^([\d.]+)(%|em|rem|px|pt)?').firstMatch(raw);
      if (numMatch != null) {
        final val = double.tryParse(numMatch.group(1)!);
        final unit = numMatch.group(2) ?? '';
        if (val != null) {
          if (unit == '%') {
            fontSizeScale = (val / 100.0).clamp(0.5, 3.0);
          } else if (unit == 'em' || unit == 'rem') {
            fontSizeScale = val.clamp(0.5, 3.0);
          } else if (unit == 'px') {
            fontSizeScale = (val / 16.0).clamp(0.5, 3.0);
          } else if (unit == 'pt') {
            fontSizeScale = (val * 1.333 / 16.0).clamp(0.5, 3.0);
          } else {
            fontSizeScale = val.clamp(0.5, 3.0);
          }
        }
      }
    }

    return ResolvedCssRule(
      textAlign: textAlign,
      fontWeight: fontWeight,
      fontStyle: fontStyle,
      fontSizeScale: fontSizeScale,
      marginLeft: marginLeft,
      marginRight: marginRight,
      marginTop: marginTop,
      marginBottom: marginBottom,
      paddingLeft: paddingLeft,
      paddingRight: paddingRight,
      paddingTop: paddingTop,
      paddingBottom: paddingBottom,
      marginLeftEm: marginLeftEm,
      marginRightEm: marginRightEm,
      marginTopEm: marginTopEm,
      marginBottomEm: marginBottomEm,
      paddingLeftEm: paddingLeftEm,
      paddingRightEm: paddingRightEm,
      paddingTopEm: paddingTopEm,
      paddingBottomEm: paddingBottomEm,
      isMarginLeftPercentage: isMarginLeftPercentage,
      isMarginRightPercentage: isMarginRightPercentage,
      marginLeftPercentage: marginLeftPercentage,
      marginRightPercentage: marginRightPercentage,
      isPaddingLeftPercentage: isPaddingLeftPercentage,
      isPaddingRightPercentage: isPaddingRightPercentage,
      paddingLeftPercentage: paddingLeftPercentage,
      paddingRightPercentage: paddingRightPercentage,
      textIndent: textIndent,
      hasExplicitTopMargin: hasExplicitTopMargin,
      hasExplicitBottomMargin: hasExplicitBottomMargin,
      explicitHeight: explicitHeight,
      explicitHeightEm: explicitHeightEm,
      borderTopWidth: borderTopWidth,
      borderBottomWidth: borderBottomWidth,
    );
  }

  static ({
    ({double pixels, bool isPercentage, double percentage, double? emValue})? top,
    ({double pixels, bool isPercentage, double percentage, double? emValue})? right,
    ({double pixels, bool isPercentage, double percentage, double? emValue})? bottom,
    ({double pixels, bool isPercentage, double percentage, double? emValue})? left,
  }) _resolveBoxTerms(css.Expression expr, double baseFontSize) {
    List<css.Expression> terms = [];
    if (expr is css.Expressions) {
      terms = expr.expressions;
    } else {
      terms = [expr];
    }

    final resolved = <({double pixels, bool isPercentage, double percentage, double? emValue})>[];
    for (final t in terms) {
      final r = _resolveLengthOrPercent(t, baseFontSize);
      if (r != null) resolved.add(r);
    }

    if (resolved.isEmpty) {
      return (top: null, right: null, bottom: null, left: null);
    }

    if (resolved.length == 1) {
      final v = resolved[0];
      return (top: v, right: v, bottom: v, left: v);
    } else if (resolved.length == 2) {
      final tb = resolved[0];
      final lr = resolved[1];
      return (top: tb, right: lr, bottom: tb, left: lr);
    } else if (resolved.length == 3) {
      final t = resolved[0];
      final lr = resolved[1];
      final b = resolved[2];
      return (top: t, right: lr, bottom: b, left: lr);
    } else {
      final t = resolved[0];
      final r = resolved[1];
      final b = resolved[2];
      final l = resolved[3];
      return (top: t, right: r, bottom: b, left: l);
    }
  }

  static ({double pixels, bool isPercentage, double percentage, double? emValue})? _resolveLengthOrPercent(
    css.Expression expr,
    double baseFontSize,
  ) {
    css.Expression target = expr;
    if (expr is css.Expressions && expr.expressions.isNotEmpty) {
      target = expr.expressions.first;
    }

    if (target is css.PercentageTerm) {
      final v = target.value;
      if (v is num) {
        return (pixels: 0.0, isPercentage: true, percentage: v.toDouble() / 100.0, emValue: null);
      }
    }

    if (target is css.EmTerm || target is css.RemTerm) {
      final v = (target as dynamic).value;
      if (v is num) {
        final em = v.toDouble();
        return (pixels: em * baseFontSize, isPercentage: false, percentage: 0.0, emValue: em);
      }
    }

    final text = target.span?.text.trim().toLowerCase();
    if (text == null || text.isEmpty) return null;

    final match = RegExp(r'^([+-]?[\d.]+)(em|rem|px|pt|%)?$').firstMatch(text);
    if (match == null) return null;

    final val = double.tryParse(match.group(1)!);
    if (val == null) return null;

    final unit = match.group(2) ?? 'px';
    if (unit == '%') {
      return (pixels: 0.0, isPercentage: true, percentage: val / 100.0, emValue: null);
    }

    double px = val;
    double? emValue;
    switch (unit) {
      case 'em':
      case 'rem':
        emValue = val;
        px = val * baseFontSize;
        break;
      case 'pt':
        px = val * 1.333;
        break;
      case 'px':
      default:
        px = val;
        break;
    }

    return (pixels: px, isPercentage: false, percentage: 0.0, emValue: emValue);
  }

  /// Rewrites CSS font-size keywords and fixed px/pt declarations into clamped relative em multipliers.
  static String normalizeCssFontSizes(String declarations) {
    if (!declarations.toLowerCase().contains('font-size')) return declarations;

    return declarations.replaceAllMapped(
      RegExp(r'font-size\s*:\s*([^;!}]+)', caseSensitive: false),
      (match) {
        final rawVal = match.group(1)!.trim().toLowerCase();
        final normalized = _convertFontSizeToEm(rawVal);
        return normalized != null ? 'font-size: $normalized' : match.group(0)!;
      },
    );
  }

  static String? _convertFontSizeToEm(String rawVal) {
    switch (rawVal) {
      case 'xx-small':
        return '0.70em';
      case 'x-small':
        return '0.82em';
      case 'small':
        return '0.90em';
      case 'medium':
        return '1.0em';
      case 'large':
        return '1.20em';
      case 'x-large':
        return '1.45em';
      case 'xx-large':
        return '1.75em';
    }

    final match = RegExp(r'^([+-]?[\d.]+)(px|pt|em|rem|%)?$').firstMatch(rawVal);
    if (match != null) {
      final numVal = double.tryParse(match.group(1)!);
      final unit = match.group(2) ?? 'px';
      if (numVal != null) {
        if (unit == 'px') {
          final em = (numVal / 16.0).clamp(0.70, 2.0);
          return '${em.toStringAsFixed(3)}em';
        } else if (unit == 'pt') {
          final em = (numVal * 1.333 / 16.0).clamp(0.70, 2.0);
          return '${em.toStringAsFixed(3)}em';
        } else if (unit == 'em' || unit == 'rem') {
          final em = numVal.clamp(0.70, 2.0);
          return '${em.toStringAsFixed(3)}em';
        } else if (unit == '%') {
          final em = (numVal / 100.0).clamp(0.70, 2.0);
          return '${em.toStringAsFixed(3)}em';
        }
      }
    }
    return null;
  }

  static double? _resolveFontSizeScale(css.Expression expr) {
    css.Expression target = expr;
    if (expr is css.Expressions && expr.expressions.isNotEmpty) {
      target = expr.expressions.first;
    }

    if (target is css.EmTerm) {
      final v = target.value;
      if (v is num) return v.toDouble().clamp(0.70, 2.0);
    }
    if (target is css.RemTerm) {
      final v = target.value;
      if (v is num) return v.toDouble().clamp(0.70, 2.0);
    }
    if (target is css.PercentageTerm) {
      final v = target.value;
      if (v is num) return (v.toDouble() / 100.0).clamp(0.70, 2.0);
    }
    if (target is css.LengthTerm) {
      final v = target.value;
      if (v is num) {
        final spanText = target.span?.text.trim().toLowerCase() ?? '';
        if (spanText.endsWith('pt')) {
          return (v.toDouble() * 1.333 / 16.0).clamp(0.70, 2.0);
        } else {
          return (v.toDouble() / 16.0).clamp(0.70, 2.0);
        }
      }
    }

    final text = target.span?.text.trim().toLowerCase();
    if (text == null || text.isEmpty) return null;

    switch (text) {
      case 'xx-small':
        return 0.70;
      case 'x-small':
        return 0.82;
      case 'small':
        return 0.90;
      case 'medium':
        return 1.0;
      case 'large':
        return 1.20;
      case 'x-large':
        return 1.45;
      case 'xx-large':
        return 1.75;
    }

    final match = RegExp(r'^([+-]?[\d.]+)(em|rem|%|px|pt)?$').firstMatch(text);
    if (match != null) {
      final val = double.tryParse(match.group(1)!);
      if (val != null) {
        final unit = match.group(2);
        if (unit == '%') return (val / 100.0).clamp(0.70, 2.0);
        if (unit == 'em' || unit == 'rem') return val.clamp(0.70, 2.0);
        if (unit == 'px') return (val / 16.0).clamp(0.70, 2.0);
        if (unit == 'pt') return (val * 1.333 / 16.0).clamp(0.70, 2.0);
        if (val >= 0.5 && val <= 3.0) return val.clamp(0.70, 2.0);
      }
    }

    return null;
  }

  static FontWeight? _resolveFontWeight(css.Expression expr) {
    css.Expression target = expr;
    if (expr is css.Expressions && expr.expressions.isNotEmpty) {
      target = expr.expressions.first;
    }
    final text = target.span?.text.trim().toLowerCase();
    if (text == null || text.isEmpty) return null;
    if (text == 'bold' || text == 'bolder' || text == '700' || text == '800' || text == '900') {
      return FontWeight.bold;
    }
    if (text == 'normal' || text == 'lighter' || text == '400' || text == '300' || text == '200' || text == '100') {
      return FontWeight.normal;
    }
    return null;
  }

  static FontStyle? _resolveFontStyle(css.Expression expr) {
    css.Expression target = expr;
    if (expr is css.Expressions && expr.expressions.isNotEmpty) {
      target = expr.expressions.first;
    }
    final text = target.span?.text.trim().toLowerCase();
    if (text == null || text.isEmpty) return null;
    if (text == 'italic' || text == 'oblique') {
      return FontStyle.italic;
    }
    if (text == 'normal') {
      return FontStyle.normal;
    }
    return null;
  }

  static double? _resolveBorderWidth(css.Expression expr, double baseFontSize) {
    List<css.Expression> terms = [];
    if (expr is css.Expressions) {
      terms = expr.expressions;
    } else {
      terms = [expr];
    }
    for (final t in terms) {
      final r = _resolveLengthOrPercent(t, baseFontSize);
      if (r != null && !r.isPercentage) return r.pixels;
    }
    return null;
  }
}
