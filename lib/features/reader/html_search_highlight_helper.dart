import 'dart:collection';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:ferrous/core/utils/dom_text_utils.dart';

class _DomNodeSpan {
  final int nodeIndex;
  final int rawStart;
  final int rawEnd;
  final bool isActive;
  final bool isAnchor;

  const _DomNodeSpan({
    required this.nodeIndex,
    required this.rawStart,
    required this.rawEnd,
    required this.isActive,
    required this.isAnchor,
  });
}

class _Occurrence {
  final int normStart;
  final int normEnd;
  final int approxDomOffset;

  const _Occurrence({
    required this.normStart,
    required this.normEnd,
    required this.approxDomOffset,
  });
}

/// Injects `<search-match>` and `<search-match-active>` inline tags into a
/// single formatted `PageSlice` or continuous chunk HTML string.
///
/// Handles matches spanning inline tags (`<em>`, `<b>`, `<annotation-highlight>`)
/// and hyphenated words (`\u00AD`), smart quotes, and dashes without altering
/// pagination caches (`SafeScreenPaginator._cache` or `_chunkCache`).
class HtmlSearchHighlightHelper {
  HtmlSearchHighlightHelper._();

  static const String passiveTag = 'search-match';
  static const String activeTag = 'search-match-active';
  static const int _maxCacheEntries = 12;

  static final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  static void clearCache() {
    _cache.clear();
  }

  static String _normalizeQuery(String query) {
    final buf = StringBuffer();
    var inWhitespace = false;
    for (final rune in query.runes) {
      if (rune == 0x200B || rune == 0xFFFC || rune == 0xFFFD || rune == 0x00AD) {
        continue;
      }
      final ch = String.fromCharCode(rune);
      final isSpace = rune == 0x00A0 ||
          rune == 0x2003 ||
          rune == 0x3000 ||
          rune <= 0x20 ||
          ch.trim().isEmpty;
      if (isSpace) {
        if (buf.isEmpty || inWhitespace) continue;
        buf.write(' ');
        inWhitespace = true;
        continue;
      }
      buf.write(_mapChar(rune, ch));
      inWhitespace = false;
    }
    var out = buf.toString();
    if (out.endsWith(' ')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  static String _mapChar(int rune, String original) {
    switch (rune) {
      case 0x2018:
      case 0x2019:
        return "'";
      case 0x201C:
      case 0x201D:
        return '"';
      case 0x2010:
      case 0x2011:
      case 0x2012:
      case 0x2013:
      case 0x2014:
        return '-';
      default:
        return original.toLowerCase();
    }
  }

  /// Injects `<search-match>` around every occurrence of [query] inside [html],
  /// promoting the occurrence closest to [activeLocalStart] (if provided) to
  /// `<search-match-active>`.
  static String buildHighlightedHtml({
    required String html,
    required String query,
    int? activeLocalStart,
  }) {
    if (html.isEmpty) return html;
    final needle = _normalizeQuery(query);
    if (needle.isEmpty) return html;

    final cacheKey =
        '${needle.length}:$needle:${activeLocalStart ?? -1}:${html.length}:${html.hashCode}';
    final cached = _cache.remove(cacheKey);
    if (cached != null) {
      _cache[cacheKey] = cached;
      return cached;
    }

    final result = _injectTags(
      html: html,
      needle: needle,
      activeLocalStart: activeLocalStart,
    );

    _cache[cacheKey] = result;
    if (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return result;
  }

  static String _injectTags({
    required String html,
    required String needle,
    int? activeLocalStart,
  }) {
    final document = html_parser.parse(html);
    final root = document.body ?? document.documentElement;
    if (root == null) return html;

    final textNodes = DomTextUtils.collectTextNodes(root);
    if (textNodes.isEmpty) return html;

    final normBuf = StringBuffer();
    final normNodeIdx = <int>[];
    final normRawStart = <int>[];
    final normRawEnd = <int>[];
    final normDomOffset = <int>[];

    var domCursor = 0;
    var lastWasSpace = false;

    for (var nIdx = 0; nIdx < textNodes.length; nIdx++) {
      final node = textNodes[nIdx];
      final data = node.data;
      final isSeparator = node.parent == null;

      if (isSeparator) {
        if (!lastWasSpace && normBuf.isNotEmpty) {
          normBuf.write(' ');
          normNodeIdx.add(-1);
          normRawStart.add(0);
          normRawEnd.add(0);
          normDomOffset.add(domCursor);
          lastWasSpace = true;
        }
        domCursor += data.length;
        continue;
      }

      var i = 0;
      var inLeadingIndent = true;
      while (i < data.length) {
        final codeUnit = data.codeUnitAt(i);
        int rune = codeUnit;
        var charLen = 1;
        if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF && i + 1 < data.length) {
          final low = data.codeUnitAt(i + 1);
          if (low >= 0xDC00 && low <= 0xDFFF) {
            rune = 0x10000 + ((codeUnit - 0xD800) << 10) + (low - 0xDC00);
            charLen = 2;
          }
        }

        if (inLeadingIndent && (rune == 0x2003 || rune == 0x00A0)) {
          i += charLen;
          domCursor += charLen;
          continue;
        }
        inLeadingIndent = false;

        // Skip soft hyphens, zero-width spaces, and continuation hyphens without breaking words.
        if (rune == 0x00AD || rune == 0x200B || rune == 0xFFFC || rune == 0xFFFD) {
          i += charLen;
          continue;
        }

        final original = data.substring(i, i + charLen);
        final isSpace = rune == 0x00A0 ||
            rune == 0x2003 ||
            rune == 0x3000 ||
            rune <= 0x20 ||
            original.trim().isEmpty;

        if (isSpace) {
          if (!lastWasSpace && normBuf.isNotEmpty) {
            normBuf.write(' ');
            normNodeIdx.add(nIdx);
            normRawStart.add(i);
            normRawEnd.add(i + charLen);
            normDomOffset.add(domCursor);
            lastWasSpace = true;
          }
          i += charLen;
          domCursor += charLen;
          continue;
        }

        final mapped = _mapChar(rune, original);
        normBuf.write(mapped);
        for (var k = 0; k < mapped.length; k++) {
          normNodeIdx.add(nIdx);
          normRawStart.add(i);
          normRawEnd.add(i + charLen);
          normDomOffset.add(domCursor);
        }
        lastWasSpace = false;
        i += charLen;
        domCursor += charLen;
      }
    }

    final haystack = normBuf.toString();
    if (haystack.length < needle.length) return html;

    final occurrences = <_Occurrence>[];
    var cursor = 0;
    while (cursor <= haystack.length - needle.length) {
      final idx = haystack.indexOf(needle, cursor);
      if (idx < 0) break;
      occurrences.add(_Occurrence(
        normStart: idx,
        normEnd: idx + needle.length,
        approxDomOffset: normDomOffset[idx],
      ));
      cursor = idx + needle.length;
    }

    if (occurrences.isEmpty) return html;

    int activeOccurrenceIdx = -1;
    if (activeLocalStart != null) {
      var bestDist = 1 << 30;
      for (var o = 0; o < occurrences.length; o++) {
        final dist = (occurrences[o].approxDomOffset - activeLocalStart).abs();
        if (dist < bestDist) {
          bestDist = dist;
          activeOccurrenceIdx = o;
        }
      }
    }

    final spansByNode = <int, List<_DomNodeSpan>>{};
    for (var o = 0; o < occurrences.length; o++) {
      final occ = occurrences[o];
      final isActive = o == activeOccurrenceIdx;
      var anchorPlaced = false;

      var pos = occ.normStart;
      while (pos < occ.normEnd) {
        final nIdx = normNodeIdx[pos];
        if (nIdx < 0) {
          pos++;
          continue;
        }
        final segStart = normRawStart[pos];
        var segEnd = normRawEnd[pos];
        pos++;
        while (pos < occ.normEnd && normNodeIdx[pos] == nIdx) {
          if (normRawEnd[pos] > segEnd) {
            segEnd = normRawEnd[pos];
          }
          pos++;
        }
        final list = spansByNode.putIfAbsent(nIdx, () => <_DomNodeSpan>[]);
        list.add(_DomNodeSpan(
          nodeIndex: nIdx,
          rawStart: segStart,
          rawEnd: segEnd,
          isActive: isActive,
          isAnchor: isActive && !anchorPlaced,
        ));
        if (isActive && !anchorPlaced) {
          anchorPlaced = true;
        }
      }
    }

    if (spansByNode.isEmpty) return html;

    // Apply splits in reverse order within each text node so indices remain valid.
    for (final entry in spansByNode.entries) {
      final node = textNodes[entry.key];
      final parent = node.parent;
      if (parent == null) continue;
      final data = node.data;
      final spans = entry.value..sort((a, b) => a.rawStart.compareTo(b.rawStart));

      final fragment = dom.DocumentFragment();
      var cursorIdx = 0;
      for (final span in spans) {
        final safeStart = span.rawStart.clamp(cursorIdx, data.length);
        final safeEnd = span.rawEnd.clamp(safeStart, data.length);
        if (safeStart > cursorIdx) {
          fragment.append(dom.Text(data.substring(cursorIdx, safeStart)));
        }
        if (safeEnd > safeStart) {
          final el = dom.Element.tag(span.isActive ? activeTag : passiveTag);
          if (span.isAnchor) {
            el.attributes['data-anchor'] = '1';
          }
          el.append(dom.Text(data.substring(safeStart, safeEnd)));
          fragment.append(el);
        }
        cursorIdx = safeEnd;
      }
      if (cursorIdx < data.length) {
        fragment.append(dom.Text(data.substring(cursorIdx)));
      }
      node.replaceWith(fragment);
    }

    final hasHeadContent = document.head != null && document.head!.nodes.isNotEmpty;
    final hasDocEnvelope =
        html.contains(RegExp(r'<!doctype|<html|<head', caseSensitive: false));

    if (hasHeadContent || hasDocEnvelope) {
      return document.outerHtml;
    }

    return root.outerHtml;
  }
}
