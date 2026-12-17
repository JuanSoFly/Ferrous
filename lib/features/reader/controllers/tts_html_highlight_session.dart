import 'package:flutter/material.dart';
import 'package:ferrous/core/utils/sentence_utils.dart';
import 'package:ferrous/features/reader/html_tts_highlight_helper.dart';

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

  int? get lastMatchedDomOffset => _lastMatchedDomOffset;

  void resetCursor() {
    _lastMatchedDomOffset = null;
    _lastMatchedSourceHash = null;
    _lastMatchedChapterIndex = null;
    _lastMatchedSliceOffset = null;
    _lastMatchedSentenceStart = null;
    _lastMatchedChapterRawStart = null;
  }

  void invalidateCache() {
    _cachedHighlightedHtml = null;
    _lastHighlightedSourceHtml = null;
    _lastCachedStart = null;
    _lastCachedEnd = null;
    _lastCachedChapterRawStart = null;
  }

  void clear() {
    invalidateCache();
    resetCursor();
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
  }) {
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

  /// Scrolls the TTS highlight anchor into view only when it leaves the comfortable
  /// reading band ([topBandFraction]..[bottomBandFraction] of viewport height).
  static void ensureHighlightVisibleIfOutsideBand(
    BuildContext context, {
    double topBandFraction = 0.20,
    double bottomBandFraction = 0.72,
    double targetAlignment = 0.35,
  }) {
    final renderObject = context.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize && renderObject.attached) {
      final viewportHeight = MediaQuery.maybeSizeOf(context)?.height;
      if (viewportHeight != null && viewportHeight > 0) {
        final topY = renderObject.localToGlobal(Offset.zero).dy;
        final bottomY = topY + renderObject.size.height;
        final bandTop = viewportHeight * topBandFraction;
        final bandBottom = viewportHeight * bottomBandFraction;
        if (topY >= bandTop && bottomY <= bandBottom) {
          return;
        }
      }
    }

    Scrollable.ensureVisible(
      context,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: targetAlignment,
    );
  }
}
