import 'package:flutter/foundation.dart';
import 'package:ferrous/core/models/book.dart';

/// Lightweight metadata record for a book held open in the floating bubble stack.
///
/// Only ~2 KB in RAM per hibernated book; full reader widgets and GPU/PDFium/CBZ
/// caches are mounted exclusively for the single active book when expanded.
@immutable
class BubbleBookSlot {
  final String bookId;
  final String title;
  final String? coverPath;
  final String format;
  final String? filePath;
  final DateTime lastActivatedAt;

  const BubbleBookSlot({
    required this.bookId,
    required this.title,
    this.coverPath,
    required this.format,
    this.filePath,
    required this.lastActivatedAt,
  });

  factory BubbleBookSlot.fromBook(
    Book book, {
    DateTime? lastActivatedAt,
  }) {
    return BubbleBookSlot(
      bookId: book.id,
      title: book.title,
      coverPath: book.coverPath,
      format: book.format,
      filePath: book.filePath.isNotEmpty ? book.filePath : null,
      lastActivatedAt: lastActivatedAt ?? DateTime.now(),
    );
  }

  BubbleBookSlot copyWith({
    String? title,
    String? coverPath,
    bool clearCoverPath = false,
    String? format,
    String? filePath,
    bool clearFilePath = false,
    DateTime? lastActivatedAt,
  }) {
    return BubbleBookSlot(
      bookId: bookId,
      title: title ?? this.title,
      coverPath: clearCoverPath ? null : (coverPath ?? this.coverPath),
      format: format ?? this.format,
      filePath: clearFilePath ? null : (filePath ?? this.filePath),
      lastActivatedAt: lastActivatedAt ?? this.lastActivatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BubbleBookSlot &&
        other.bookId == bookId &&
        other.title == title &&
        other.coverPath == coverPath &&
        other.format == format &&
        other.filePath == filePath &&
        other.lastActivatedAt == lastActivatedAt;
  }

  @override
  int get hashCode => Object.hash(
        bookId,
        title,
        coverPath,
        format,
        filePath,
        lastActivatedAt,
      );
}
