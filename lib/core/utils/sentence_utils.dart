class SentenceSpan {
  final int start;
  final int end;

  const SentenceSpan(this.start, this.end);
}

bool _isSentencePunctuation(int codeUnit) {
  return codeUnit == 46 || 
      codeUnit == 33 || 
      codeUnit == 63 || 
      codeUnit == 8230;
}

bool _isWhitespace(int codeUnit) {
  return codeUnit <= 32;
}

bool _isClosingDelimiter(int codeUnit) {
  return codeUnit == 34 || // "
      codeUnit == 39 || // '
      codeUnit == 41 || // )
      codeUnit == 93 || // ]
      codeUnit == 0x201D || // ”
      codeUnit == 0x2019 || // ’
      codeUnit == 0x00BB; // »
}

bool _isAsciiLetter(int codeUnit) {
  return (codeUnit >= 65 && codeUnit <= 90) || (codeUnit >= 97 && codeUnit <= 122);
}

bool _isAsciiUpper(int codeUnit) => codeUnit >= 65 && codeUnit <= 90;

const Set<String> _commonAbbreviations = {
  'mr', 'mrs', 'ms', 'dr', 'prof', 'st', 'sr', 'jr', 'vs', 'etc',
  'rev', 'hon', 'gen', 'col', 'lt', 'sgt', 'capt', 'cmdr', 'adm',
  'gov', 'pres', 'sen', 'rep', 'vol', 'no', 'fig', 'inc', 'ltd',
  'co', 'corp', 'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug',
  'sep', 'sept', 'oct', 'nov', 'dec', 'e.g', 'i.e', 'a.m', 'p.m',
};

/// Returns true when the period at [dotIndex] terminates a common title,
/// abbreviation (e.g. `Mr.`, `Dr.`, `etc.`), or single-letter initial (`J.`, `J.R.R.`).
bool _isAbbreviationDot(String text, int sentenceStart, int dotIndex) {
  var tokenStart = dotIndex;
  while (tokenStart > sentenceStart) {
    final cu = text.codeUnitAt(tokenStart - 1);
    if (_isAsciiLetter(cu) || cu == 46) {
      tokenStart--;
    } else {
      break;
    }
  }
  if (tokenStart >= dotIndex) return false;

  // Avoid matching a period right after a contraction apostrophe like "Mary's."
  if (tokenStart > sentenceStart) {
    final before = text.codeUnitAt(tokenStart - 1);
    if (before == 39 || before == 0x2019 || before == 0x2018) {
      return false;
    }
  }

  final token = text.substring(tokenStart, dotIndex);
  final lower = token.toLowerCase();
  if (_commonAbbreviations.contains(lower)) {
    return true;
  }

  // Multi-part dotted initials/acronyms like "J.R.R." or "U.S."
  if (token.contains('.')) {
    final parts = token.split('.');
    if (parts.length >= 2 &&
        parts.every((p) => p.length == 1 && _isAsciiLetter(p.codeUnitAt(0)))) {
      return true;
    }
    return false;
  }

  // Single uppercase initial (e.g. "J. Tolkien"), excluding standalone "I."
  if (token.length == 1 &&
      _isAsciiUpper(token.codeUnitAt(0)) &&
      token != 'I') {
    return true;
  }

  return false;
}

List<SentenceSpan> splitIntoSentences(String text) {
  if (text.trim().isEmpty) return const [];

  final spans = <SentenceSpan>[];
  var start = 0;
  var i = 0;

  while (i < text.length) {
    final code = text.codeUnitAt(i);
    final isLineBreak = code == 10 || code == 13;
    final isBoundary = _isSentencePunctuation(code) || isLineBreak;

    if (isBoundary) {
      if (!isLineBreak && code == 46) {
        final isEllipsis = (i + 1 < text.length && text.codeUnitAt(i + 1) == 46) ||
            (i > 0 && text.codeUnitAt(i - 1) == 46);
        if (!isEllipsis && _isAbbreviationDot(text, start, i)) {
          i++;
          continue;
        }
      }

      var end = i + 1;
      if (!isLineBreak) {
        while (end < text.length && _isSentencePunctuation(text.codeUnitAt(end))) {
          end++;
        }
        while (end < text.length && _isClosingDelimiter(text.codeUnitAt(end))) {
          end++;
        }
      }

      final hasTrailingSpace = end >= text.length ||
          _isWhitespace(text.codeUnitAt(end)) ||
          text.codeUnitAt(end) == 10 ||
          text.codeUnitAt(end) == 13;

      if (hasTrailingSpace || isLineBreak) {
        var trimmedEnd = end;
        while (trimmedEnd > start && _isWhitespace(text.codeUnitAt(trimmedEnd - 1))) {
          trimmedEnd--;
        }
        var trimmedStart = start;
        while (trimmedStart < trimmedEnd && _isWhitespace(text.codeUnitAt(trimmedStart))) {
          trimmedStart++;
        }
        if (trimmedEnd > trimmedStart) {
          spans.add(SentenceSpan(trimmedStart, trimmedEnd));
        }

        var nextStart = end;
        while (nextStart < text.length && _isWhitespace(text.codeUnitAt(nextStart))) {
          nextStart++;
        }
        start = nextStart;
        i = start;
        continue;
      }
    }

    i++;
  }

  if (start < text.length) {
    var end = text.length;
    while (end > start && _isWhitespace(text.codeUnitAt(end - 1))) {
      end--;
    }
    var trimmedStart = start;
    while (trimmedStart < end && _isWhitespace(text.codeUnitAt(trimmedStart))) {
      trimmedStart++;
    }
    if (end > trimmedStart) {
      spans.add(SentenceSpan(trimmedStart, end));
    }
  }

  return spans.isEmpty ? [SentenceSpan(0, text.length)] : spans;
}

SentenceSpan? sentenceForOffset(List<SentenceSpan> spans, int offset) {
  if (spans.isEmpty) return null;
  if (offset <= spans.first.start) return spans.first;
  if (offset >= spans.last.end) return spans.last;

  var low = 0;
  var high = spans.length - 1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    final span = spans[mid];
    if (offset < span.start) {
      high = mid - 1;
    } else if (offset >= span.end) {
      low = mid + 1;
    } else {
      return span;
    }
  }

  // On inter-sentence whitespace gaps, return the nearest forward span rather than spans.first
  return spans[low.clamp(0, spans.length - 1)];
}

int findSentenceStart(String text, int approxIndex) {
  if (text.trim().isEmpty) return 0;

  final clamped = approxIndex.clamp(0, text.length - 1);
  var index = clamped;

  while (index > 0) {
    final code = text.codeUnitAt(index - 1);
    if (_isSentencePunctuation(code) || code == 10 || code == 13) {
      break;
    }
    index--;
  }

  while (index < text.length && _isWhitespace(text.codeUnitAt(index))) {
    index++;
  }

  return index.clamp(0, text.length);
}

String sliceFromSentenceStart(String text, int approxIndex) {
  if (text.trim().isEmpty) return '';
  final start = findSentenceStart(text, approxIndex);
  if (start >= text.length) return '';
  return text.substring(start);
}
