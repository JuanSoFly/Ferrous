import 'package:flutter/material.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/features/reader/html_tts_highlight_helper.dart';
import 'package:ferrous/features/reader/html_tts_sentence_highlight_helper.dart';

/// Immutable value emitted on every spoken word tick so content viewers can
/// rebuild only the active chunk/slice without rebuilding reader chrome/HUD.
class TtsHighlightRange {
  final int? chapterIndex;
  final int start;
  final int end;

  const TtsHighlightRange({
    this.chapterIndex,
    required this.start,
    required this.end,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TtsHighlightRange &&
          runtimeType == other.runtimeType &&
          chapterIndex == other.chapterIndex &&
          start == other.start &&
          end == other.end;

  @override
  int get hashCode => Object.hash(chapterIndex, start, end);
}

/// Shared HTML TTS highlighting session managing sentence lookup, DOM cache,
/// and a sentence-bounded, self-healing forward cursor across EPUB, MOBI, TXT,
/// and DOCX/HTML readers.
class TtsHtmlHighlightSession {
  String? _cachedHighlightedHtml;
  String? _lastHighlightedSourceHtml;
  int? _lastCachedStart;
  int? _lastCachedEnd;
  int? _lastCachedChapterRawStart;

  int? _lastMatchedDomOffset;
  int? _lastMatchedSourceHash;
  int? _lastMatchedChapterIndex;
  int? _lastMatchedSliceOffset;
  int? _lastMatchedSentenceStart;
  int? _lastMatchedChapterRawStart;

  List<SentenceSpan>? _cachedChapterSentences;
  int? _cachedChapterSentencesIndex;
  int? _cachedChapterTextLen;

  TtsHighlightMode _lastHighlightMode = TtsHighlightMode.word;
  String? _cachedSentenceHtml;
  String? _lastSentenceSourceHtml;
  int? _lastSentenceChapterIndex;
  int? _lastSentenceSliceOffset;
  int? _lastSentenceSpanStart;
  int? _lastSentenceSpanEnd;
  int? _lastSentenceMatchedDomStart;
  int? _lastSentenceMatchedSpanStart;

  int? get lastMatchedDomOffset => _lastMatchedDomOffset;

  void resetCursor() {
    _lastMatchedDomOffset = null;
    _lastMatchedSourceHash = null;
    _lastMatchedChapterIndex = null;
    _lastMatchedSliceOffset = null;
    _lastMatchedSentenceStart = null;
    _lastMatchedChapterRawStart = null;
    _lastSentenceMatchedDomStart = null;
    _lastSentenceMatchedSpanStart = null;
  }

  void invalidateCache() {
    _cachedHighlightedHtml = null;
    _lastHighlightedSourceHtml = null;
    _lastCachedStart = null;
    _lastCachedEnd = null;
    _lastCachedChapterRawStart = null;
  }

  void _clearSentenceCache() {
    _cachedSentenceHtml = null;
    _lastSentenceSourceHtml = null;
    _lastSentenceChapterIndex = null;
    _lastSentenceSliceOffset = null;
    _lastSentenceSpanStart = null;
    _lastSentenceSpanEnd = null;
    _lastSentenceMatchedDomStart = null;
    _lastSentenceMatchedSpanStart = null;
  }

  void clear() {
    invalidateCache();
    resetCursor();
    _clearSentenceCache();
  }

  List<SentenceSpan> _getChapterSentences(int chapterIndex, String chapterText) {
    if (_cachedChapterSentencesIndex == chapterIndex &&
        _cachedChapterTextLen == chapterText.length &&
        _cachedChapterSentences != null) {
      return _cachedChapterSentences!;
    }
    final sentences = splitIntoSentences(chapterText);
    _cachedChapterSentences = sentences;
    _cachedChapterSentencesIndex = chapterIndex;
    _cachedChapterTextLen = chapterText.length;
    return sentences;
  }

  String buildHighlightedHtml({
    required String html,
    required int chapterIndex,
    required String chapterText,
    required int highlightStart,
    required int highlightEnd,
    required int chapterRawStart,
    required int chapterRawEnd,
    int sliceStartOffset = 0,
    String? ttsServiceWord,
    TtsHighlightMode highlightMode = TtsHighlightMode.word,
  }) {
    if (_lastHighlightMode != highlightMode) {
      clear();
      _lastHighlightMode = highlightMode;
    }

    if (highlightMode == TtsHighlightMode.sentence) {
      return _buildSentenceHighlightedHtml(
        html: html,
        chapterIndex: chapterIndex,
        chapterText: chapterText,
        chapterRawStart: chapterRawStart,
        sliceStartOffset: sliceStartOffset,
      );
    }

    if (_cachedHighlightedHtml != null &&
        _lastHighlightedSourceHtml == html &&
        _lastCachedStart == highlightStart &&
        _lastCachedEnd == highlightEnd &&
        _lastCachedChapterRawStart == chapterRawStart) {
      return _cachedHighlightedHtml!;
    }

    final sentences = _getChapterSentences(chapterIndex, chapterText);
    final sentenceSpan = sentenceForOffset(sentences, chapterRawStart);

    String? sentenceText;
    int? sentenceLocalStart;
    int? sentenceLocalEnd;
    int? wordOffsetInSentence;

    if (sentenceSpan != null) {
      final safeStart = sentenceSpan.start.clamp(0, chapterText.length);
      final safeEnd = sentenceSpan.end.clamp(safeStart, chapterText.length);
      sentenceText = chapterText.substring(safeStart, safeEnd);
      sentenceLocalStart = sentenceSpan.start - sliceStartOffset;
      sentenceLocalEnd = sentenceSpan.end - sliceStartOffset;
      wordOffsetInSentence =
          (chapterRawStart - sentenceSpan.start).clamp(0, sentenceSpan.end - sentenceSpan.start);
    }

    final sourceHash = html.hashCode;
    final chapterChanged = _lastMatchedChapterIndex != chapterIndex;
    final sliceChanged = _lastMatchedSliceOffset != sliceStartOffset;
    final hashChanged = _lastMatchedSourceHash != sourceHash;
    final backwardSeek =
        (_lastMatchedChapterRawStart != null && chapterRawStart < _lastMatchedChapterRawStart!) ||
            (_lastMatchedSentenceStart != null &&
                sentenceSpan != null &&
                sentenceSpan.start < _lastMatchedSentenceStart!);

    if (chapterChanged || sliceChanged || hashChanged || backwardSeek) {
      _lastMatchedDomOffset = null;
      _lastMatchedSourceHash = sourceHash;
      _lastMatchedChapterIndex = chapterIndex;
      _lastMatchedSliceOffset = sliceStartOffset;
      _lastMatchedChapterRawStart = chapterRawStart;
      _lastMatchedSentenceStart = sentenceSpan?.start;
    }

    int? minForwardDomOffset;
    if (_lastMatchedDomOffset != null) {
      if (_lastMatchedChapterRawStart != null && chapterRawStart > _lastMatchedChapterRawStart!) {
        minForwardDomOffset = _lastMatchedDomOffset! + 1;
      } else {
        minForwardDomOffset = _lastMatchedDomOffset;
      }
    }

    final targetWord = HtmlTtsHighlightHelper.resolveExpectedWord(
      ttsServiceWord: ttsServiceWord,
      chapterPlainText: chapterText,
      chapterRawStart: chapterRawStart,
      chapterRawEnd: chapterRawEnd,
    );

    final prevWord = HtmlTtsHighlightHelper.extractPrevWord(
      chapterText,
      chapterRawStart,
      sentenceStart: sentenceSpan?.start,
    );
    final nextWord = HtmlTtsHighlightHelper.extractNextWord(
      chapterText,
      chapterRawEnd,
      sentenceEnd: sentenceSpan?.end,
    );

    final highlighted = HtmlTtsHighlightHelper.buildHighlightedHtml(
      html: html,
      rawStart: highlightStart,
      rawEnd: highlightEnd,
      expectedWord: targetWord,
      prevWord: prevWord,
      nextWord: nextWord,
      minForwardDomOffset: minForwardDomOffset,
      sentenceText: sentenceText,
      sentenceLocalStart: sentenceLocalStart,
      sentenceLocalEnd: sentenceLocalEnd,
      wordOffsetInSentence: wordOffsetInSentence,
      onMatchedDomResult: (offset, {required int score, required bool sentenceAnchored}) {
        final sentenceChanged = _lastMatchedSentenceStart != sentenceSpan?.start;
        final canSelfHealBackward = sentenceChanged || score >= 100 || sentenceAnchored;
        if (_lastMatchedDomOffset == null ||
            offset >= _lastMatchedDomOffset! ||
            canSelfHealBackward) {
          _lastMatchedDomOffset = offset;
          _lastMatchedChapterRawStart = chapterRawStart;
          _lastMatchedChapterIndex = chapterIndex;
          _lastMatchedSliceOffset = sliceStartOffset;
          _lastMatchedSentenceStart = sentenceSpan?.start;
        }
      },
    );

    _lastHighlightedSourceHtml = html;
    _lastCachedStart = highlightStart;
    _lastCachedEnd = highlightEnd;
    _lastCachedChapterRawStart = chapterRawStart;
    _cachedHighlightedHtml = highlighted;
    return highlighted;
  }

  String _buildSentenceHighlightedHtml({
    required String html,
    required int chapterIndex,
    required String chapterText,
    required int chapterRawStart,
    int sliceStartOffset = 0,
  }) {
    final sentences = _getChapterSentences(chapterIndex, chapterText);
    final sentenceSpan = sentenceForOffset(sentences, chapterRawStart);
    if (sentenceSpan == null) return html;

    if (_cachedSentenceHtml != null &&
        _lastSentenceSourceHtml == html &&
        _lastSentenceChapterIndex == chapterIndex &&
        _lastSentenceSliceOffset == sliceStartOffset &&
        _lastSentenceSpanStart == sentenceSpan.start &&
        _lastSentenceSpanEnd == sentenceSpan.end) {
      return _cachedSentenceHtml!;
    }

    final safeStart = sentenceSpan.start.clamp(0, chapterText.length);
    final safeEnd = sentenceSpan.end.clamp(safeStart, chapterText.length);
    final sentenceText = chapterText.substring(safeStart, safeEnd);
    final sentenceLocalStart = sentenceSpan.start - sliceStartOffset;
    final sentenceLocalEnd = sentenceSpan.end - sliceStartOffset;
    final wordOffsetInSentence = (chapterRawStart - sentenceSpan.start)
        .clamp(0, sentenceSpan.end - sentenceSpan.start);

    final chapterChanged = _lastSentenceChapterIndex != chapterIndex;
    final sliceChanged = _lastSentenceSliceOffset != sliceStartOffset;
    final sourceChanged = _lastSentenceSourceHtml != html;
    final backwardSeek = _lastSentenceMatchedSpanStart != null &&
        sentenceSpan.start < _lastSentenceMatchedSpanStart!;

    if (chapterChanged || sliceChanged || sourceChanged || backwardSeek) {
      _lastSentenceMatchedDomStart = null;
      _lastSentenceMatchedSpanStart = null;
    }

    int? minForwardDomOffset;
    if (_lastSentenceMatchedDomStart != null) {
      if (_lastSentenceMatchedSpanStart != null &&
          sentenceSpan.start > _lastSentenceMatchedSpanStart!) {
        minForwardDomOffset = _lastSentenceMatchedDomStart! + 1;
      } else {
        minForwardDomOffset = _lastSentenceMatchedDomStart;
      }
    }

    final highlighted =
        HtmlTtsSentenceHighlightHelper.buildSentenceHighlightedHtml(
      html: html,
      sentenceText: sentenceText,
      sentenceLocalStart: sentenceLocalStart,
      sentenceLocalEnd: sentenceLocalEnd,
      wordOffsetInSentence: wordOffsetInSentence,
      minForwardDomOffset: minForwardDomOffset,
      onMatchedSentenceDomStart: (matchedDomStart) {
        _lastSentenceMatchedDomStart = matchedDomStart;
        _lastSentenceMatchedSpanStart = sentenceSpan.start;
      },
    );

    _cachedSentenceHtml = highlighted;
    _lastSentenceSourceHtml = html;
    _lastSentenceChapterIndex = chapterIndex;
    _lastSentenceSliceOffset = sliceStartOffset;
    _lastSentenceSpanStart = sentenceSpan.start;
    _lastSentenceSpanEnd = sentenceSpan.end;
    return highlighted;
  }

  /// Scrolls the TTS highlight anchor into view only when it leaves the comfortable
  /// reading band ([topBandFraction]..[bottomBandFraction] of viewport height) or
  /// sits horizontally outside the visible area (e.g. inside a wide scrolled table).
  static void ensureHighlightVisibleIfOutsideBand(
    BuildContext context, {
    double topBandFraction = 0.20,
    double bottomBandFraction = 0.72,
    double targetAlignment = 0.35,
  }) {
    final renderObject = context.findRenderObject();
    var verticallyVisible = false;
    var horizontallyOutside = false;

    if (renderObject is RenderBox && renderObject.hasSize && renderObject.attached) {
      final viewportSize = MediaQuery.maybeSizeOf(context);
      final globalTopLeft = renderObject.localToGlobal(Offset.zero);
      if (viewportSize != null && viewportSize.height > 0) {
        final topY = globalTopLeft.dy;
        final bottomY = topY + renderObject.size.height;
        final bandTop = viewportSize.height * topBandFraction;
        final bandBottom = viewportSize.height * bottomBandFraction;
        verticallyVisible = topY >= bandTop && bottomY <= bandBottom;
      }
      // Check horizontal bounds against an enclosing horizontal Scrollable (wide table).
      final hScrollable = Scrollable.maybeOf(context, axis: Axis.horizontal);
      if (hScrollable != null) {
        final scrollBox = hScrollable.context.findRenderObject();
        if (scrollBox is RenderBox && scrollBox.hasSize && scrollBox.attached) {
          final viewportLeft = scrollBox.localToGlobal(Offset.zero).dx;
          final viewportRight = viewportLeft + scrollBox.size.width;
          final cellLeft = globalTopLeft.dx;
          final cellRight = cellLeft + renderObject.size.width;
          horizontallyOutside = cellLeft < viewportLeft + 8.0 || cellRight > viewportRight - 8.0;
        }
      }
    }

    if (verticallyVisible && !horizontallyOutside) {
      return;
    }

    if (horizontallyOutside) {
      final hScrollable = Scrollable.maybeOf(context, axis: Axis.horizontal);
      if (hScrollable != null && renderObject != null) {
        hScrollable.position.ensureVisible(
          renderObject,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.2,
        );
      }
    }

    if (!verticallyVisible) {
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: targetAlignment,
      );
    }
  }
}
