import 'dart:math' as math;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:ferrous/core/utils/dom_text_utils.dart';
import 'package:ferrous/features/reader/html_tts_highlight_helper.dart';

class _SentenceTextNodeInfo {
  final dom.Text node;
  final String nodeText;
  final List<int> cleanToProcessed;
  final String cleanText;
  final int nodeStart;
  final int nodeEnd;
  final int indentLen;
  final bool isBlockSeparator;

  _SentenceTextNodeInfo({
    required this.node,
    required this.nodeText,
    required this.cleanToProcessed,
    required this.cleanText,
    required this.nodeStart,
    required this.nodeEnd,
    required this.indentLen,
    required this.isBlockSeparator,
  });

  int get cleanStartOffset => nodeStart + indentLen;
}

/// Standalone HTML DOM helper for sentence-level TTS highlighting.
///
/// Wraps every text-node slice overlapping the resolved sentence range in
/// `<tts-highlight>` tags in reverse order so inline markup (`<em>`, `<b>`,
/// `<a>`, `<annotation-highlight>`, etc.) and document envelopes are preserved
/// without mutating [HtmlTtsHighlightHelper].
class HtmlTtsSentenceHighlightHelper {
  static final RegExp _wordCharRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);

  static bool _isWordChar(String char) => _wordCharRegex.hasMatch(char);

  static String _normalizeText(String s) {
    final buf = StringBuffer();
    bool lastWasSpace = false;
    for (var i = 0; i < s.length; i++) {
      final cu = s.codeUnitAt(i);
      if (cu == 0x00AD || cu == 0x200B || cu == 0x2010) {
        continue;
      }
      final ch = s[i];
      if (cu <= 0x20 || cu == 0x00A0 || cu == 0x2003 || cu == 0x3000) {
        if (!lastWasSpace && buf.isNotEmpty) {
          buf.write(' ');
          lastWasSpace = true;
        }
      } else {
        lastWasSpace = false;
        if (ch == '’' || ch == '‘') {
          buf.write('\'');
        } else if (ch == '“' || ch == '”') {
          buf.write('"');
        } else {
          buf.write(ch);
        }
      }
    }
    return buf.toString();
  }

  /// Injects `<tts-highlight>` around every text-node slice belonging to the
  /// active sentence in [html].
  static String buildSentenceHighlightedHtml({
    required String html,
    required String sentenceText,
    required int sentenceLocalStart,
    required int sentenceLocalEnd,
    int? wordOffsetInSentence,
    int? minForwardDomOffset,
    void Function(int matchedDomStart)? onMatchedSentenceDomStart,
  }) {
    if (sentenceText.trim().isEmpty) return html;

    final document = html_parser.parse(html);
    final root = document.body ?? document.documentElement;
    if (root == null) return html;

    final textNodes = DomTextUtils.collectTextNodes(root);
    if (textNodes.isEmpty) return html;

    final nodeInfos = <_SentenceTextNodeInfo>[];
    var offset = 0;
    for (final node in textNodes) {
      final nodeText = node.data;
      final isSeparator = node.parent == null;

      final cleanToProcessed = <int>[];
      int processedIdx = 0;
      int indentLen = 0;

      // Skip leading paragraph indent characters (em-spaces U+2003 or non-breaking spaces U+00A0)
      while (processedIdx < nodeText.length) {
        final cu = nodeText.codeUnitAt(processedIdx);
        if (cu == 0x2003 || cu == 0x00A0) {
          processedIdx++;
          indentLen++;
        } else {
          break;
        }
      }

      while (processedIdx < nodeText.length) {
        final codeUnit = nodeText.codeUnitAt(processedIdx);
        // Skip soft hyphens, zero-width spaces, and SafeScreenPaginator continuation hyphens
        if (codeUnit == 0x00AD || codeUnit == 0x200B || codeUnit == 0x2010) {
          processedIdx++;
          continue;
        }
        cleanToProcessed.add(processedIdx);
        processedIdx++;
      }

      final nodeStart = offset;
      final rawEquivalentLen = cleanToProcessed.length + indentLen;
      final nodeEnd = offset + rawEquivalentLen;
      offset = nodeEnd;

      final cleanText = cleanToProcessed.map((i) => nodeText[i]).join();
      nodeInfos.add(_SentenceTextNodeInfo(
        node: node,
        nodeText: nodeText,
        cleanToProcessed: cleanToProcessed,
        cleanText: cleanText,
        nodeStart: nodeStart,
        nodeEnd: nodeEnd,
        indentLen: indentLen,
        isBlockSeparator: isSeparator,
      ));
    }

    final totalDomLen = nodeInfos.isNotEmpty ? nodeInfos.last.nodeEnd : 0;
    if (totalDomLen <= 0) return html;

    // Build flat normalized representation with DOM offset & block-separator flags
    final flatNormBuffer = StringBuffer();
    final normIdxToDomOffset = <int>[];
    final normIdxIsBlockSep = <bool>[];
    bool lastWasSpace = false;

    for (final info in nodeInfos) {
      if (info.isBlockSeparator) {
        if (flatNormBuffer.isNotEmpty) {
          if (!lastWasSpace) {
            flatNormBuffer.write(' ');
            normIdxToDomOffset.add(info.nodeStart);
            normIdxIsBlockSep.add(true);
            lastWasSpace = true;
          } else if (normIdxIsBlockSep.isNotEmpty) {
            normIdxIsBlockSep[normIdxIsBlockSep.length - 1] = true;
          }
        }
        continue;
      }

      final cleanText = info.cleanText;
      for (var j = 0; j < cleanText.length; j++) {
        final cu = cleanText.codeUnitAt(j);
        final ch = cleanText[j];
        final domOffset = info.cleanStartOffset + j;

        if (cu <= 0x20 || cu == 0x00A0 || cu == 0x2003 || cu == 0x3000) {
          if (!lastWasSpace && flatNormBuffer.isNotEmpty) {
            flatNormBuffer.write(' ');
            normIdxToDomOffset.add(domOffset);
            normIdxIsBlockSep.add(false);
            lastWasSpace = true;
          }
        } else {
          lastWasSpace = false;
          if (ch == '’' || ch == '‘') {
            flatNormBuffer.write('\'');
          } else if (ch == '“' || ch == '”') {
            flatNormBuffer.write('"');
          } else {
            flatNormBuffer.write(ch);
          }
          normIdxToDomOffset.add(domOffset);
          normIdxIsBlockSep.add(false);
        }
      }
    }

    final flatNorm = flatNormBuffer.toString();
    if (flatNorm.isEmpty || normIdxToDomOffset.isEmpty) return html;

    final resolved = _resolveSentenceBounds(
      nodeInfos: nodeInfos,
      flatNorm: flatNorm,
      normIdxToDomOffset: normIdxToDomOffset,
      normIdxIsBlockSep: normIdxIsBlockSep,
      totalDomLen: totalDomLen,
      sentenceText: sentenceText,
      sentenceLocalStart: sentenceLocalStart,
      sentenceLocalEnd: sentenceLocalEnd,
      wordOffsetInSentence: wordOffsetInSentence,
      minForwardDomOffset: minForwardDomOffset,
    );

    if (resolved == null || resolved.end <= resolved.start) return html;

    final domStart = resolved.start;
    final domEnd = resolved.end;

    // Collect all non-separator text nodes overlapping [domStart, domEnd)
    final overlapping = <_SentenceTextNodeInfo>[];
    for (final info in nodeInfos) {
      if (info.isBlockSeparator || info.cleanToProcessed.isEmpty) continue;
      if (info.node.parent == null) continue;
      if (info.nodeEnd > domStart && info.cleanStartOffset < domEnd) {
        overlapping.add(info);
      }
    }

    if (overlapping.isEmpty) return html;

    // Splice in reverse order so sibling indices never shift
    bool modified = false;
    for (var i = overlapping.length - 1; i >= 0; i--) {
      final info = overlapping[i];
      final cleanToProcessed = info.cleanToProcessed;
      final nodeText = info.nodeText;

      final nodeCleanStart =
          (domStart - info.cleanStartOffset).clamp(0, cleanToProcessed.length);
      final nodeCleanEnd =
          (domEnd - info.cleanStartOffset).clamp(0, cleanToProcessed.length);

      if (nodeCleanStart >= nodeCleanEnd) continue;

      final localStart = cleanToProcessed[nodeCleanStart];
      final localEnd = nodeCleanEnd < cleanToProcessed.length
          ? cleanToProcessed[nodeCleanEnd]
          : nodeText.length;

      if (localStart >= localEnd) continue;

      final parent = info.node.parent;
      if (parent == null) continue;
      final index = parent.nodes.indexOf(info.node);
      if (index < 0) continue;

      final before = nodeText.substring(0, localStart);
      final mid = nodeText.substring(localStart, localEnd);
      final after = nodeText.substring(localEnd);

      final newNodes = <dom.Node>[];
      if (before.isNotEmpty) newNodes.add(dom.Text(before));
      if (mid.isNotEmpty) {
        final mark = dom.Element.tag(HtmlTtsHighlightHelper.ttsHighlightTag);
        mark.append(dom.Text(mid));
        newNodes.add(mark);
      }
      if (after.isNotEmpty) newNodes.add(dom.Text(after));

      parent.nodes.removeAt(index);
      parent.nodes.insertAll(index, newNodes);
      modified = true;
    }

    if (!modified) return html;

    if (!resolved.isFallback) {
      onMatchedSentenceDomStart?.call(domStart);
    }

    final hasHeadContent =
        document.head != null && document.head!.nodes.isNotEmpty;
    final hasDocEnvelope =
        html.contains(RegExp(r'<!doctype|<html|<head', caseSensitive: false));

    if (hasHeadContent || hasDocEnvelope) {
      return document.outerHtml;
    }

    return root.outerHtml;
  }

  static ({int start, int end, bool isFallback})? _resolveSentenceBounds({
    required List<_SentenceTextNodeInfo> nodeInfos,
    required String flatNorm,
    required List<int> normIdxToDomOffset,
    required List<bool> normIdxIsBlockSep,
    required int totalDomLen,
    required String sentenceText,
    required int sentenceLocalStart,
    required int sentenceLocalEnd,
    int? wordOffsetInSentence,
    int? minForwardDomOffset,
  }) {
    final normSentence = _normalizeText(sentenceText).toLowerCase().trim();
    if (normSentence.isEmpty) return null;

    final flatLower = flatNorm.toLowerCase();

    // Case 1: Exact sentence match search
    final occurrences = <int>[];
    var sIdx = 0;
    while (sIdx < flatLower.length) {
      final idx = flatLower.indexOf(normSentence, sIdx);
      if (idx < 0) break;
      occurrences.add(idx);
      sIdx = idx + 1;
    }

    if (occurrences.isNotEmpty) {
      int bestIdx = -1;
      int bestCost = 1 << 30;
      int bestDist = 1 << 30;

      for (final occ in occurrences) {
        final domStart = normIdxToDomOffset[occ];
        final endNormIdx = occ + normSentence.length - 1;
        final domEnd = endNormIdx < normIdxToDomOffset.length
            ? normIdxToDomOffset[endNormIdx] + 1
            : totalDomLen;

        final dist = (domStart - sentenceLocalStart).abs();
        final penalty =
            (minForwardDomOffset != null && domEnd < minForwardDomOffset)
                ? 120
                : 0;
        final cost = dist + penalty;

        if (cost < bestCost || (cost == bestCost && dist < bestDist)) {
          bestCost = cost;
          bestDist = dist;
          bestIdx = occ;
        }
      }

      if (bestIdx >= 0) {
        final domStart = normIdxToDomOffset[bestIdx];
        final endNormIdx = bestIdx + normSentence.length - 1;
        final domEnd = endNormIdx < normIdxToDomOffset.length
            ? normIdxToDomOffset[endNormIdx] + 1
            : totalDomLen;
        return (start: domStart, end: domEnd, isFallback: false);
      }
    }

    // Case 2: Previous-page split (sentenceLocalStart < 0)
    if (sentenceLocalStart < 0) {
      for (var len = normSentence.length; len >= 8; len--) {
        final suffix = normSentence.substring(normSentence.length - len);
        final idx = flatLower.indexOf(suffix);
        if (idx >= 0 && idx <= 30) {
          final domStart = normIdxToDomOffset[idx];
          final endNormIdx = idx + suffix.length - 1;
          final domEnd = endNormIdx < normIdxToDomOffset.length
              ? normIdxToDomOffset[endNormIdx] + 1
              : totalDomLen;
          return (start: domStart, end: domEnd, isFallback: false);
        }
      }

      // Short-tail guard (len >= 3) strictly anchored at idx == 0 with trailing boundary
      final maxShortLen = math.min(normSentence.length, 7);
      // Prefer word-boundary-aligned suffixes first, then allow mid-word hyphenation tails
      for (final requireWordBoundaryStart in [true, false]) {
        for (var len = maxShortLen; len >= 3; len--) {
          final suffixStart = normSentence.length - len;
          if (requireWordBoundaryStart &&
              suffixStart > 0 &&
              _isWordChar(normSentence[suffixStart - 1])) {
            continue;
          }
          final suffix = normSentence.substring(suffixStart);
          if (suffix.startsWith(' ')) continue;
          if (flatLower.startsWith(suffix)) {
            final endIdx = suffix.length;
            final hasTrailingBoundary =
                endIdx >= flatLower.length || !_isWordChar(flatLower[endIdx]);
            if (hasTrailingBoundary) {
              final domStart = normIdxToDomOffset[0];
              final endNormIdx = suffix.length - 1;
              final domEnd = endNormIdx < normIdxToDomOffset.length
                  ? normIdxToDomOffset[endNormIdx] + 1
                  : totalDomLen;
              return (start: domStart, end: domEnd, isFallback: false);
            }
          }
        }
      }
    }

    // Case 3: Next-page split (sentenceLocalEnd > totalDomLen)
    if (sentenceLocalEnd > totalDomLen) {
      for (var len = normSentence.length; len >= 8; len--) {
        final prefix = normSentence.substring(0, len);
        final idx = flatLower.lastIndexOf(prefix);
        if (idx >= 0) {
          final domStart = normIdxToDomOffset[idx];
          if ((domStart - sentenceLocalStart).abs() < 120) {
            return (start: domStart, end: totalDomLen, isFallback: false);
          }
        }
      }

      // Short-head guard (len >= 3) strictly ending at the end of flatLower (ignoring trailing block space)
      var effectiveFlatEnd = flatLower.length;
      while (effectiveFlatEnd > 0 && flatLower[effectiveFlatEnd - 1] == ' ') {
        effectiveFlatEnd--;
      }
      final maxShortLen = math.min(normSentence.length, 7);
      for (var len = maxShortLen; len >= 3; len--) {
        final prefix = normSentence.substring(0, len);
        if (prefix.endsWith(' ')) continue;
        final idx = effectiveFlatEnd - len;
        if (idx >= 0 && flatLower.substring(idx, effectiveFlatEnd) == prefix) {
          final hasLeadingBoundary =
              idx == 0 || !_isWordChar(flatLower[idx - 1]);
          if (hasLeadingBoundary) {
            final domStart = normIdxToDomOffset[idx];
            if ((domStart - sentenceLocalStart).abs() < 120) {
              return (start: domStart, end: totalDomLen, isFallback: false);
            }
          }
        }
      }
    }

    // Case 4: 3-5 word window fallback around wordOffsetInSentence
    if (wordOffsetInSentence != null &&
        wordOffsetInSentence >= 0 &&
        wordOffsetInSentence < sentenceText.length) {
      var wStart = wordOffsetInSentence;
      for (var i = 0; i < 2; i++) {
        final prev =
            HtmlTtsHighlightHelper.extractPrevWord(sentenceText, wStart);
        if (prev != null) {
          final idx = sentenceText.lastIndexOf(
            prev,
            (wStart - 1).clamp(0, sentenceText.length),
          );
          if (idx >= 0) wStart = idx;
        }
      }

      var wEnd = wordOffsetInSentence;
      for (var i = 0; i < 2; i++) {
        final next =
            HtmlTtsHighlightHelper.extractNextWord(sentenceText, wEnd);
        if (next != null) {
          final idx = sentenceText.indexOf(next, wEnd);
          if (idx >= 0) wEnd = idx + next.length;
        }
      }
      if (wEnd <= wStart) {
        wEnd = HtmlTtsHighlightHelper.findWordEnd(
          sentenceText,
          wordOffsetInSentence,
        );
      }

      if (wEnd > wStart) {
        final windowText = _normalizeText(sentenceText.substring(wStart, wEnd))
            .toLowerCase()
            .trim();
        if (windowText.isNotEmpty) {
          final winOccurrences = <int>[];
          var scanIdx = 0;
          while (scanIdx < flatLower.length) {
            final idx = flatLower.indexOf(windowText, scanIdx);
            if (idx < 0) break;
            winOccurrences.add(idx);
            scanIdx = idx + 1;
          }

          if (winOccurrences.isNotEmpty) {
            final expectedWinDom =
                (sentenceLocalStart + wStart).clamp(0, totalDomLen);
            int bestWinIdx = winOccurrences.first;
            int bestCost = 1 << 30;
            for (final occ in winOccurrences) {
              final domPos = normIdxToDomOffset[occ];
              final dist = (domPos - expectedWinDom).abs();
              final penalty = (minForwardDomOffset != null &&
                      domPos + windowText.length < minForwardDomOffset)
                  ? 120
                  : 0;
              final cost = dist + penalty;
              if (cost < bestCost) {
                bestCost = cost;
                bestWinIdx = occ;
              }
            }

            var bStart = bestWinIdx;
            while (bStart > 0) {
              if (normIdxIsBlockSep[bStart - 1]) break;
              final ch = flatLower[bStart - 1];
              if (ch == '.' || ch == '!' || ch == '?' || ch == '…' || ch == '\n') {
                break;
              }
              bStart--;
            }
            while (bStart < bestWinIdx && flatLower[bStart] == ' ') {
              bStart++;
            }

            var bEnd = bestWinIdx + windowText.length;
            while (bEnd < flatLower.length) {
              if (normIdxIsBlockSep[bEnd]) break;
              final ch = flatLower[bEnd];
              if (ch == '.' || ch == '!' || ch == '?' || ch == '…') {
                bEnd++;
                break;
              }
              if (ch == '\n') break;
              bEnd++;
            }
            while (bEnd > bStart && flatLower[bEnd - 1] == ' ') {
              bEnd--;
            }

            if (bEnd > bStart) {
              final domStart = normIdxToDomOffset[bStart];
              final endIdx = (bEnd - 1).clamp(0, normIdxToDomOffset.length - 1);
              final domEnd = normIdxToDomOffset[endIdx] + 1;
              return (start: domStart, end: domEnd, isFallback: false);
            }
          }
        }
      }
    }

    // Case 5: Safe clamp fallback within the single block containing sentenceLocalStart
    final anchor = sentenceLocalStart.clamp(0, totalDomLen);
    int blockStart = 0;
    int blockEnd = totalDomLen;

    int curBlockStart = 0;
    bool foundBlock = false;
    for (var i = 0; i < nodeInfos.length; i++) {
      final info = nodeInfos[i];
      if (info.isBlockSeparator) {
        if (anchor >= curBlockStart && anchor <= info.nodeStart) {
          blockStart = curBlockStart;
          blockEnd = info.nodeStart;
          foundBlock = true;
          break;
        }
        curBlockStart = info.nodeEnd;
      }
    }
    if (!foundBlock) {
      blockStart = curBlockStart;
      blockEnd = totalDomLen;
    }

    final clampedStart = sentenceLocalStart.clamp(blockStart, blockEnd);
    final clampedEnd = sentenceLocalEnd.clamp(blockStart, blockEnd);
    if (clampedEnd <= clampedStart) return null;

    return (start: clampedStart, end: clampedEnd, isFallback: true);
  }
}
