/// Resolves the UTF-16 character range of an annotation inside chapter plain text.
({int start, int end}) resolveAnnotationOffset(
  String plainText,
  int savedOffset,
  String selectedText, {
  int? searchHintOffset,
}) {
  if (plainText.isEmpty) {
    return (start: 0, end: 0);
  }

  final len = plainText.length;
  final trimmedSelected = selectedText.trim();
  if (trimmedSelected.isEmpty) {
    final clamped = (savedOffset >= 0 ? savedOffset : 0).clamp(0, len);
    return (start: clamped, end: clamped);
  }

  final normalizedSelected = _normalizeWithMap(trimmedSelected).normalized;
  if (normalizedSelected.isEmpty) {
    final clamped = (savedOffset >= 0 ? savedOffset : 0).clamp(0, len);
    return (start: clamped, end: clamped);
  }

  // Fast path: verify savedOffset if it's within bounds
  if (savedOffset >= 0 && savedOffset < len) {
    final windowEnd = (savedOffset + trimmedSelected.length + 64).clamp(savedOffset, len);
    final windowNormalized = _normalizeWithMap(plainText.substring(savedOffset, windowEnd)).normalized;
    final prefixLen = normalizedSelected.length < 24 ? normalizedSelected.length : 24;
    final prefix = normalizedSelected.substring(0, prefixLen);
    if (windowNormalized.startsWith(prefix)) {
      return (
        start: savedOffset,
        end: (savedOffset + trimmedSelected.length).clamp(savedOffset, len),
      );
    }
  }

  // Prefer searching near searchHintOffset (e.g. active page) to disambiguate repeated phrases.
  if (searchHintOffset != null && searchHintOffset >= 0 && searchHintOffset < len) {
    final winStart = (searchHintOffset - 500).clamp(0, len);
    final winEnd = (searchHintOffset + trimmedSelected.length + 4000).clamp(winStart, len);
    final windowText = plainText.substring(winStart, winEnd);
    final localMatch = _findInText(windowText, trimmedSelected, normalizedSelected);
    if (localMatch != null) {
      return (
        start: (winStart + localMatch.start).clamp(0, len),
        end: (winStart + localMatch.end).clamp(0, len),
      );
    }
  }

  // Full-chapter search
  final fullMatch = _findInText(plainText, trimmedSelected, normalizedSelected);
  if (fullMatch != null) {
    return fullMatch;
  }

  final fallbackStart = (savedOffset >= 0 ? savedOffset : 0).clamp(0, len);
  final fallbackEnd = (fallbackStart + trimmedSelected.length).clamp(fallbackStart, len);
  return (start: fallbackStart, end: fallbackEnd);
}

({int start, int end})? _findInText(
  String text,
  String trimmedSelected,
  String normalizedSelected,
) {
  final len = text.length;

  // 1. Exact match
  final exactIdx = text.indexOf(trimmedSelected);
  if (exactIdx != -1) {
    return (
      start: exactIdx,
      end: (exactIdx + trimmedSelected.length).clamp(exactIdx, len),
    );
  }

  // 2. Soft-hyphen / zero-width stripped match
  final cleanSelected = trimmedSelected.replaceAll(RegExp(r'[\u00AD\u200B]|&shy;'), '');
  if (cleanSelected.isNotEmpty) {
    final cleanIdx = text.indexOf(cleanSelected);
    if (cleanIdx != -1) {
      return (
        start: cleanIdx,
        end: (cleanIdx + cleanSelected.length).clamp(cleanIdx, len),
      );
    }
  }

  // 3. Normalized match mapped back to raw UTF-16 offsets
  final mapped = _normalizeWithMap(text);
  final normIdx = mapped.normalized.indexOf(normalizedSelected);
  if (normIdx != -1) {
    final rawStart = mapped.rawOffsets[normIdx];
    final normEndIdx = normIdx + normalizedSelected.length - 1;
    final rawEnd = (normEndIdx < mapped.rawOffsets.length
            ? mapped.rawOffsets[normEndIdx] + 1
            : len)
        .clamp(rawStart, len);
    return (start: rawStart, end: rawEnd);
  }

  // 4. Normalized prefix fallback (first 48 chars)
  if (normalizedSelected.length > 48) {
    final prefix = normalizedSelected.substring(0, 48);
    final prefixIdx = mapped.normalized.indexOf(prefix);
    if (prefixIdx != -1) {
      final rawStart = mapped.rawOffsets[prefixIdx];
      final rawEnd = (rawStart + trimmedSelected.length).clamp(rawStart, len);
      return (start: rawStart, end: rawEnd);
    }
  }

  return null;
}

({String normalized, List<int> rawOffsets}) _normalizeWithMap(String raw) {
  final buffer = StringBuffer();
  final rawOffsets = <int>[];
  var inWhitespace = false;
  var rawOffset = 0;

  for (final rune in raw.runes) {
    final ch = String.fromCharCode(rune);
    final codeUnitLen = ch.length;

    if (ch == '\u00AD' || ch == '\u200B') {
      rawOffset += codeUnitLen;
      continue;
    }

    var charToUse = ch;
    if (ch == '\u00A0') {
      charToUse = ' ';
    } else if (ch == '’' || ch == '‘') {
      charToUse = "'";
    } else if (ch == '“' || ch == '”') {
      charToUse = '"';
    } else if (ch == '—' || ch == '–' || ch == '\u2010') {
      charToUse = '-';
    }

    final isWhitespace = charToUse.trim().isEmpty;
    if (isWhitespace) {
      if (buffer.isEmpty || inWhitespace) {
        rawOffset += codeUnitLen;
        continue;
      }
      buffer.write(' ');
      rawOffsets.add(rawOffset);
      inWhitespace = true;
      rawOffset += codeUnitLen;
      continue;
    }

    inWhitespace = false;
    buffer.write(charToUse);
    for (int k = 0; k < codeUnitLen; k++) {
      rawOffsets.add(rawOffset + k);
    }
    rawOffset += codeUnitLen;
  }

  var result = buffer.toString();
  if (result.endsWith(' ') && rawOffsets.isNotEmpty) {
    result = result.substring(0, result.length - 1);
    rawOffsets.removeLast();
  }

  return (normalized: result, rawOffsets: rawOffsets);
}
