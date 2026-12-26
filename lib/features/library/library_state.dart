import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/services/saf_service.dart';
import 'package:state_notifier/state_notifier.dart';
import 'package:uuid/uuid.dart';

enum BookViewMode {
  themeDefault,
  extraLargeIcons,
  largeIcons,
  mediumIcons,
  smallIcons,
  list,
  details,
  tiles,
  content;

  String get label {
    switch (this) {
      case BookViewMode.themeDefault:
        return 'Theme layout';
      case BookViewMode.extraLargeIcons:
        return 'Extra large icons';
      case BookViewMode.largeIcons:
        return 'Large icons';
      case BookViewMode.mediumIcons:
        return 'Medium icons';
      case BookViewMode.smallIcons:
        return 'Small icons';
      case BookViewMode.list:
        return 'List';
      case BookViewMode.details:
        return 'Details';
      case BookViewMode.tiles:
        return 'Tiles';
      case BookViewMode.content:
        return 'Content';
    }
  }

  String labelForDimension(DimensionConfig config) {
    if (this == BookViewMode.themeDefault) {
      return 'Theme layout (${config.name})';
    }
    return label;
  }

  IconData get icon {
    switch (this) {
      case BookViewMode.themeDefault:
        return Icons.dashboard_customize_outlined;
      case BookViewMode.extraLargeIcons:
        return Icons.photo_size_select_actual_outlined;
      case BookViewMode.largeIcons:
        return Icons.grid_view_rounded;
      case BookViewMode.mediumIcons:
        return Icons.grid_on_rounded;
      case BookViewMode.smallIcons:
        return Icons.view_compact_rounded;
      case BookViewMode.list:
        return Icons.view_list_rounded;
      case BookViewMode.details:
        return Icons.table_rows_outlined;
      case BookViewMode.tiles:
        return Icons.view_quilt_outlined;
      case BookViewMode.content:
        return Icons.view_stream_rounded;
    }
  }
}

enum SortType {
  name,
  fileName,
  fileFormat,
  fileSize,
  modifiedTime,
  dateRead,
}

enum SortOrder {
  ascending,
  descending,
}

SortOrder defaultSortOrderFor(SortType type) {
  switch (type) {
    case SortType.dateRead:
    case SortType.modifiedTime:
    case SortType.fileSize:
      return SortOrder.descending;
    case SortType.name:
    case SortType.fileName:
    case SortType.fileFormat:
      return SortOrder.ascending;
  }
}

class LibraryState {
  final bool isLoading;
  final List<Book> books;
  final String? error;
  final String? statusMessage;
  final String searchQuery;
  final Book? splitPendingBook;
  final bool isGeneratingCovers;
  final int totalCoversToGenerate;

  final SortType sortBy;
  final SortOrder sortOrder;
  final Set<String> selectedFormats;
  final BookViewMode viewMode;

  final bool filterNoAuthor;
  final bool filterNoCollection;
  final bool filterUnread;
  final Set<String> bookIdsInCollections;

  final bool isSelectionMode;
  final Set<String> selectedBookIds;

  // Eagerly memoized derived lists (populated in copyWith, preserved when unrelated fields change).
  final List<Book>? _cachedFilteredBooks;
  final List<Book>? _cachedContinueReadingBooks;

  const LibraryState({
    this.isLoading = false,
    this.books = const [],
    this.error,
    this.statusMessage,
    this.searchQuery = '',
    this.splitPendingBook,
    this.isGeneratingCovers = false,
    this.totalCoversToGenerate = 0,
    this.sortBy = SortType.dateRead,
    this.sortOrder = SortOrder.descending,
    this.selectedFormats = const {},
    this.viewMode = BookViewMode.themeDefault,
    this.filterNoAuthor = false,
    this.filterNoCollection = false,
    this.filterUnread = false,
    this.bookIdsInCollections = const {},
    this.isSelectionMode = false,
    this.selectedBookIds = const {},
    List<Book>? cachedFilteredBooks,
    List<Book>? cachedContinueReadingBooks,
  })  : _cachedFilteredBooks = cachedFilteredBooks,
        _cachedContinueReadingBooks = cachedContinueReadingBooks;

  int get selectedCount => selectedBookIds.length;
  bool isBookSelected(String id) => selectedBookIds.contains(id);
  bool get isAllSelected =>
      filteredBooks.isNotEmpty &&
      filteredBooks.every((book) => selectedBookIds.contains(book.id));

  LibraryState copyWith({
    bool? isLoading,
    List<Book>? books,
    String? error,
    String? statusMessage,
    String? searchQuery,
    Book? splitPendingBook,
    bool clearSplitPending = false,
    bool? isGeneratingCovers,
    int? totalCoversToGenerate,
    SortType? sortBy,
    SortOrder? sortOrder,
    Set<String>? selectedFormats,
    BookViewMode? viewMode,
    bool? filterNoAuthor,
    bool? filterNoCollection,
    bool? filterUnread,
    Set<String>? bookIdsInCollections,
    bool? isSelectionMode,
    Set<String>? selectedBookIds,
  }) {
    final newBooks = books ?? this.books;
    final newQuery = searchQuery ?? this.searchQuery;
    final newSortBy = sortBy ?? this.sortBy;
    final newSortOrder = sortOrder ?? this.sortOrder;
    final newSelectedFormats = selectedFormats ?? this.selectedFormats;
    final newViewMode = viewMode ?? this.viewMode;
    final newFilterNoAuthor = filterNoAuthor ?? this.filterNoAuthor;
    final newFilterNoCollection = filterNoCollection ?? this.filterNoCollection;
    final newFilterUnread = filterUnread ?? this.filterUnread;
    final newBookIdsInCollections = bookIdsInCollections ?? this.bookIdsInCollections;
    final newIsSelectionMode = isSelectionMode ?? this.isSelectionMode;
    final newSelectedBookIds = selectedBookIds ?? this.selectedBookIds;

    final booksChanged = !identical(newBooks, this.books);
    final queryChanged = newQuery != this.searchQuery;
    final sortByChanged = newSortBy != this.sortBy;
    final sortOrderChanged = newSortOrder != this.sortOrder;
    final formatsChanged = !identical(newSelectedFormats, this.selectedFormats);
    final noAuthorChanged = newFilterNoAuthor != this.filterNoAuthor;
    final noCollectionChanged = newFilterNoCollection != this.filterNoCollection;
    final unreadChanged = newFilterUnread != this.filterUnread;
    final collectionsChanged = !identical(newBookIdsInCollections, this.bookIdsInCollections);

    final filteredChanged = booksChanged ||
        queryChanged ||
        sortByChanged ||
        sortOrderChanged ||
        formatsChanged ||
        noAuthorChanged ||
        noCollectionChanged ||
        unreadChanged ||
        collectionsChanged ||
        _cachedFilteredBooks == null;

    final continueChanged = booksChanged ||
        queryChanged ||
        formatsChanged ||
        _cachedContinueReadingBooks == null;

    final nextFiltered = filteredChanged
        ? _computeFilteredBooks(
            books: newBooks,
            searchQuery: newQuery,
            sortBy: newSortBy,
            sortOrder: newSortOrder,
            selectedFormats: newSelectedFormats,
            filterNoAuthor: newFilterNoAuthor,
            filterNoCollection: newFilterNoCollection,
            filterUnread: newFilterUnread,
            bookIdsInCollections: newBookIdsInCollections,
          )
        : _cachedFilteredBooks;

    final nextContinue = continueChanged
        ? _computeContinueReadingBooks(
            books: newBooks,
            searchQuery: newQuery,
            selectedFormats: newSelectedFormats,
          )
        : _cachedContinueReadingBooks;

    return LibraryState(
      isLoading: isLoading ?? this.isLoading,
      books: newBooks,
      error: error,
      statusMessage: statusMessage,
      searchQuery: newQuery,
      splitPendingBook: clearSplitPending ? null : (splitPendingBook ?? this.splitPendingBook),
      isGeneratingCovers: isGeneratingCovers ?? this.isGeneratingCovers,
      totalCoversToGenerate: totalCoversToGenerate ?? this.totalCoversToGenerate,
      sortBy: newSortBy,
      sortOrder: newSortOrder,
      selectedFormats: newSelectedFormats,
      viewMode: newViewMode,
      filterNoAuthor: newFilterNoAuthor,
      filterNoCollection: newFilterNoCollection,
      filterUnread: newFilterUnread,
      bookIdsInCollections: newBookIdsInCollections,
      isSelectionMode: newIsSelectionMode,
      selectedBookIds: newSelectedBookIds,
      cachedFilteredBooks: nextFiltered,
      cachedContinueReadingBooks: nextContinue,
    );
  }

  /// Returns books filtered and sorted (cached per state transition).
  List<Book> get filteredBooks =>
      _cachedFilteredBooks ??
      _computeFilteredBooks(
        books: books,
        searchQuery: searchQuery,
        sortBy: sortBy,
        sortOrder: sortOrder,
        selectedFormats: selectedFormats,
        filterNoAuthor: filterNoAuthor,
        filterNoCollection: filterNoCollection,
        filterUnread: filterUnread,
        bookIdsInCollections: bookIdsInCollections,
      );

  /// Returns in-progress books matching active search/format filters (cached).
  List<Book> get continueReadingBooks =>
      _cachedContinueReadingBooks ??
      _computeContinueReadingBooks(
        books: books,
        searchQuery: searchQuery,
        selectedFormats: selectedFormats,
      );

  static String _fileNameOf(String path) {
    final slash = path.lastIndexOf('/');
    final backslash = path.lastIndexOf('\\');
    final sep = slash > backslash ? slash : backslash;
    return (sep >= 0 ? path.substring(sep + 1) : path).toLowerCase();
  }

  static int compareBooks(
    Book a,
    Book b,
    SortType sortBy,
    SortOrder sortOrder,
  ) {
    if (sortBy == SortType.dateRead) {
      // Rank genuinely opened books ahead of never-opened imports in both directions.
      if (a.hasBeenOpened != b.hasBeenOpened) {
        return a.hasBeenOpened ? -1 : 1;
      }
      final raw = a.hasBeenOpened
          ? a.lastOpened.compareTo(b.lastOpened)
          : a.addedAt.compareTo(b.addedAt);
      final directed = sortOrder == SortOrder.ascending ? raw : -raw;
      if (directed != 0) return directed;
      final titleCmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return titleCmp != 0 ? titleCmp : a.id.compareTo(b.id);
    }

    int comparison = 0;
    switch (sortBy) {
      case SortType.name:
        comparison = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        break;
      case SortType.fileName:
        comparison = _fileNameOf(a.filePath).compareTo(_fileNameOf(b.filePath));
        break;
      case SortType.fileFormat:
        comparison = a.format.toLowerCase().compareTo(b.format.toLowerCase());
        break;
      case SortType.fileSize:
        comparison = a.safeFileSize.compareTo(b.safeFileSize);
        break;
      case SortType.modifiedTime:
        comparison = a.safeFileLastModified.compareTo(b.safeFileLastModified);
        break;
      case SortType.dateRead:
        break;
    }
    final directed = sortOrder == SortOrder.ascending ? comparison : -comparison;
    if (directed != 0) return directed;
    final titleCmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    return titleCmp != 0 ? titleCmp : a.id.compareTo(b.id);
  }

  static List<Book> _computeFilteredBooks({
    required List<Book> books,
    required String searchQuery,
    required SortType sortBy,
    required SortOrder sortOrder,
    required Set<String> selectedFormats,
    required bool filterNoAuthor,
    required bool filterNoCollection,
    required bool filterUnread,
    required Set<String> bookIdsInCollections,
  }) {
    Iterable<Book> result = books;

    if (searchQuery.isNotEmpty) {
      final query = searchQuery.toLowerCase();
      result = result.where((book) {
        return book.title.toLowerCase().contains(query) ||
            book.author.toLowerCase().contains(query);
      });
    }

    if (selectedFormats.isNotEmpty) {
      result = result.where(
        (book) => selectedFormats.contains(book.format.toLowerCase()),
      );
    }

    if (filterNoAuthor) {
      result = result.where(
        (book) => book.author.isEmpty || book.author.toLowerCase() == 'unknown author',
      );
    }

    if (filterNoCollection) {
      result = result.where((book) => !bookIdsInCollections.contains(book.id));
    }

    if (filterUnread) {
      result = result.where((book) => book.progress == 0.0);
    }

    final sortedList = result.toList();
    sortedList.sort((a, b) => compareBooks(a, b, sortBy, sortOrder));
    return List<Book>.unmodifiable(sortedList);
  }

  static List<Book> _computeContinueReadingBooks({
    required List<Book> books,
    required String searchQuery,
    required Set<String> selectedFormats,
  }) {
    if (searchQuery.isNotEmpty) return const [];
    if (selectedFormats.isEmpty) {
      return List<Book>.unmodifiable(books.where((b) => b.isInProgress));
    }
    return List<Book>.unmodifiable(
      books.where(
        (b) => b.isInProgress && selectedFormats.contains(b.format.toLowerCase()),
      ),
    );
  }
}

typedef ImportResult = ({
  Book? singleBookToOpen,
  int addedCount,
  int duplicateCount,
  bool isCancelled,
});

class LibraryController extends StateNotifier<LibraryState> {
  static const String _settingsBoxName = 'settings';
  static const String _keyViewMode = 'book_view_mode';
  static const String _keySortBy = 'book_sort_by';
  static const String _keySortOrder = 'book_sort_order';

  final BookRepository _bookRepository;
  final CollectionRepository? _collectionRepository;
  final AnnotationRepository? _annotationRepository;
  final SafService _safService = SafService();
  bool _coverGenerationStarted = false;
  bool _fileStatsBackfillStarted = false;
  bool _userChangedViewMode = false;
  bool _userChangedSortBy = false;
  bool _userChangedSortOrder = false;
  Timer? _searchDebounce;
  StreamSubscription<BoxEvent>? _settingsSub;

  LibraryController(
    this._bookRepository, {
    CollectionRepository? collectionRepository,
    AnnotationRepository? annotationRepository,
  })  : _collectionRepository = collectionRepository,
        _annotationRepository = annotationRepository,
        super(const LibraryState()) {
    _bookRepository.addListener(_onBookRepositoryChanged);
    loadBooks();
    unawaited(_loadSavedPreferences());
    unawaited(_backfillFileStatsOnce());
    unawaited(_maybeGenerateMissingCovers());
  }

  Future<void> _backfillFileStatsOnce() async {
    if (_fileStatsBackfillStarted) return;
    _fileStatsBackfillStarted = true;
    try {
      await _bookRepository.backfillMissingFileStats();
    } catch (_) {}
  }

  Future<void> _loadSavedPreferences() async {
    try {
      final box = await Hive.openBox(
        _settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      if (!mounted) return;

      BookViewMode? loadedViewMode;
      if (!_userChangedViewMode) {
        final savedModeName = box.get(_keyViewMode) as String?;
        if (savedModeName != null) {
          loadedViewMode = _parseEnumByName(
            BookViewMode.values,
            savedModeName,
            fallback: BookViewMode.themeDefault,
          );
        }
      }

      SortType? loadedSortBy;
      if (!_userChangedSortBy) {
        final savedSortBy = box.get(_keySortBy) as String?;
        if (savedSortBy != null) {
          loadedSortBy = _parseEnumByName(
            SortType.values,
            savedSortBy,
            fallback: SortType.dateRead,
          );
        }
      }

      SortOrder? loadedSortOrder;
      if (!_userChangedSortOrder) {
        final savedSortOrder = box.get(_keySortOrder) as String?;
        if (savedSortOrder != null) {
          loadedSortOrder = _parseEnumByName(
            SortOrder.values,
            savedSortOrder,
            fallback: SortOrder.descending,
          );
        }
      }

      if (loadedViewMode != null || loadedSortBy != null || loadedSortOrder != null) {
        state = state.copyWith(
          viewMode: loadedViewMode,
          sortBy: loadedSortBy,
          sortOrder: loadedSortOrder,
        );
      }

      _settingsSub?.cancel();
      _settingsSub = box.watch().listen(_onSettingsBoxChanged);
    } catch (_) {
      // Graceful fallback to defaults
    }
  }

  void _onSettingsBoxChanged(BoxEvent event) {
    if (!mounted) return;
    final key = event.key;
    if (key != _keyViewMode && key != _keySortBy && key != _keySortOrder) {
      return;
    }

    if (key == _keyViewMode) {
      final raw = event.deleted ? null : event.value as String?;
      final nextMode = raw == null
          ? BookViewMode.themeDefault
          : _parseEnumByName(
              BookViewMode.values,
              raw,
              fallback: BookViewMode.themeDefault,
            );
      if (nextMode != state.viewMode) {
        state = state.copyWith(viewMode: nextMode);
      }
    } else if (key == _keySortBy) {
      final raw = event.deleted ? null : event.value as String?;
      final nextSortBy = raw == null
          ? SortType.dateRead
          : _parseEnumByName(
              SortType.values,
              raw,
              fallback: SortType.dateRead,
            );
      if (nextSortBy != state.sortBy) {
        state = state.copyWith(sortBy: nextSortBy);
      }
    } else if (key == _keySortOrder) {
      final raw = event.deleted ? null : event.value as String?;
      final nextSortOrder = raw == null
          ? SortOrder.descending
          : _parseEnumByName(
              SortOrder.values,
              raw,
              fallback: SortOrder.descending,
            );
      if (nextSortOrder != state.sortOrder) {
        state = state.copyWith(sortOrder: nextSortOrder);
      }
    }
  }

  static T _parseEnumByName<T extends Enum>(
    List<T> values,
    String name, {
    required T fallback,
  }) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return fallback;
  }

  Future<void> _persistSetting(String key, String value) async {
    try {
      final box = await Hive.openBox(
        _settingsBoxName,
        compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
      );
      await box.put(key, value);
    } catch (_) {}
  }

  Future<void> setViewMode(BookViewMode mode) async {
    _userChangedViewMode = true;
    state = state.copyWith(viewMode: mode);
    await _persistSetting(_keyViewMode, mode.name);
  }

  void _onBookRepositoryChanged() {
    loadBooks();
  }

  @override
  void dispose() {
    _bookRepository.removeListener(_onBookRepositoryChanged);
    _settingsSub?.cancel();
    _settingsSub = null;
    _searchDebounce?.cancel();
    super.dispose();
  }

  void loadBooks() {
    final books = _bookRepository.getAllBooks();
    books.sort((a, b) => b.lastOpened.compareTo(a.lastOpened));
    state = state.copyWith(books: books);
  }

  Future<void> _maybeGenerateMissingCovers() async {
    if (_coverGenerationStarted) return;
    final books = _bookRepository.getAllBooks();

    int booksNeedingCovers = 0;
    for (final book in books) {
      final coverPath = book.coverPath;
      if (coverPath == null || coverPath.isEmpty) {
        booksNeedingCovers++;
        continue;
      }
      if (!await File(coverPath).exists()) {
        booksNeedingCovers++;
      }
    }

    if (booksNeedingCovers == 0) return;

    _coverGenerationStarted = true;
    state = state.copyWith(
      isGeneratingCovers: true,
      totalCoversToGenerate: booksNeedingCovers,
    );
    await _generateCoversInBackground();
  }

  void setSearchQuery(String query) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      state = state.copyWith(searchQuery: query, selectedBookIds: const {});
    });
  }

  void setSortBy(SortType type, {SortOrder? order}) {
    _userChangedSortBy = true;
    if (order != null) {
      _userChangedSortOrder = true;
      state = state.copyWith(sortBy: type, sortOrder: order);
      unawaited(_persistSetting(_keySortBy, type.name));
      unawaited(_persistSetting(_keySortOrder, order.name));
      return;
    }
    state = state.copyWith(sortBy: type);
    unawaited(_persistSetting(_keySortBy, type.name));
  }

  void setSortOrder(SortOrder order) {
    _userChangedSortOrder = true;
    state = state.copyWith(sortOrder: order);
    unawaited(_persistSetting(_keySortOrder, order.name));
  }

  void toggleSortOrder() {
    final nextOrder = state.sortOrder == SortOrder.ascending
        ? SortOrder.descending
        : SortOrder.ascending;
    setSortOrder(nextOrder);
  }

  void toggleFormatFilter(String format) {
    final normalized = format.toLowerCase();
    final newFormats = Set<String>.from(state.selectedFormats);
    if (newFormats.contains(normalized)) {
      newFormats.remove(normalized);
    } else {
      newFormats.add(normalized);
    }
    state = state.copyWith(selectedFormats: newFormats, selectedBookIds: const {});
  }

  void clearFormatFilters() {
    state = state.copyWith(selectedFormats: const {}, selectedBookIds: const {});
  }

  void applyFilters({
    required Set<String> selectedFormats,
    required bool filterNoAuthor,
    required bool filterNoCollection,
    required bool filterUnread,
    required Set<String> bookIdsInCollections,
  }) {
    state = state.copyWith(
      selectedFormats: selectedFormats,
      filterNoAuthor: filterNoAuthor,
      filterNoCollection: filterNoCollection,
      filterUnread: filterUnread,
      bookIdsInCollections: bookIdsInCollections,
      selectedBookIds: const {},
    );
  }

  void clearAllFilters() {
    state = state.copyWith(
      selectedFormats: const {},
      filterNoAuthor: false,
      filterNoCollection: false,
      filterUnread: false,
      selectedBookIds: const {},
    );
  }

  void enterSelectionMode([String? initialBookId]) {
    clearSplitPending();
    final initialSet = initialBookId != null ? {initialBookId} : <String>{};
    state = state.copyWith(
      isSelectionMode: true,
      selectedBookIds: initialSet,
    );
  }

  void exitSelectionMode() {
    state = state.copyWith(
      isSelectionMode: false,
      selectedBookIds: const {},
    );
  }

  void toggleBookSelection(String bookId) {
    final current = Set<String>.from(state.selectedBookIds);
    if (current.contains(bookId)) {
      current.remove(bookId);
    } else {
      current.add(bookId);
    }
    state = state.copyWith(selectedBookIds: current);
  }

  void selectAll() {
    final allVisibleIds = state.filteredBooks.map((b) => b.id).toSet();
    state = state.copyWith(selectedBookIds: allVisibleIds);
  }

  void deselectAll() {
    state = state.copyWith(selectedBookIds: const {});
  }

  Future<void> deleteSelectedBooks({bool deletePhysicalFiles = false}) async {
    final targetIds = Set<String>.from(state.selectedBookIds);
    if (targetIds.isEmpty) {
      exitSelectionMode();
      return;
    }

    if (state.splitPendingBook != null && targetIds.contains(state.splitPendingBook!.id)) {
      clearSplitPending();
    }

    // 1. Delete annotations
    if (_annotationRepository != null) {
      await _annotationRepository.deleteAnnotationsForBooks(targetIds);
    }

    // 2. Remove from collections
    if (_collectionRepository != null) {
      await _collectionRepository.removeBooksFromAllCollections(targetIds);
    }

    // 3. For linked books: delete external file if requested BEFORE releasing persistable grant
    for (final id in targetIds) {
      final book = _bookRepository.getBook(id);
      if (book != null && book.sourceType == BookSourceType.linked && book.sourceUri != null && book.sourceUri!.isNotEmpty) {
        if (deletePhysicalFiles) {
          await _safService.deleteExternalDocument(book.sourceUri!);
        }
        await _safService.releasePersistedUri(book.sourceUri!);
      }
    }

    // 4. Batch delete books and internal files
    await _bookRepository.deleteBooks(targetIds, deleteFiles: deletePhysicalFiles);

    // Update collection IDs cache
    if (state.bookIdsInCollections.isNotEmpty) {
      final updatedIds = Set<String>.from(state.bookIdsInCollections)..removeAll(targetIds);
      state = state.copyWith(bookIdsInCollections: updatedIds);
    }

    exitSelectionMode();
    loadBooks();
  }

  void setSplitPendingBook(Book book) {
    state = state.copyWith(splitPendingBook: book);
  }

  void clearSplitPending() {
    state = state.copyWith(clearSplitPending: true);
  }

  Future<void> deleteBook(String bookId, {bool deleteFile = false}) async {
    if (state.splitPendingBook?.id == bookId) {
      clearSplitPending();
    }

    if (_collectionRepository != null) {
      await _collectionRepository.removeBookFromAllCollections(bookId);
    }

    if (_annotationRepository != null) {
      await _annotationRepository.deleteAnnotationsForBook(bookId);
    }

    await _bookRepository.deleteBook(bookId, deleteFile: deleteFile);

    if (state.bookIdsInCollections.contains(bookId)) {
      final updatedIds = Set<String>.from(state.bookIdsInCollections)..remove(bookId);
      state = state.copyWith(bookIdsInCollections: updatedIds);
    }

    loadBooks();
  }

  Future<void> pickAndScanDirectory(SafStorageMode mode) async {
    try {
      state = state.copyWith(
        isLoading: true,
        error: null,
        statusMessage: 'Opening folder picker...',
      );

      final refs = await _safService.pickFolder(mode: mode);

      if (refs.isEmpty) {
        state = state.copyWith(isLoading: false, statusMessage: null);
        return;
      }

      state = state.copyWith(
        statusMessage: mode == SafStorageMode.linked
            ? 'Linking ${refs.length} books...'
            : 'Importing ${refs.length} books...',
      );

      final addedCount = await _addBooksFromRefs(refs);

      // Refresh list
      loadBooks();
      state = state.copyWith(
        isLoading: false,
        statusMessage: addedCount > 0 
            ? 'Added $addedCount new books'
            : 'No new books found',
      );

      // Generate covers in background
      _generateCoversInBackground();
      
      // Clear status message after a delay
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          state = state.copyWith(statusMessage: null);
        }
      });
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
        statusMessage: null,
      );
    }
  }

  Future<void> rescanFolders() async {
    try {
      state = state.copyWith(
        isLoading: true,
        error: null,
        statusMessage: 'Rescanning folders...',
      );

      final refs = await _safService.rescanPersistedFolders();

      if (refs.isEmpty) {
        state = state.copyWith(
          isLoading: false,
          statusMessage: 'No new books found',
        );
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) {
            state = state.copyWith(statusMessage: null);
          }
        });
        return;
      }

      final addedCount = await _addBooksFromRefs(refs);

      loadBooks();
      state = state.copyWith(
        isLoading: false,
        statusMessage: addedCount > 0
            ? 'Added $addedCount new books'
            : 'No new books found',
      );

      if (addedCount > 0) {
        _generateCoversInBackground();
      }

      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          state = state.copyWith(statusMessage: null);
        }
      });
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
        statusMessage: null,
      );
    }
  }

  Future<ImportResult> pickAndImportFiles({
    required SafStorageMode mode,
    bool openIfSingle = true,
  }) async {
    try {
      state = state.copyWith(
        isLoading: true,
        error: null,
        statusMessage: 'Opening file picker...',
      );

      final refs = await _safService.pickFiles(mode: mode);

      if (refs.isEmpty) {
        state = state.copyWith(isLoading: false, statusMessage: null);
        return (singleBookToOpen: null, addedCount: 0, duplicateCount: 0, isCancelled: true);
      }

      if (refs.length == 1 && openIfSingle) {
        final res = await _resolveOrAddBookRef(refs.first);
        loadBooks();
        state = state.copyWith(isLoading: false, statusMessage: null);
        return (
          singleBookToOpen: res.book,
          addedCount: res.isNew ? 1 : 0,
          duplicateCount: res.isNew ? 0 : 1,
          isCancelled: false,
        );
      }

      state = state.copyWith(
        statusMessage: mode == SafStorageMode.linked
            ? 'Linking ${refs.length} books...'
            : 'Importing ${refs.length} books...',
      );

      int added = 0;
      int duplicates = 0;
      for (final ref in refs) {
        final res = await _resolveOrAddBookRef(ref);
        if (res.isNew) {
          added++;
        } else {
          duplicates++;
        }
      }

      loadBooks();
      state = state.copyWith(
        isLoading: false,
        statusMessage: added > 0 ? 'Added $added new books' : 'No new books added',
      );

      if (added > 0) {
        _generateCoversInBackground();
      }

      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          state = state.copyWith(statusMessage: null);
        }
      });

      return (
        singleBookToOpen: null,
        addedCount: added,
        duplicateCount: duplicates,
        isCancelled: false,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
        statusMessage: null,
      );
      return (singleBookToOpen: null, addedCount: 0, duplicateCount: 0, isCancelled: true);
    }
  }

  Future<void> generateCoverForBook(String bookId) async {
    try {
      final book = _bookRepository.getBook(bookId);
      if (book == null) return;
      final appDir = await _getAppDocumentsDirectory();
      final coversDir = '$appDir/covers';
      await _ensureDirectoryExists(coversDir);
      await _bookRepository.generateCovers(coversDir);
      loadBooks();
    } catch (_) {}
  }

  Future<({Book book, bool isNew})> _resolveOrAddBookRef(SafBookRef ref) async {
    final existing = _bookRepository.findBookByPathOrUri(
      filePath: ref.filePath,
      sourceUri: ref.sourceUri,
    );
    if (existing != null) {
      if (ref.sourceType == BookSourceType.imported &&
          ref.filePath != null &&
          ref.filePath != existing.filePath) {
        try {
          final redundantFile = File(ref.filePath!);
          if (await redundantFile.exists()) {
            await redundantFile.delete();
          }
        } catch (e) {
          debugPrint('Failed to delete redundant duplicate copy: $e');
        }
      }
      return (book: existing, isNew: false);
    }

    final title = _titleFromDisplayName(ref.displayName);
    final format = ref.format.isNotEmpty ? ref.format : _formatFromName(ref.displayName);
    final newBook = Book(
      id: const Uuid().v4(),
      title: title,
      author: 'Unknown Author',
      filePath: ref.filePath ?? '',
      format: format.toLowerCase(),
      sourceType: ref.sourceType,
      sourceUri: ref.sourceUri,
      fileSize: ref.size,
      fileLastModified: ref.lastModified != null 
          ? DateTime.fromMillisecondsSinceEpoch(ref.lastModified!) 
          : null,
    );
    await _bookRepository.addBook(newBook);
    return (book: newBook, isNew: true);
  }

  Future<int> _addBooksFromRefs(List<SafBookRef> refs) async {
    int addedCount = 0;
    for (final ref in refs) {
      final res = await _resolveOrAddBookRef(ref);
      if (res.isNew) {
        addedCount++;
      }
    }
    return addedCount;
  }

  String _titleFromDisplayName(String name) {
    if (name.isEmpty) return 'Unknown Title';
    final dot = name.lastIndexOf('.');
    if (dot > 0) return name.substring(0, dot);
    return name;
  }

  String _formatFromName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  Future<void> _generateCoversInBackground() async {
    try {
      final appDir = await _getAppDocumentsDirectory();
      final coversDir = '$appDir/covers';

      await _ensureDirectoryExists(coversDir);

      await _bookRepository.generateCovers(coversDir);

      state = state.copyWith(isGeneratingCovers: false);
      loadBooks();
    } catch (e) {
      state = state.copyWith(isGeneratingCovers: false);
    }
  }

  Future<String> _getAppDocumentsDirectory() async {
    final dir = await getApplicationDocumentsDirectory();
    return dir.path;
  }

  Future<void> _ensureDirectoryExists(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  }
}
