import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/services/epub_cover_extractor.dart';
import 'package:ferrous/data/services/book_file_resolver.dart';
import 'package:ferrous/src/rust/api/covers.dart' as covers_api;

import 'package:ferrous/core/utils/performance.dart';

class BookRepository extends ChangeNotifier {
  static const String _boxName = 'books';

  Box<Book>? _box;

  Future<void> init() async {
    _box = await Hive.openBox<Book>(
      _boxName,
      compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
    );
  }

  Box<Book> get box {
    if (_box == null) {
      throw StateError('BookRepository not initialized. Call init() first.');
    }
    return _box!;
  }

  List<Book> getAllBooks() {
    return box.values.toList();
  }

  Book? getBook(String id) {
    return box.get(id);
  }

  Future<void> addBook(Book book) async {
    await box.put(book.id, book);
    notifyListeners();
  }

  Future<void> addBooks(List<Book> books) async {
    final Map<String, Book> bookMap = {for (var b in books) b.id: b};
    await box.putAll(bookMap);
    notifyListeners();
  }

  /// Replaces all stored books in a single batched write and notifies listeners once.
  Future<void> replaceAllBooks(List<Book> books) async {
    await box.clear();
    if (books.isNotEmpty) {
      final Map<String, Book> bookMap = {for (final b in books) b.id: b};
      await box.putAll(bookMap);
    }
    await box.flush();
    notifyListeners();
  }

  /// Inserts or updates [books] in a single batched write and notifies listeners once.
  Future<void> upsertBooks(List<Book> books) async {
    if (books.isEmpty) return;
    final Map<String, Book> bookMap = {for (final b in books) b.id: b};
    await box.putAll(bookMap);
    await box.flush();
    notifyListeners();
  }

  Future<void> updateBook(Book book) async {
    await box.put(book.id, book);
    notifyListeners();
  }

  Future<void> deleteBook(String id, {bool deleteFile = false}) async {
    await deleteBooks([id], deleteFiles: deleteFile);
  }

  Future<void> deleteBooks(Iterable<String> ids, {bool deleteFiles = false}) async {
    final idSet = ids.toSet();
    if (idSet.isEmpty) return;

    String? appDirPath;
    try {
      final appDir = await getApplicationDocumentsDirectory();
      appDirPath = appDir.path;
    } catch (_) {}

    for (final id in idSet) {
      final book = getBook(id);
      if (book != null) {
        if (deleteFiles && book.filePath.isNotEmpty) {
          try {
            final file = File(book.filePath);
            if (await file.exists()) {
              await file.delete();
            }
          } catch (e) {
            debugPrint('Error deleting book file at ${book.filePath}: $e');
          }
        }

        final coverPath = book.coverPath;
        if (coverPath != null && coverPath.isNotEmpty) {
          try {
            final coverFile = File(coverPath);
            if (await coverFile.exists()) {
              await coverFile.delete();
            }
          } catch (e) {
            debugPrint('Error deleting cover file at $coverPath: $e');
          }
        }

        if (appDirPath != null) {
          try {
            final defaultCover = File('$appDirPath/covers/$id.png');
            if (await defaultCover.exists()) {
              await defaultCover.delete();
            }
          } catch (e) {
            debugPrint('Error deleting default cover for $id: $e');
          }
        }
      }
    }

    await box.deleteAll(idSet);
    notifyListeners();
  }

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
    final book = getBook(id);
    if (book != null) {
      // Guard against corrupting totalPages to 0 if a valid positive totalPages is already recorded
      final effectiveTotalPages = (totalPages != null && totalPages > 0)
          ? totalPages
          : book.totalPages;
      final effectiveCurrentPage = currentPage != null
          ? (effectiveTotalPages > 0 ? currentPage.clamp(0, effectiveTotalPages - 1) : currentPage)
          : book.currentPage;

      final updated = book.copyWith(
        currentPage: effectiveCurrentPage,
        totalPages: effectiveTotalPages,
        sectionIndex: sectionIndex,
        scrollPosition: scrollPosition,
        readingMode: readingMode,
        lastReadingSentenceStart: lastReadingSentenceStart,
        lastReadingSentenceEnd: lastReadingSentenceEnd,
        lastTtsSentenceStart: lastTtsSentenceStart,
        lastTtsSentenceEnd: lastTtsSentenceEnd,
        lastTtsPage: lastTtsPage,
        lastTtsSection: lastTtsSection,
        lastOpened: DateTime.now(),
        hasBeenOpened: true,
      );
      await box.put(book.id, updated);
    }
  }

  /// Marks a book as genuinely opened and updates `lastOpened` without
  /// requiring a page turn or scroll event.
  Future<void> markBookOpened(String id) async {
    final book = getBook(id);
    if (book != null) {
      final updated = book.copyWith(
        hasBeenOpened: true,
        lastOpened: DateTime.now(),
      );
      await box.put(book.id, updated);
      notifyListeners();
    }
  }
  Future<void> updateReadingProgressAndNotify(
    String id, {
    int? currentPage,
    int? totalPages,
  }) async {
    await updateReadingProgress(id, currentPage: currentPage, totalPages: totalPages);
    notifyListeners();
  }

  List<Book> getRecentBooks({int limit = 10}) {
    final books = getAllBooks();
    books.sort((a, b) => b.lastOpened.compareTo(a.lastOpened));
    return books.take(limit).toList();
  }

  bool bookExists({String? filePath, String? sourceUri}) {
    return findBookByPathOrUri(filePath: filePath, sourceUri: sourceUri) != null;
  }

  Book? findBookByPathOrUri({String? filePath, String? sourceUri}) {
    for (final book in box.values) {
      if (sourceUri != null && sourceUri.isNotEmpty && book.sourceUri == sourceUri) {
        return book;
      }
      if (filePath != null && filePath.isNotEmpty && book.filePath == filePath) {
        return book;
      }
    }
    return null;
  }

  /// One-time background backfill for books missing cached `fileSize` or
  /// `fileLastModified`, avoiding synchronous `File.*Sync()` calls on the UI thread.
  /// Writes all updates in a single batched `putAll` and notifies listeners once.
  Future<int> backfillMissingFileStats() async {
    final books = getAllBooks();
    final updates = <String, Book>{};

    for (final book in books) {
      if (book.fileSize != null && book.fileLastModified != null) {
        continue;
      }
      if (book.filePath.isEmpty) {
        continue;
      }
      try {
        final file = File(book.filePath);
        if (!await file.exists()) {
          continue;
        }
        final stat = await file.stat();
        updates[book.id] = book.copyWith(
          fileSize: book.fileSize ?? stat.size,
          fileLastModified: book.fileLastModified ?? stat.modified,
        );
      } catch (e) {
        debugPrint('Failed to backfill file stats for ${book.id}: $e');
      }
    }

    if (updates.isNotEmpty) {
      await box.putAll(updates);
      notifyListeners();
    }
    return updates.length;
  }

  static final Semaphore _coverSemaphore = Semaphore(1);

  Future<int> generateCovers(String coversDir) async {
    final books = getAllBooks();
    final resolver = BookFileResolver();
    
    final List<Future<bool>> tasks = [];

    for (final book in books) {
      tasks.add(() async {
        final existingCoverPath = book.coverPath;
        final hasExistingCoverFile = existingCoverPath != null &&
            existingCoverPath.isNotEmpty &&
            await File(existingCoverPath).exists();

        final expectedCoverPath = '$coversDir/${book.id}.png';

        if (hasExistingCoverFile) {
          return false;
        }

        if (await File(expectedCoverPath).exists()) {
          final updated = book.copyWith(coverPath: expectedCoverPath);
          await box.put(book.id, updated);
          return true;
        }

        await _coverSemaphore.acquire();
        ResolvedBookFile? resolved;
        try {
          resolved = await resolver.resolve(book);
          await _extractCover(resolved.path, expectedCoverPath);

          final updated = book.copyWith(coverPath: expectedCoverPath);
          await box.put(book.id, updated);
          return true;
        } catch (e) {
          debugPrint('Cover Extraction failed for ${book.title}: $e');
          return false;
        } finally {
          if (resolved != null) {
            await resolver.release(resolved);
          }
          _coverSemaphore.release();
        }
      }());
    }

    final results = await Future.wait(tasks);
    final generated = results.where((r) => r).length;

    if (generated > 0) {
      notifyListeners();
    }

    return generated;
  }
  
  Future<void> updateCoverPath(String id, String coverPath) async {
    final book = getBook(id);
    if (book != null) {
      final updated = book.copyWith(coverPath: coverPath);
      await updateBook(updated);
    }
  }

  Future<void> _extractCover(String bookPath, String savePath) async {
    await measureAsync('extract_cover', () async {
      try {
        await covers_api.extractCover(bookPath: bookPath, savePath: savePath);
      } catch (e) {
        final format = bookPath.split('.').last.toLowerCase();
        if (format == 'epub') {
          final fallback = await EpubCoverExtractor.extractCover(bookPath, savePath);
          if (fallback != null) return;
        }
        rethrow;
      }
    }, metadata: {'format': bookPath.split('.').last});
  }
}
