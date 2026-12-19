import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ferrous/features/reader/controllers/continuous_scroll_helper.dart';
import 'package:ferrous/features/reader/controllers/tts_html_highlight_session.dart';
import 'package:ferrous/features/reader/html_search_highlight_helper.dart';

/// A single match located inside a chapter's raw `plainText`.
class SearchMatch {
  final int start;
  final int end;
  final int chunkIndex;

  const SearchMatch({
    required this.start,
    required this.end,
    this.chunkIndex = 0,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SearchMatch &&
          runtimeType == other.runtimeType &&
          start == other.start &&
          end == other.end &&
          chunkIndex == other.chunkIndex;

  @override
  int get hashCode => Object.hash(start, end, chunkIndex);
}

class _NormalizedSearchBuffer {
  final String normalized;
  final List<int> normToRaw;
  final List<int> normToRawEnd;

  const _NormalizedSearchBuffer(
    this.normalized,
    this.normToRaw,
    this.normToRawEnd,
  );
}

class _IsolateSearchPayload {
  final String plainText;
  final String rawQuery;
  final List<int> chunkOffsets;
  final int maxMatches;

  const _IsolateSearchPayload({
    required this.plainText,
    required this.rawQuery,
    required this.chunkOffsets,
    required this.maxMatches,
  });
}

class _ScanResult {
  final List<SearchMatch> matches;
  final bool isCapped;

  const _ScanResult(this.matches, this.isCapped);
}

/// Normalizes typography and whitespace into a lowercase string while keeping
/// a parallel map from each UTF-16 code unit back to its raw offset in [raw].
_NormalizedSearchBuffer _buildNormalizedSearchBuffer(String raw) {
  if (raw.isEmpty) {
    return const _NormalizedSearchBuffer('', [], []);
  }

  final buf = StringBuffer();
  final map = <int>[];
  final endMap = <int>[];
  var inWhitespace = false;
  var rawOffset = 0;

  for (final rune in raw.runes) {
    final original = String.fromCharCode(rune);
    final rawLen = original.length;

    if (rune == 0x200B || rune == 0xFFFC || rune == 0xFFFD || rune == 0x00AD) {
      rawOffset += rawLen;
      continue;
    }

    final isSpace = rune == 0x00A0 ||
        rune == 0x2003 ||
        rune == 0x3000 ||
        rune <= 0x20 ||
        original.trim().isEmpty;

    if (isSpace) {
      if (buf.isEmpty || inWhitespace) {
        rawOffset += rawLen;
        continue;
      }
      buf.write(' ');
      map.add(rawOffset);
      endMap.add(rawOffset + rawLen);
      inWhitespace = true;
      rawOffset += rawLen;
      continue;
    }

    final String mapped;
    switch (rune) {
      case 0x2018: // ‘
      case 0x2019: // ’
        mapped = "'";
        break;
      case 0x201C: // “
      case 0x201D: // ”
        mapped = '"';
        break;
      case 0x2010: // ‐
      case 0x2011: // ‑
      case 0x2012: // ‒
      case 0x2013: // –
      case 0x2014: // —
        mapped = '-';
        break;
      default:
        mapped = original.toLowerCase();
        break;
    }

    buf.write(mapped);
    for (var k = 0; k < mapped.length; k++) {
      map.add(rawOffset);
      endMap.add(rawOffset + rawLen);
    }
    inWhitespace = false;
    rawOffset += rawLen;
  }

  var normalized = buf.toString();
  if (normalized.endsWith(' ')) {
    normalized = normalized.substring(0, normalized.length - 1);
    if (map.isNotEmpty) {
      map.removeLast();
    }
    if (endMap.isNotEmpty) {
      endMap.removeLast();
    }
  }

  return _NormalizedSearchBuffer(normalized, map, endMap);
}

_ScanResult _scanNormalized(
  _NormalizedSearchBuffer haystack,
  String rawQuery,
  List<int> chunkOffsets,
  int maxMatches,
) {
  final needle = _buildNormalizedSearchBuffer(rawQuery).normalized;
  if (needle.isEmpty || haystack.normalized.isEmpty) {
    return const _ScanResult([], false);
  }

  final text = haystack.normalized;
  final map = haystack.normToRaw;
  final matches = <SearchMatch>[];
  var cursor = 0;
  var isCapped = false;

  while (cursor <= text.length - needle.length) {
    final idx = text.indexOf(needle, cursor);
    if (idx < 0) break;

    if (matches.length >= maxMatches) {
      isCapped = true;
      break;
    }

    final rawStart = map[idx];
    final lastNormIdx = idx + needle.length - 1;
    final rawEnd = haystack.normToRawEnd[lastNormIdx];
    final chunkIndex = chunkOffsets.isEmpty
        ? 0
        : ContinuousChunkPlan.findChunkIndexForCharOffset(chunkOffsets, rawStart);

    matches.add(SearchMatch(start: rawStart, end: rawEnd, chunkIndex: chunkIndex));
    cursor = idx + needle.length;
  }

  return _ScanResult(List<SearchMatch>.unmodifiable(matches), isCapped);
}

_ScanResult _scanMatchesIsolate(_IsolateSearchPayload payload) {
  final haystack = _buildNormalizedSearchBuffer(payload.plainText);
  return _scanNormalized(
    haystack,
    payload.rawQuery,
    payload.chunkOffsets,
    payload.maxMatches,
  );
}

/// Manages debounced, typography-normalized in-chapter search across EPUB, MOBI,
/// TXT, and DOCX (`HtmlReaderScreen`) readers.
///
/// Performance invariants:
/// - Zero memory retained and zero rebuild cost when [isActive] is false.
/// - Chapters above [isolateThresholdChars] (150 KB) scan in [compute] with
///   monotonic generation-token cancellation so stale results are discarded.
/// - Matches are capped at [maxMatches] (2000) to avoid DOM/memory spikes.
class ChapterSearchController extends ChangeNotifier {
  static const int maxMatches = 2000;
  static const int isolateThresholdChars = 150000;
  static const Duration debounceDuration = Duration(milliseconds: 180);

  bool _isActive = false;
  String _query = '';
  int _chapterIndex = -1;
  List<SearchMatch> _matches = const [];
  int _activeIndex = -1;
  bool _isCapped = false;
  bool _isSearching = false;
  int _navigationRevision = 0;

  int _generation = 0;
  Timer? _debounceTimer;

  // Cached only while [isActive] is true for the current chapter.
  int _cachedChapterIndex = -1;
  String? _cachedSourceText;
  _NormalizedSearchBuffer? _cachedNormalized;

  final GlobalKey activeMatchKey = GlobalKey();
  bool activeKeyAssigned = false;

  bool get isActive => _isActive;
  String get query => _query;
  int get chapterIndex => _chapterIndex;
  List<SearchMatch> get matches => _matches;
  int get activeIndex => _activeIndex;
  bool get isCapped => _isCapped;
  bool get isSearching => _isSearching;
  int get navigationRevision => _navigationRevision;
  int get matchCount => _matches.length;

  SearchMatch? get activeMatch {
    if (_activeIndex < 0 || _activeIndex >= _matches.length) return null;
    return _matches[_activeIndex];
  }

  /// Opens the floating search overlay without scanning yet.
  void open({int? chapterIndex}) {
    if (_isActive) return;
    _isActive = true;
    if (chapterIndex != null) {
      _chapterIndex = chapterIndex;
    }
    notifyListeners();
  }

  /// Closes search and releases cached text maps, matches, and highlight LRU.
  void close() {
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    if (!_isActive && _query.isEmpty && _matches.isEmpty) {
      return;
    }

    _isActive = false;
    _query = '';
    _matches = const [];
    _activeIndex = -1;
    _isCapped = false;
    _isSearching = false;
    _clearTextCache();
    HtmlSearchHighlightHelper.clearCache();
    notifyListeners();
  }

  void _clearTextCache() {
    _cachedChapterIndex = -1;
    _cachedSourceText = null;
    _cachedNormalized = null;
  }

  /// Updates the active query and scans [plainText] (debounced unless [immediate]).
  void updateQuery(
    String rawQuery, {
    required int chapterIndex,
    required String plainText,
    List<int> chunkOffsets = const [],
    int? currentOffset,
    bool immediate = false,
  }) {
    if (!_isActive) return;

    _query = rawQuery;
    _chapterIndex = chapterIndex;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    if (rawQuery.trim().isEmpty) {
      _generation++;
      _matches = const [];
      _activeIndex = -1;
      _isCapped = false;
      _isSearching = false;
      notifyListeners();
      return;
    }

    if (immediate) {
      _executeSearch(
        rawQuery: rawQuery,
        chapterIndex: chapterIndex,
        plainText: plainText,
        chunkOffsets: chunkOffsets,
        currentOffset: currentOffset,
      );
      return;
    }

    _isSearching = true;
    final gen = ++_generation;
    _debounceTimer = Timer(debounceDuration, () {
      if (gen != _generation || !_isActive) return;
      _executeSearch(
        rawQuery: rawQuery,
        chapterIndex: chapterIndex,
        plainText: plainText,
        chunkOffsets: chunkOffsets,
        currentOffset: currentOffset,
      );
    });
    notifyListeners();
  }

  void _executeSearch({
    required String rawQuery,
    required int chapterIndex,
    required String plainText,
    required List<int> chunkOffsets,
    int? currentOffset,
  }) {
    final gen = ++_generation;

    if (plainText.isEmpty) {
      _applyScanResult(const _ScanResult([], false), currentOffset: currentOffset);
      return;
    }

    // Offload large chapters (> 150 KB) to a background isolate.
    if (plainText.length > isolateThresholdChars) {
      _isSearching = true;
      notifyListeners();
      final offsetsCopy = List<int>.from(chunkOffsets, growable: false);
      compute(
        _scanMatchesIsolate,
        _IsolateSearchPayload(
          plainText: plainText,
          rawQuery: rawQuery,
          chunkOffsets: offsetsCopy,
          maxMatches: maxMatches,
        ),
      ).then((result) {
        if (gen != _generation || !_isActive) return;
        _isSearching = false;
        _applyScanResult(result, currentOffset: currentOffset);
      }).catchError((_) {
        if (gen != _generation || !_isActive) return;
        _isSearching = false;
        _matches = const [];
        _activeIndex = -1;
        _isCapped = false;
        notifyListeners();
      });
      return;
    }

    // Fast synchronous path (< 1 ms) with chapter-local normalized buffer cache.
    if (_cachedChapterIndex != chapterIndex ||
        !identical(_cachedSourceText, plainText) ||
        _cachedNormalized == null) {
      _cachedNormalized = _buildNormalizedSearchBuffer(plainText);
      _cachedChapterIndex = chapterIndex;
      _cachedSourceText = plainText;
    }

    _isSearching = false;
    final result = _scanNormalized(
      _cachedNormalized!,
      rawQuery,
      chunkOffsets,
      maxMatches,
    );
    _applyScanResult(result, currentOffset: currentOffset);
  }

  void _applyScanResult(_ScanResult result, {int? currentOffset}) {
    _isSearching = false;
    _matches = result.matches;
    _isCapped = result.isCapped;

    if (_matches.isEmpty) {
      _activeIndex = -1;
    } else {
      final anchor = currentOffset ?? 0;
      _activeIndex = _firstMatchAtOrAfter(anchor);
      _navigationRevision++;
    }
    notifyListeners();
  }

  int _firstMatchAtOrAfter(int offset) {
    if (_matches.isEmpty || offset <= 0) return 0;
    var low = 0;
    var high = _matches.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_matches[mid].start >= offset) {
        result = mid;
        high = mid - 1;
      } else {
        low = mid + 1;
      }
    }
    return result >= 0 ? result : 0;
  }

  /// Advances to the next match, wrapping around to index 0.
  void nextMatch() {
    if (_matches.isEmpty) return;
    _activeIndex = (_activeIndex + 1) % _matches.length;
    _navigationRevision++;
    notifyListeners();
  }

  /// Moves to the previous match, wrapping around to the last match.
  void previousMatch() {
    if (_matches.isEmpty) return;
    _activeIndex = (_activeIndex - 1 + _matches.length) % _matches.length;
    _navigationRevision++;
    notifyListeners();
  }

  /// Clears stale matches while an unparsed Stage-2 chapter finishes loading.
  void beginChapterLoad(int newChapterIndex) {
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _clearTextCache();
    _chapterIndex = newChapterIndex;
    _matches = const [];
    _activeIndex = -1;
    _isCapped = false;
    _isSearching = _isActive && _query.trim().isNotEmpty;
    HtmlSearchHighlightHelper.clearCache();
    notifyListeners();
  }

  /// Re-runs the active query when switching chapters, or clears cached data.
  void onChapterChanged(
    int newChapterIndex, {
    required String plainText,
    List<int> chunkOffsets = const [],
    int? currentOffset,
  }) {
    if (_chapterIndex == newChapterIndex && _cachedChapterIndex == newChapterIndex) {
      return;
    }
    _clearTextCache();
    _chapterIndex = newChapterIndex;
    HtmlSearchHighlightHelper.clearCache();

    if (!_isActive || _query.trim().isEmpty) {
      _matches = const [];
      _activeIndex = -1;
      _isCapped = false;
      _isSearching = false;
      notifyListeners();
      return;
    }

    _executeSearch(
      rawQuery: _query,
      chapterIndex: newChapterIndex,
      plainText: plainText,
      chunkOffsets: chunkOffsets,
      currentOffset: currentOffset,
    );
  }

  /// O(log M) range overlap check for a slice or chunk `[startOffset, endOffset)`.
  bool hasMatchInRange(int startOffset, int endOffset) {
    if (_matches.isEmpty || endOffset <= startOffset) return false;
    var low = 0;
    var high = _matches.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final m = _matches[mid];
      if (m.end <= startOffset) {
        low = mid + 1;
      } else if (m.start >= endOffset) {
        high = mid - 1;
      } else {
        return true;
      }
    }
    return false;
  }

  /// Returns all matches overlapping `[startOffset, endOffset)` using O(log M) lookup.
  List<SearchMatch> matchesInRange(int startOffset, int endOffset) {
    if (_matches.isEmpty || endOffset <= startOffset) return const [];
    var low = 0;
    var high = _matches.length - 1;
    var firstIdx = _matches.length;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_matches[mid].end > startOffset) {
        firstIdx = mid;
        high = mid - 1;
      } else {
        low = mid + 1;
      }
    }
    if (firstIdx >= _matches.length || _matches[firstIdx].start >= endOffset) {
      return const [];
    }
    final result = <SearchMatch>[];
    for (var i = firstIdx; i < _matches.length; i++) {
      final m = _matches[i];
      if (m.start >= endOffset) break;
      result.add(m);
    }
    return result;
  }

  /// Scrolls the mounted zero-geometry active match anchor into the reading band.
  void maybeEnsureActiveMatchVisible() {
    final ctx = activeMatchKey.currentContext;
    if (ctx == null) return;
    TtsHtmlHighlightSession.ensureHighlightVisibleIfOutsideBand(
      ctx,
      topBandFraction: 0.18,
      bottomBandFraction: 0.78,
      targetAlignment: 0.35,
    );
  }

  @override
  void dispose() {
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _clearTextCache();
    super.dispose();
  }
}
