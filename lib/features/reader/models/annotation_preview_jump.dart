import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';

/// Metadata for opening a reader at an annotated passage without
/// overwriting the user's saved reading progress.
class AnnotationPreviewJump {
  final int savedSectionIndex;
  final int targetChapterIndex;
  final int targetOffset;
  final String targetText;

  const AnnotationPreviewJump({
    required this.savedSectionIndex,
    required this.targetChapterIndex,
    required this.targetOffset,
    required this.targetText,
  });
}

class _PendingProgressUpdate {
  final String id;
  int? currentPage;
  int? totalPages;
  int? sectionIndex;
  double? scrollPosition;
  ReadingMode? readingMode;
  int? lastReadingSentenceStart;
  int? lastReadingSentenceEnd;
  int? lastTtsSentenceStart;
  int? lastTtsSentenceEnd;
  int? lastTtsPage;
  int? lastTtsSection;
  bool shouldNotify = false;

  _PendingProgressUpdate(this.id);

  void merge({
    int? currentPage,
    int? totalPages,
    int? sectionIndex,
    double? scrollPosition,
    ReadingMode? readingMode,
    int? lastReadingSentenceStart,
    int? lastReadingSentenceEnd,
    int? lastTtsSentenceStart,
    int? lastTtsSentenceEnd,
    int? lastTtsPage,
    int? lastTtsSection,
    bool notify = false,
  }) {
    if (currentPage != null) this.currentPage = currentPage;
    if (totalPages != null) this.totalPages = totalPages;
    if (sectionIndex != null) this.sectionIndex = sectionIndex;
    if (scrollPosition != null) this.scrollPosition = scrollPosition;
    if (readingMode != null) this.readingMode = readingMode;
    if (lastReadingSentenceStart != null) {
      this.lastReadingSentenceStart = lastReadingSentenceStart;
    }
    if (lastReadingSentenceEnd != null) {
      this.lastReadingSentenceEnd = lastReadingSentenceEnd;
    }
    if (lastTtsSentenceStart != null) {
      this.lastTtsSentenceStart = lastTtsSentenceStart;
    }
    if (lastTtsSentenceEnd != null) {
      this.lastTtsSentenceEnd = lastTtsSentenceEnd;
    }
    if (lastTtsPage != null) this.lastTtsPage = lastTtsPage;
    if (lastTtsSection != null) this.lastTtsSection = lastTtsSection;
    if (notify) shouldNotify = true;
  }
}

/// Wraps [BookRepository] so reading-progress writes are buffered and
/// suppressed from Hive while [isProgressLocked] is true (during an
/// annotation safe-jump peek).
class ProgressLockedBookRepository implements BookRepository {
  final BookRepository _inner;
  bool isProgressLocked = true;
  _PendingProgressUpdate? _pending;

  ProgressLockedBookRepository(this._inner);

  @override
  Box<Book> get box => _inner.box;

  @override
  Future<void> init() => _inner.init();

  @override
  List<Book> getAllBooks() => _inner.getAllBooks();

  @override
  Book? getBook(String id) => _inner.getBook(id);

  @override
  Future<void> addBook(Book book) => _inner.addBook(book);

  @override
  Future<void> addBooks(List<Book> books) => _inner.addBooks(books);

  @override
  Future<void> replaceAllBooks(List<Book> books) =>
      _inner.replaceAllBooks(books);

  @override
  Future<void> upsertBooks(List<Book> books) => _inner.upsertBooks(books);

  @override
  Future<void> updateBook(Book book) async {
    if (!isProgressLocked) {
      await _inner.updateBook(book);
      return;
    }
    // Preserve saved reading progress if a reader performs lazy metadata healing
    // (e.g. MOBI title/author/cover updates) while progress is locked.
    final existing = _inner.getBook(book.id);
    if (existing == null) {
      await _inner.updateBook(book);
      return;
    }
    final merged = existing.copyWith(
      title: book.title,
      author: book.author,
      coverPath: book.coverPath,
    );
    await _inner.updateBook(merged);
  }

  @override
  Future<void> deleteBook(String id, {bool deleteFile = false}) =>
      _inner.deleteBook(id, deleteFile: deleteFile);

  @override
  Future<void> deleteBooks(Iterable<String> ids, {bool deleteFiles = false}) =>
      _inner.deleteBooks(ids, deleteFiles: deleteFiles);

  @override
  List<Book> getRecentBooks({int limit = 10}) =>
      _inner.getRecentBooks(limit: limit);

  @override
  bool bookExists({String? filePath, String? sourceUri}) =>
      _inner.bookExists(filePath: filePath, sourceUri: sourceUri);

  @override
  Book? findBookByPathOrUri({String? filePath, String? sourceUri}) =>
      _inner.findBookByPathOrUri(filePath: filePath, sourceUri: sourceUri);

  @override
  Future<int> generateCovers(String coversDir) =>
      _inner.generateCovers(coversDir);

  @override
  Future<void> updateCoverPath(String id, String coverPath) =>
      _inner.updateCoverPath(id, coverPath);

  @override
  bool get hasListeners => _inner.hasListeners;

  @override
  void addListener(VoidCallback listener) => _inner.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _inner.removeListener(listener);

  @override
  void notifyListeners() => _inner.notifyListeners();

  @override
  void dispose() {
    // Never dispose the wrapped application-level BookRepository.
  }

  Future<void> unlockAndFlush({Book? fallbackBook}) async {
    isProgressLocked = false;
    final pending = _pending;
    _pending = null;

    final id = pending?.id ?? fallbackBook?.id;
    if (id == null) return;

    await _inner.updateReadingProgress(
      id,
      currentPage: pending?.currentPage,
      totalPages: pending?.totalPages,
      sectionIndex: pending?.sectionIndex ?? fallbackBook?.sectionIndex,
      scrollPosition: pending?.scrollPosition ?? fallbackBook?.scrollPosition,
      readingMode: pending?.readingMode,
      lastReadingSentenceStart:
          pending?.lastReadingSentenceStart ?? fallbackBook?.lastReadingSentenceStart,
      lastReadingSentenceEnd:
          pending?.lastReadingSentenceEnd ?? fallbackBook?.lastReadingSentenceEnd,
      lastTtsSentenceStart: pending?.lastTtsSentenceStart,
      lastTtsSentenceEnd: pending?.lastTtsSentenceEnd,
      lastTtsPage: pending?.lastTtsPage,
      lastTtsSection: pending?.lastTtsSection,
    );
    if (pending?.shouldNotify == true) {
      _inner.notifyListeners();
    }
  }

  @override
  Future<void> updateReadingProgress(
    String id, {
    int? currentPage,
    int? totalPages,
    int? sectionIndex,
    double? scrollPosition,
    ReadingMode? readingMode,
    int? lastReadingSentenceStart,
    int? lastReadingSentenceEnd,
    int? lastTtsSentenceStart,
    int? lastTtsSentenceEnd,
    int? lastTtsPage,
    int? lastTtsSection,
  }) async {
    if (isProgressLocked) {
      _pending ??= _PendingProgressUpdate(id);
      _pending!.merge(
        currentPage: currentPage,
        totalPages: totalPages,
        sectionIndex: sectionIndex,
        scrollPosition: scrollPosition,
        readingMode: readingMode,
        lastReadingSentenceStart: lastReadingSentenceStart,
        lastReadingSentenceEnd: lastReadingSentenceEnd,
        lastTtsSentenceStart: lastTtsSentenceStart,
        lastTtsSentenceEnd: lastTtsSentenceEnd,
        lastTtsPage: lastTtsPage,
        lastTtsSection: lastTtsSection,
      );
      return;
    }
    await _inner.updateReadingProgress(
      id,
      currentPage: currentPage,
      totalPages: totalPages,
      sectionIndex: sectionIndex,
      scrollPosition: scrollPosition,
      readingMode: readingMode,
      lastReadingSentenceStart: lastReadingSentenceStart,
      lastReadingSentenceEnd: lastReadingSentenceEnd,
      lastTtsSentenceStart: lastTtsSentenceStart,
      lastTtsSentenceEnd: lastTtsSentenceEnd,
      lastTtsPage: lastTtsPage,
      lastTtsSection: lastTtsSection,
    );
  }

  @override
  Future<int> backfillMissingFileStats() => _inner.backfillMissingFileStats();

  @override
  Future<void> markBookOpened(String id) async {
    if (isProgressLocked) return;
    await _inner.markBookOpened(id);
  }

  @override
  Future<void> updateReadingProgressAndNotify(
    String id, {
    int? currentPage,
    int? totalPages,
  }) async {
    if (isProgressLocked) {
      _pending ??= _PendingProgressUpdate(id);
      _pending!.merge(
        currentPage: currentPage,
        totalPages: totalPages,
        notify: true,
      );
      return;
    }
    await _inner.updateReadingProgressAndNotify(
      id,
      currentPage: currentPage,
      totalPages: totalPages,
    );
  }
}
