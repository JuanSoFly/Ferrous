import 'dart:math' as math;
import 'package:flutter/material.dart';

class ContinuousChunkRef {
  final int chapterIndex;
  final int chunkIndex;

  const ContinuousChunkRef(this.chapterIndex, this.chunkIndex);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ContinuousChunkRef &&
        other.chapterIndex == chapterIndex &&
        other.chunkIndex == chunkIndex;
  }

  @override
  int get hashCode => Object.hash(chapterIndex, chunkIndex);

  @override
  String toString() => 'ContinuousChunkRef($chapterIndex, $chunkIndex)';
}

/// Maps flat reverse/forward sliver indices around an `(anchorChapter, anchorChunk)`
/// center point for O(1)-entry bidirectional `CustomScrollView` rendering.
class ContinuousChunkPlan {
  final List<int> chapterChunkCounts;
  final int anchorChapter;
  final int anchorChunk;
  final List<int> _prefixSums;
  final int anchorFlatIndex;

  ContinuousChunkPlan._({
    required this.chapterChunkCounts,
    required this.anchorChapter,
    required this.anchorChunk,
    required List<int> prefixSums,
    required this.anchorFlatIndex,
  }) : _prefixSums = prefixSums;

  factory ContinuousChunkPlan({
    required List<int> chapterChunkCounts,
    required int anchorChapter,
    required int anchorChunk,
  }) {
    final normalizedCounts = List<int>.generate(
      chapterChunkCounts.length,
      (i) => math.max(1, chapterChunkCounts[i]),
      growable: false,
    );
    final prefixSums = List<int>.filled(normalizedCounts.length + 1, 0);
    for (int i = 0; i < normalizedCounts.length; i++) {
      prefixSums[i + 1] = prefixSums[i] + normalizedCounts[i];
    }

    if (normalizedCounts.isEmpty) {
      return ContinuousChunkPlan._(
        chapterChunkCounts: const [],
        anchorChapter: 0,
        anchorChunk: 0,
        prefixSums: prefixSums,
        anchorFlatIndex: 0,
      );
    }

    final safeChapter = anchorChapter.clamp(0, normalizedCounts.length - 1);
    final safeChunk = anchorChunk.clamp(0, normalizedCounts[safeChapter] - 1);
    final anchorFlat = prefixSums[safeChapter] + safeChunk;

    return ContinuousChunkPlan._(
      chapterChunkCounts: normalizedCounts,
      anchorChapter: safeChapter,
      anchorChunk: safeChunk,
      prefixSums: prefixSums,
      anchorFlatIndex: anchorFlat,
    );
  }

  int get chapterCount => chapterChunkCounts.length;
  int get totalChunks => _prefixSums.isEmpty ? 0 : _prefixSums.last;
  int get reverseItemCount => anchorFlatIndex;
  int get forwardItemCount => math.max(0, totalChunks - anchorFlatIndex);

  int chunkCountForChapter(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= chapterChunkCounts.length) return 1;
    return chapterChunkCounts[chapterIndex];
  }

  ContinuousChunkRef resolveFlat(int flatIndex) {
    if (chapterChunkCounts.isEmpty) {
      return const ContinuousChunkRef(0, 0);
    }
    final clamped = flatIndex.clamp(0, totalChunks - 1);
    int low = 0;
    int high = chapterChunkCounts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (_prefixSums[mid] <= clamped) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    final chunkIdx = clamped - _prefixSums[low];
    return ContinuousChunkRef(low, chunkIdx);
  }

  /// Resolves a reverse-sliver index (`0` = immediately before anchor,
  /// `reverseItemCount - 1` = `(0, 0)`).
  ContinuousChunkRef resolveReverse(int reverseIdx) {
    return resolveFlat(anchorFlatIndex - 1 - reverseIdx);
  }

  /// Resolves a forward/center-sliver index (`0` = anchor chunk).
  ContinuousChunkRef resolveForward(int forwardIdx) {
    return resolveFlat(anchorFlatIndex + forwardIdx);
  }

  /// Binary-searches [chunkOffsets] for the largest chunk index whose start
  /// offset is `<= charOffset`.
  static int findChunkIndexForCharOffset(List<int> chunkOffsets, int charOffset) {
    if (chunkOffsets.isEmpty || charOffset <= 0) return 0;
    int low = 0;
    int high = chunkOffsets.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (chunkOffsets[mid] <= charOffset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }
}

class MountedChaptersScan {
  final int? minMounted;
  final double minMountedTop;
  final int? maxMounted;
  final double maxMountedBottom;
  final int? chapterAtAnchor;
  final double anchorChapterTop;
  final double anchorChapterHeight;

  const MountedChaptersScan({
    required this.minMounted,
    required this.minMountedTop,
    required this.maxMounted,
    required this.maxMountedBottom,
    required this.chapterAtAnchor,
    required this.anchorChapterTop,
    required this.anchorChapterHeight,
  });
}

class NextUnmountedJump {
  final double nextOffset;
  final double? newLower;
  final double? newUpper;
  final bool reachedEnd;

  const NextUnmountedJump({
    required this.nextOffset,
    required this.newLower,
    required this.newUpper,
    required this.reachedEnd,
  });
}

/// Shared continuous vertical scroll geometry, chapter height estimation,
/// bounded directional seeking, and chunk-precision anchor mapping across
/// reflowable book formats (EPUB, MOBI, TXT).
class ContinuousScrollHelper {
  static const double chapterSpacing = 48.0;
  static const double defaultAvgPxPerChar = 0.38;
  static const double minTextChapterHeight = 320.0;
  static const double minMediaChapterHeight = 800.0;

  static final RegExp _mediaTagRegex = RegExp(
    r'<(?:img|svg|image)\b',
    caseSensitive: false,
  );

  /// Top reading anchor inside the viewport (shared between scroll save/restore
  /// and paged-to-continuous handoff so both modes align to the top lines).
  static double topReadingAnchorOffset(double viewportHeight) {
    if (viewportHeight <= 0) return 0.0;
    return math.min(viewportHeight * 0.12, 72.0);
  }

  static bool hasEmbeddedMedia(String html) {
    if (html.isEmpty) return false;
    return _mediaTagRegex.hasMatch(html);
  }

  static double computeAveragePxPerChar({
    required Map<int, double> chapterHeights,
    required int chapterCount,
    required int Function(int index) charLengthAt,
  }) {
    double totalMeasuredHeight = 0.0;
    int totalMeasuredChars = 0;

    for (final entry in chapterHeights.entries) {
      final idx = entry.key;
      if (idx >= 0 && idx < chapterCount) {
        final chars = charLengthAt(idx);
        // Ignore very short cover/map/title sections so image aspect ratios do
        // not wildly skew the prose px/char average.
        if (chars >= 400 && entry.value > 0) {
          totalMeasuredHeight += entry.value;
          totalMeasuredChars += chars;
        }
      }
    }

    if (totalMeasuredChars > 0 && totalMeasuredHeight > 0) {
      return (totalMeasuredHeight / totalMeasuredChars).clamp(0.15, 1.5);
    }
    return defaultAvgPxPerChar;
  }

  static double estimateChapterHeight({
    required int index,
    required Map<int, double> chapterHeights,
    required int chapterCount,
    required double avgPxPerChar,
    required int Function(int index) charLengthAt,
    String Function(int index)? htmlAt,
  }) {
    final measured = chapterHeights[index];
    if (measured != null && measured > 0) {
      return measured;
    }
    if (index >= 0 && index < chapterCount) {
      final chars = charLengthAt(index);
      final rawEst = chars * avgPxPerChar;
      final isMedia = htmlAt != null && hasEmbeddedMedia(htmlAt(index));
      final floorHeight = isMedia ? minMediaChapterHeight : minTextChapterHeight;
      return math.max(rawEst, floorHeight);
    }
    return 2000.0;
  }

  static double estimateScrollOffsetForChapter({
    required int chapterIndex,
    required double progress,
    required Map<int, double> chapterHeights,
    required int chapterCount,
    required int Function(int index) charLengthAt,
    String Function(int index)? htmlAt,
  }) {
    if (chapterIndex <= 0 && progress <= 0.0) return 0.0;

    final avgPxPerChar = computeAveragePxPerChar(
      chapterHeights: chapterHeights,
      chapterCount: chapterCount,
      charLengthAt: charLengthAt,
    );

    double offset = 0.0;
    for (int i = 0; i < chapterIndex; i++) {
      offset += estimateChapterHeight(
            index: i,
            chapterHeights: chapterHeights,
            chapterCount: chapterCount,
            avgPxPerChar: avgPxPerChar,
            charLengthAt: charLengthAt,
            htmlAt: htmlAt,
          ) +
          chapterSpacing;
    }

    if (progress > 0.0) {
      final currentHeight = estimateChapterHeight(
        index: chapterIndex,
        chapterHeights: chapterHeights,
        chapterCount: chapterCount,
        avgPxPerChar: avgPxPerChar,
        charLengthAt: charLengthAt,
        htmlAt: htmlAt,
      );
      offset += currentHeight * progress.clamp(0.0, 1.0);
    }

    return offset;
  }

  static double estimateSpanHeight({
    required int fromIndex,
    required int toIndexExclusive,
    required Map<int, double> chapterHeights,
    required int chapterCount,
    required int Function(int index) charLengthAt,
    String Function(int index)? htmlAt,
  }) {
    if (toIndexExclusive <= fromIndex) return 0.0;
    final avgPxPerChar = computeAveragePxPerChar(
      chapterHeights: chapterHeights,
      chapterCount: chapterCount,
      charLengthAt: charLengthAt,
    );

    double total = 0.0;
    for (int i = fromIndex; i < toIndexExclusive; i++) {
      total += estimateChapterHeight(
            index: i,
            chapterHeights: chapterHeights,
            chapterCount: chapterCount,
            avgPxPerChar: avgPxPerChar,
            charLengthAt: charLengthAt,
            htmlAt: htmlAt,
          ) +
          chapterSpacing;
    }
    return total;
  }

  static double resolveScrollableTop(ScrollController scrollController) {
    final scrollableBox = scrollController
        .position.context.notificationContext
        ?.findRenderObject() as RenderBox?;
    if (scrollableBox != null &&
        scrollableBox.attached &&
        scrollableBox.hasSize) {
      return scrollableBox.localToGlobal(Offset.zero).dy;
    }
    return 0.0;
  }

  static MountedChaptersScan scanMountedChapters({
    required List<GlobalKey> chapterKeys,
    required double scrollableTop,
    required double currentOffset,
    required double anchorY,
    required void Function(int index, double height) onMeasure,
  }) {
    int? minMounted;
    double minMountedTop = 0.0;
    int? maxMounted;
    double maxMountedBottom = 0.0;
    int? chapterAtAnchor;
    double anchorChapterTop = 0.0;
    double anchorChapterHeight = 0.0;
    double? firstBelowTop;
    int? firstBelowIdx;
    double firstBelowHeight = 0.0;
    double? lastAboveTop;
    int? lastAboveIdx;
    double lastAboveHeight = 0.0;

    for (int i = 0; i < chapterKeys.length; i++) {
      final box = chapterKeys[i].currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize || box.size.height <= 0) {
        continue;
      }

      final h = box.size.height;
      onMeasure(i, h);

      final top = currentOffset + (box.localToGlobal(Offset.zero).dy - scrollableTop);
      final bottom = top + h;

      if (minMounted == null) {
        minMounted = i;
        minMountedTop = top;
      }
      maxMounted = i;
      maxMountedBottom = bottom;

      if (anchorY >= top && anchorY < bottom) {
        chapterAtAnchor = i;
        anchorChapterTop = top;
        anchorChapterHeight = h;
      } else if (bottom <= anchorY) {
        lastAboveIdx = i;
        lastAboveTop = top;
        lastAboveHeight = h;
      } else if (firstBelowIdx == null && top > anchorY) {
        firstBelowIdx = i;
        firstBelowTop = top;
        firstBelowHeight = h;
      }
    }

    if (chapterAtAnchor == null && minMounted != null) {
      if (lastAboveIdx != null && (firstBelowIdx == null || anchorY > lastAboveTop! + lastAboveHeight)) {
        // Fallback when anchorY sits just past the last mounted chapter bottom
        // or in padding gaps.
        if (firstBelowIdx != null && (firstBelowTop! - anchorY) < (anchorY - (lastAboveTop! + lastAboveHeight))) {
          chapterAtAnchor = firstBelowIdx;
          anchorChapterTop = firstBelowTop;
          anchorChapterHeight = firstBelowHeight;
        } else {
          chapterAtAnchor = lastAboveIdx;
          anchorChapterTop = lastAboveTop!;
          anchorChapterHeight = lastAboveHeight;
        }
      } else if (firstBelowIdx != null) {
        chapterAtAnchor = firstBelowIdx;
        anchorChapterTop = firstBelowTop!;
        anchorChapterHeight = firstBelowHeight;
      }
    }

    return MountedChaptersScan(
      minMounted: minMounted,
      minMountedTop: minMountedTop,
      maxMounted: maxMounted,
      maxMountedBottom: maxMountedBottom,
      chapterAtAnchor: chapterAtAnchor,
      anchorChapterTop: anchorChapterTop,
      anchorChapterHeight: anchorChapterHeight,
    );
  }

  static ({int charOffset, double fraction}) resolveAnchorPositionInChapter({
    required int chapterIndex,
    required double chapterTop,
    required double chapterHeight,
    required double anchorY,
    required int plainTextLength,
    required List<int> chunkOffsets,
    required List<GlobalKey>? chunkKeys,
    required double scrollableTop,
    required double currentOffset,
  }) {
    if (plainTextLength <= 0) {
      return (charOffset: -1, fraction: 0.0);
    }

    final maxSafeChar = math.max(0, plainTextLength - 1);

    if (chunkKeys != null &&
        chunkOffsets.length > 1 &&
        chunkKeys.length == chunkOffsets.length) {
      double? firstChunkTop;
      double? lastChunkBottom;
      int? lastMountedIdx;

      for (int k = 0; k < chunkKeys.length; k++) {
        final box = chunkKeys[k].currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize || box.size.height <= 0) {
          continue;
        }
        final chunkTop = currentOffset + (box.localToGlobal(Offset.zero).dy - scrollableTop);
        final chunkHeight = box.size.height;
        final chunkBottom = chunkTop + chunkHeight;

        firstChunkTop ??= chunkTop;
        lastChunkBottom = chunkBottom;
        lastMountedIdx = k;

        if (anchorY < firstChunkTop) {
          return (charOffset: 0, fraction: 0.0);
        }

        if (anchorY >= chunkTop && anchorY <= chunkBottom) {
          final chunkStart = chunkOffsets[k];
          final chunkEnd =
              (k + 1 < chunkOffsets.length) ? chunkOffsets[k + 1] : plainTextLength;
          final inChunkFrac = ((anchorY - chunkTop) / chunkHeight).clamp(0.0, 1.0);
          final charOffset = (chunkStart + (chunkEnd - chunkStart) * inChunkFrac)
              .round()
              .clamp(0, maxSafeChar);
          final fraction =
              maxSafeChar > 0 ? (charOffset / maxSafeChar).clamp(0.0, 1.0) : 0.0;
          return (charOffset: charOffset, fraction: fraction);
        }
      }

      if (lastMountedIdx != null &&
          lastChunkBottom != null &&
          anchorY > lastChunkBottom) {
        final chunkStart = chunkOffsets[lastMountedIdx];
        final chunkEnd = (lastMountedIdx + 1 < chunkOffsets.length)
            ? chunkOffsets[lastMountedIdx + 1]
            : plainTextLength;
        final charOffset = chunkEnd.clamp(chunkStart, maxSafeChar);
        final fraction =
            maxSafeChar > 0 ? (charOffset / maxSafeChar).clamp(0.0, 1.0) : 0.0;
        return (charOffset: charOffset, fraction: fraction);
      }
    }

    if (anchorY <= chapterTop + 16.0 || chapterHeight <= 0) {
      return (charOffset: 0, fraction: 0.0);
    }

    final fraction = ((anchorY - chapterTop) / chapterHeight).clamp(0.0, 1.0);
    final charOffset = (plainTextLength * fraction).round().clamp(0, maxSafeChar);
    return (charOffset: charOffset, fraction: fraction);
  }

  static double resolveTargetOffsetInMountedChapter({
    required double chapterTop,
    required double chapterHeight,
    required int? targetCharOffset,
    required double targetFraction,
    required double viewportHeight,
    required int plainTextLength,
    required List<int> chunkOffsets,
    required List<GlobalKey>? chunkKeys,
    required double scrollableTop,
    required double currentOffset,
  }) {
    if ((targetCharOffset == null || targetCharOffset <= 0) &&
        targetFraction <= 0.0) {
      return chapterTop;
    }

    final anchorOffset = topReadingAnchorOffset(viewportHeight);

    if (targetCharOffset != null &&
        targetCharOffset > 0 &&
        chunkKeys != null &&
        chunkOffsets.length > 1 &&
        chunkKeys.length == chunkOffsets.length) {
      int targetChunkIdx = 0;
      for (int k = 0; k < chunkOffsets.length; k++) {
        if (chunkOffsets[k] <= targetCharOffset) {
          targetChunkIdx = k;
        } else {
          break;
        }
      }

      final chunkBox =
          chunkKeys[targetChunkIdx].currentContext?.findRenderObject() as RenderBox?;
      if (chunkBox != null &&
          chunkBox.attached &&
          chunkBox.hasSize &&
          chunkBox.size.height > 0) {
        final chunkTop =
            currentOffset + (chunkBox.localToGlobal(Offset.zero).dy - scrollableTop);
        final chunkStart = chunkOffsets[targetChunkIdx];
        final chunkEnd = (targetChunkIdx + 1 < chunkOffsets.length)
            ? chunkOffsets[targetChunkIdx + 1]
            : plainTextLength;
        final inChunkFrac = (chunkEnd > chunkStart)
            ? ((targetCharOffset - chunkStart) / (chunkEnd - chunkStart))
                .clamp(0.0, 1.0)
            : 0.0;
        return (chunkTop + chunkBox.size.height * inChunkFrac - anchorOffset)
            .clamp(chapterTop, chapterTop + chapterHeight);
      }
    }

    return (chapterTop +
            chapterHeight * targetFraction.clamp(0.0, 1.0) -
            anchorOffset)
        .clamp(chapterTop, chapterTop + chapterHeight);
  }

  /// Coordinate-system-agnostic viewport scan over mounted chunk keys (works
  /// identically for negative, zero, and positive centered `ScrollController` offsets).
  static ({
    int chapterIndex,
    int chunkIndex,
    int charOffset,
    double fraction,
  })? resolveAnchorPositionFromMountedChunks({
    required Map<int, List<GlobalKey>> chapterChunkKeys,
    required double scrollableTop,
    required double viewportHeight,
    required int Function(int chapterIndex) plainTextLengthAt,
    required List<int> Function(int chapterIndex) chunkOffsetsAt,
  }) {
    final anchorRelY = topReadingAnchorOffset(viewportHeight);

    int? hitChapter;
    int? hitChunk;
    double hitTop = 0.0;
    double hitHeight = 0.0;

    int? lastAboveChapter;
    int? lastAboveChunk;
    double lastAboveBottom = double.negativeInfinity;

    int? firstBelowChapter;
    int? firstBelowChunk;
    double firstBelowTop = double.infinity;

    for (final entry in chapterChunkKeys.entries) {
      final chapterIdx = entry.key;
      final keys = entry.value;
      for (int k = 0; k < keys.length; k++) {
        final box = keys[k].currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize || box.size.height <= 0) {
          continue;
        }
        final relTop = box.localToGlobal(Offset.zero).dy - scrollableTop;
        final h = box.size.height;
        final relBottom = relTop + h;

        if (anchorRelY >= relTop && anchorRelY < relBottom) {
          hitChapter = chapterIdx;
          hitChunk = k;
          hitTop = relTop;
          hitHeight = h;
          break;
        } else if (relBottom <= anchorRelY && relBottom > lastAboveBottom) {
          lastAboveBottom = relBottom;
          lastAboveChapter = chapterIdx;
          lastAboveChunk = k;
        } else if (relTop > anchorRelY && relTop < firstBelowTop) {
          firstBelowTop = relTop;
          firstBelowChapter = chapterIdx;
          firstBelowChunk = k;
        }
      }
      if (hitChapter != null) break;
    }

    if (hitChapter == null) {
      if (lastAboveChapter != null && firstBelowChapter != null) {
        final distAbove = anchorRelY - lastAboveBottom;
        final distBelow = firstBelowTop - anchorRelY;
        if (distBelow <= distAbove) {
          hitChapter = firstBelowChapter;
          hitChunk = firstBelowChunk;
          hitTop = firstBelowTop;
          hitHeight = 1.0;
        } else {
          hitChapter = lastAboveChapter;
          hitChunk = lastAboveChunk;
          hitTop = lastAboveBottom - 1.0;
          hitHeight = 1.0;
        }
      } else if (firstBelowChapter != null) {
        hitChapter = firstBelowChapter;
        hitChunk = firstBelowChunk;
        hitTop = firstBelowTop;
        hitHeight = 1.0;
      } else if (lastAboveChapter != null) {
        hitChapter = lastAboveChapter;
        hitChunk = lastAboveChunk;
        hitTop = lastAboveBottom - 1.0;
        hitHeight = 1.0;
      } else {
        return null;
      }
    }

    final chapterIdx = hitChapter;
    final chunkIdx = hitChunk!;
    final plainLen = plainTextLengthAt(chapterIdx);
    if (plainLen <= 0) {
      return (
        chapterIndex: chapterIdx,
        chunkIndex: chunkIdx,
        charOffset: -1,
        fraction: 0.0,
      );
    }

    final maxSafeChar = math.max(0, plainLen - 1);
    final offsets = chunkOffsetsAt(chapterIdx);
    final chunkStart = (chunkIdx < offsets.length) ? offsets[chunkIdx] : 0;
    final chunkEnd = (chunkIdx + 1 < offsets.length) ? offsets[chunkIdx + 1] : plainLen;
    final inChunkFrac = hitHeight > 0
        ? ((anchorRelY - hitTop) / hitHeight).clamp(0.0, 1.0)
        : 0.0;
    final charOffset = (chunkStart + (chunkEnd - chunkStart) * inChunkFrac)
        .round()
        .clamp(0, maxSafeChar);
    final fraction = maxSafeChar > 0 ? (charOffset / maxSafeChar).clamp(0.0, 1.0) : 0.0;

    return (
      chapterIndex: chapterIdx,
      chunkIndex: chunkIdx,
      charOffset: charOffset,
      fraction: fraction,
    );
  }

  /// Computes the exact scroll offset required to align [targetCharOffset]
  /// inside a mounted chunk to [topReadingAnchorOffset], clamped strictly to
  /// `[minScrollExtent, maxScrollExtent]` (supporting negative centered offsets).
  static double? resolveTargetOffsetInMountedChunk({
    required GlobalKey chunkKey,
    required int chunkIndex,
    required int? targetCharOffset,
    required int chunkStart,
    required int chunkEnd,
    required double viewportHeight,
    required double scrollableTop,
    required double currentOffset,
    required double minScrollExtent,
    required double maxScrollExtent,
  }) {
    final box = chunkKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize || box.size.height <= 0) {
      return null;
    }

    final relTop = box.localToGlobal(Offset.zero).dy - scrollableTop;
    final chunkTopOffset = currentOffset + relTop;

    final double ideal;
    if ((targetCharOffset == null || targetCharOffset <= 0) && chunkIndex == 0) {
      ideal = chunkTopOffset;
    } else {
      final anchorOffset = topReadingAnchorOffset(viewportHeight);
      final target = targetCharOffset ?? chunkStart;
      final inChunkFrac = (chunkEnd > chunkStart)
          ? ((target - chunkStart) / (chunkEnd - chunkStart)).clamp(0.0, 1.0)
          : 0.0;
      ideal = chunkTopOffset + box.size.height * inChunkFrac - anchorOffset;
    }

    final lower = math.min(minScrollExtent, maxScrollExtent);
    final upper = math.max(minScrollExtent, maxScrollExtent);
    return ideal.clamp(lower, upper);
  }

  static NextUnmountedJump computeNextUnmountedJump({
    required int targetIndex,
    required double targetFraction,
    required int chapterCount,
    required double currentOffset,
    required double maxExtent,
    required double viewportHeight,
    required MountedChaptersScan scan,
    required double? lowerBound,
    required double? upperBound,
    required Map<int, double> chapterHeights,
    required int Function(int index) charLengthAt,
    String Function(int index)? htmlAt,
  }) {
    final minMounted = scan.minMounted;
    final maxMounted = scan.maxMounted;

    if (minMounted == null || maxMounted == null) {
      final initialEst = estimateScrollOffsetForChapter(
        chapterIndex: targetIndex,
        progress: targetFraction,
        chapterHeights: chapterHeights,
        chapterCount: chapterCount,
        charLengthAt: charLengthAt,
        htmlAt: htmlAt,
      ).clamp(0.0, maxExtent);
      return NextUnmountedJump(
        nextOffset: initialEst,
        newLower: lowerBound,
        newUpper: upperBound,
        reachedEnd: false,
      );
    }

    final avgPxPerChar = computeAveragePxPerChar(
      chapterHeights: chapterHeights,
      chapterCount: chapterCount,
      charLengthAt: charLengthAt,
    );

    if (targetIndex > maxMounted) {
      double remainingEstimate = estimateSpanHeight(
        fromIndex: maxMounted + 1,
        toIndexExclusive: targetIndex,
        chapterHeights: chapterHeights,
        chapterCount: chapterCount,
        charLengthAt: charLengthAt,
        htmlAt: htmlAt,
      );
      if (targetFraction > 0.0) {
        remainingEstimate += estimateChapterHeight(
              index: targetIndex,
              chapterHeights: chapterHeights,
              chapterCount: chapterCount,
              avgPxPerChar: avgPxPerChar,
              charLengthAt: charLengthAt,
              htmlAt: htmlAt,
            ) *
            targetFraction.clamp(0.0, 1.0);
      }

      double desired = scan.maxMountedBottom + remainingEstimate;
      final double newLower = (lowerBound == null)
          ? scan.maxMountedBottom
          : math.max(lowerBound, scan.maxMountedBottom);
      double? activeUpper = upperBound;
      // Discard stale upper bound if ListView re-anchored its coordinate frame.
      if (activeUpper != null && newLower >= activeUpper) {
        activeUpper = null;
      }

      if (activeUpper != null && (desired >= activeUpper || desired <= newLower)) {
        desired = (newLower + activeUpper) / 2.0;
      }

      final minStep = currentOffset + math.max(viewportHeight * 0.85, 200.0);
      if (desired < minStep) {
        desired = math.max(desired, math.min(scan.maxMountedBottom, minStep));
      }
      if ((desired - currentOffset).abs() < 2.0) {
        desired = minStep;
      }

      final nextOffset = desired.clamp(0.0, maxExtent);
      final hitEnd = nextOffset <= currentOffset + 1.0 &&
          currentOffset >= maxExtent - 1.0 &&
          maxMounted >= chapterCount - 1;

      return NextUnmountedJump(
        nextOffset: nextOffset,
        newLower: newLower,
        newUpper: activeUpper,
        reachedEnd: hitEnd,
      );
    }

    if (targetIndex < minMounted) {
      double backEstimate = estimateSpanHeight(
        fromIndex: targetIndex,
        toIndexExclusive: minMounted,
        chapterHeights: chapterHeights,
        chapterCount: chapterCount,
        charLengthAt: charLengthAt,
        htmlAt: htmlAt,
      );
      if (targetFraction > 0.0) {
        final targetEstHeight = estimateChapterHeight(
          index: targetIndex,
          chapterHeights: chapterHeights,
          chapterCount: chapterCount,
          avgPxPerChar: avgPxPerChar,
          charLengthAt: charLengthAt,
          htmlAt: htmlAt,
        );
        backEstimate = math.max(
          0.0,
          backEstimate - targetEstHeight * targetFraction.clamp(0.0, 1.0),
        );
      }

      double desired = scan.minMountedTop - backEstimate;
      final double newUpper = (upperBound == null)
          ? scan.minMountedTop
          : math.min(upperBound, scan.minMountedTop);
      double? activeLower = lowerBound;
      // Discard stale lower bound if ListView re-anchored its coordinate frame.
      if (activeLower != null && newUpper <= activeLower) {
        activeLower = null;
      }

      if (activeLower != null && (desired <= activeLower || desired >= newUpper)) {
        desired = (activeLower + newUpper) / 2.0;
      }

      if ((currentOffset - desired).abs() < 2.0) {
        desired = math.max(
          0.0,
          currentOffset - math.max(viewportHeight * 0.85, 200.0),
        );
      }

      final double nextOffset = currentOffset <= 0.5
          ? 0.0
          : desired.clamp(0.0, math.max(0.0, currentOffset - 1.0));

      return NextUnmountedJump(
        nextOffset: nextOffset,
        newLower: activeLower,
        newUpper: newUpper,
        reachedEnd: currentOffset <= 0.5,
      );
    }

    final midOffset =
        ((scan.minMountedTop + scan.maxMountedBottom) / 2.0).clamp(0.0, maxExtent);
    return NextUnmountedJump(
      nextOffset: midOffset,
      newLower: lowerBound,
      newUpper: upperBound,
      reachedEnd: false,
    );
  }
}
