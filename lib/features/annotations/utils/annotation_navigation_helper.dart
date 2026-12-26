import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/book_format.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/features/reader/reader_screen.dart';

/// Shared navigation helpers for safely peeking into a book at an annotation's
/// location from both [AnnotationsHubScreen] and notification deep-links.
class AnnotationNavigationHelper {
  AnnotationNavigationHelper._();

  static bool supportsSafeJump(Book book) {
    final format = BookFormat.fromString(book.format);
    return format == BookFormat.epub ||
        format == BookFormat.mobi ||
        format == BookFormat.azw ||
        format == BookFormat.azw3 ||
        format == BookFormat.txt;
  }

  static void openAnnotationSafeJump(
    BuildContext context,
    Book book,
    Annotation annotation,
  ) {
    final latestBook = context.read<BookRepository>().getBook(book.id) ?? book;
    final targetChapter =
        annotation.chapterIndex >= 0 ? annotation.chapterIndex : 0;
    final targetBook = latestBook.copyWith(
      sectionIndex: targetChapter,
      currentPage: targetChapter,
      scrollPosition: 0.0,
      lastReadingSentenceStart: annotation.startOffset,
      lastReadingSentenceEnd: annotation.endOffset,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ReaderScreen(
          book: targetBook,
          previewJump: AnnotationPreviewJump(
            savedSectionIndex: latestBook.sectionIndex,
            targetChapterIndex: targetChapter,
            targetOffset: annotation.startOffset,
            targetText: annotation.selectedText,
          ),
        ),
      ),
    );
  }
}
