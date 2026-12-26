import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:ferrous/core/errors/exceptions.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/collection.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';

/// Current `.ferrous` manifest schema version supported by this build.
const int kBackupSchemaVersion = 1;

/// Ephemeral/session keys in Hive `'settings'` that must never be exported
/// or overwritten during Backup & Restore.
const Set<String> kExcludedSettingsKeys = <String>{
  'bubble_open_book_ids',
  'bubble_active_book_id',
  'annotation_reminder_last_viewed_date',
};

/// Minimum free storage headroom (50 MB) required beyond unpacked archive size
/// before starting a restore.
const int kBackupMinStorageHeadroomBytes = 50 * 1024 * 1024;

/// Restore strategy when restoring onto a device.
enum BackupRestoreMode {
  replace,
  merge,
}

/// Filters a Hive `'settings'` map down to portable, JSON-safe user preferences,
/// excluding ephemeral runtime keys in [kExcludedSettingsKeys].
Map<String, dynamic> filterBackupSettings(Map<dynamic, dynamic> rawSettings) {
  final result = <String, dynamic>{};
  for (final entry in rawSettings.entries) {
    final key = entry.key;
    if (key is! String || kExcludedSettingsKeys.contains(key)) {
      continue;
    }
    final sanitized = _sanitizeJsonValue(entry.value);
    if (sanitized != _kUnsupportedValue) {
      result[key] = sanitized;
    }
  }
  return result;
}

const Object _kUnsupportedValue = Object();

Object? _sanitizeJsonValue(dynamic value) {
  if (value == null || value is bool || value is int || value is String) {
    return value;
  }
  if (value is double) {
    return value.isFinite ? value : _kUnsupportedValue;
  }
  if (value is List) {
    final list = <dynamic>[];
    for (final item in value) {
      if (item == null || item is bool || item is int || item is String) {
        list.add(item);
      } else if (item is double && item.isFinite) {
        list.add(item);
      } else {
        return _kUnsupportedValue;
      }
    }
    return list;
  }
  return _kUnsupportedValue;
}

/// Extracts the basename from a POSIX or Windows path.
String extractFileNameFromPath(String path) {
  if (path.isEmpty) return '';
  final normalized = path.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  return slash >= 0 ? normalized.substring(slash + 1) : normalized;
}

/// Sanitizes a filename so it is safe on Android, Windows, macOS, and Linux,
/// preventing path traversal, illegal characters, and empty basenames.
String sanitizeBackupFileName(
  String rawName, {
  required String fallbackBase,
  required String format,
}) {
  final ext = format
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]'), '');
  var name = extractFileNameFromPath(rawName).trim();
  // Strip control characters and path/filesystem-illegal characters.
  name = name.replaceAll(RegExp(r'[\x00-\x1F\\/:*?"<>|]'), '_');
  // Prevent traversal segments and leading/trailing dots or spaces.
  name = name.replaceAll('..', '_').trim();
  while (name.startsWith('.')) {
    name = name.substring(1).trim();
  }
  while (name.endsWith('.') || name.endsWith(' ')) {
    name = name.substring(0, name.length - 1).trim();
  }

  String base;
  String resolvedExt = ext;
  final dot = name.lastIndexOf('.');
  if (dot > 0 && dot < name.length - 1) {
    base = name.substring(0, dot).trim();
    if (resolvedExt.isEmpty) {
      resolvedExt = name
          .substring(dot + 1)
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]'), '');
    }
  } else {
    base = name;
  }

  // Strip Windows reserved filenames.
  const reserved = <String>{
    'con',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };
  if (base.isEmpty || reserved.contains(base.toLowerCase())) {
    base = fallbackBase
        .replaceAll(RegExp(r'[\x00-\x1F\\/:*?"<>|]'), '_')
        .trim();
    if (base.isEmpty) {
      base = 'book';
    }
  }

  // Keep filename length safe across all filesystems.
  if (base.length > 120) {
    base = base.substring(0, 120).trim();
  }

  if (resolvedExt.isEmpty) return base;
  return '$base.$resolvedExt';
}

/// Validates that an archive entry path matches the strict `.ferrous` schema:
/// `manifest.json`, `books/<single_segment>`, or `covers/<single_segment>`.
bool isValidArchiveEntryPath(String entryPath) {
  if (entryPath == 'manifest.json') return true;
  if (entryPath.contains('\\') || entryPath.contains('..')) return false;
  if (entryPath.startsWith('/') || entryPath.endsWith('/')) return false;

  final parts = entryPath.split('/');
  if (parts.length != 2) return false;
  final folder = parts[0];
  final fileName = parts[1];
  if (folder != 'books' && folder != 'covers') return false;
  if (fileName.isEmpty || fileName == '.' || fileName == '..') return false;
  return true;
}

@immutable
class BackupBookRecord {
  final String id;
  final String title;
  final String author;
  final String format;
  final String originalFileName;
  final String? archiveBookEntry;
  final String? archiveCoverEntry;
  final int currentPage;
  final int totalPages;
  final int sectionIndex;
  final double scrollPosition;
  final String readingMode;
  final int lastReadingSentenceStart;
  final int lastReadingSentenceEnd;
  final int lastTtsSentenceStart;
  final int lastTtsSentenceEnd;
  final int lastTtsPage;
  final int lastTtsSection;
  final int? fileSize;
  final int? fileLastModifiedMs;
  final bool hasBeenOpened;
  final int lastOpenedMs;
  final int addedAtMs;
  final String originalSourceType;

  const BackupBookRecord({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.originalFileName,
    this.archiveBookEntry,
    this.archiveCoverEntry,
    this.currentPage = 0,
    this.totalPages = 0,
    this.sectionIndex = 0,
    this.scrollPosition = 0.0,
    this.readingMode = 'leftToRight',
    this.lastReadingSentenceStart = -1,
    this.lastReadingSentenceEnd = -1,
    this.lastTtsSentenceStart = -1,
    this.lastTtsSentenceEnd = -1,
    this.lastTtsPage = 0,
    this.lastTtsSection = 0,
    this.fileSize,
    this.fileLastModifiedMs,
    this.hasBeenOpened = false,
    required this.lastOpenedMs,
    required this.addedAtMs,
    this.originalSourceType = 'imported',
  });

  factory BackupBookRecord.fromBook(
    Book book, {
    String? archiveBookEntry,
    String? archiveCoverEntry,
    String? originalFileName,
  }) {
    final fallbackBase = book.title.trim().isNotEmpty
        ? book.title.trim()
        : 'book_${book.id.substring(0, book.id.length >= 8 ? 8 : book.id.length)}';
    final rawName = originalFileName ??
        (book.filePath.isNotEmpty
            ? extractFileNameFromPath(book.filePath)
            : fallbackBase);
    final sanitizedFileName = sanitizeBackupFileName(
      rawName,
      fallbackBase: fallbackBase,
      format: book.format,
    );

    return BackupBookRecord(
      id: book.id,
      title: book.title,
      author: book.author,
      format: book.format.toLowerCase(),
      originalFileName: sanitizedFileName,
      archiveBookEntry: archiveBookEntry,
      archiveCoverEntry: archiveCoverEntry,
      currentPage: book.currentPage,
      totalPages: book.totalPages,
      sectionIndex: book.sectionIndex,
      scrollPosition: book.scrollPosition.isFinite ? book.scrollPosition : 0.0,
      readingMode: book.readingMode.name,
      lastReadingSentenceStart: book.lastReadingSentenceStart,
      lastReadingSentenceEnd: book.lastReadingSentenceEnd,
      lastTtsSentenceStart: book.lastTtsSentenceStart,
      lastTtsSentenceEnd: book.lastTtsSentenceEnd,
      lastTtsPage: book.lastTtsPage,
      lastTtsSection: book.lastTtsSection,
      fileSize: book.fileSize,
      fileLastModifiedMs: book.fileLastModified?.millisecondsSinceEpoch,
      hasBeenOpened: book.hasBeenOpened,
      lastOpenedMs: book.lastOpened.millisecondsSinceEpoch,
      addedAtMs: book.addedAt.millisecondsSinceEpoch,
      originalSourceType: book.sourceType.name,
    );
  }

  factory BackupBookRecord.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim() ?? '';
    if (id.isEmpty) {
      throw const BackupException('Backup manifest contains a book with an empty id.');
    }
    final format = ((json['format'] as String?) ?? '').trim().toLowerCase();
    final title = (json['title'] as String?) ?? 'Unknown Title';
    final rawOriginalName = (json['originalFileName'] as String?) ?? title;
    final shortId = id.length >= 8 ? id.substring(0, 8) : id;
    final safeOriginalName = sanitizeBackupFileName(
      rawOriginalName,
      fallbackBase: 'book_$shortId',
      format: format,
    );

    final rawBookEntry = json['archiveBookEntry'] as String?;
    final rawCoverEntry = json['archiveCoverEntry'] as String?;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final addedAtMs = _asInt(json['addedAtMs']) ?? nowMs;
    final lastOpenedMs = _asInt(json['lastOpenedMs']) ?? addedAtMs;
    final scroll = _asDouble(json['scrollPosition']) ?? 0.0;

    return BackupBookRecord(
      id: id,
      title: title,
      author: (json['author'] as String?) ?? 'Unknown Author',
      format: format,
      originalFileName: safeOriginalName,
      archiveBookEntry: (rawBookEntry != null && isValidArchiveEntryPath(rawBookEntry))
          ? rawBookEntry
          : null,
      archiveCoverEntry: (rawCoverEntry != null && isValidArchiveEntryPath(rawCoverEntry))
          ? rawCoverEntry
          : null,
      currentPage: _asInt(json['currentPage']) ?? 0,
      totalPages: _asInt(json['totalPages']) ?? 0,
      sectionIndex: _asInt(json['sectionIndex']) ?? 0,
      scrollPosition: scroll.isFinite ? scroll : 0.0,
      readingMode: (json['readingMode'] as String?) ?? ReadingMode.leftToRight.name,
      lastReadingSentenceStart: _asInt(json['lastReadingSentenceStart']) ?? -1,
      lastReadingSentenceEnd: _asInt(json['lastReadingSentenceEnd']) ?? -1,
      lastTtsSentenceStart: _asInt(json['lastTtsSentenceStart']) ?? -1,
      lastTtsSentenceEnd: _asInt(json['lastTtsSentenceEnd']) ?? -1,
      lastTtsPage: _asInt(json['lastTtsPage']) ?? 0,
      lastTtsSection: _asInt(json['lastTtsSection']) ?? 0,
      fileSize: _asInt(json['fileSize']),
      fileLastModifiedMs: _asInt(json['fileLastModifiedMs']),
      hasBeenOpened: (json['hasBeenOpened'] as bool?) ?? false,
      lastOpenedMs: lastOpenedMs,
      addedAtMs: addedAtMs,
      originalSourceType: (json['originalSourceType'] as String?) ?? BookSourceType.imported.name,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'author': author,
      'format': format,
      'originalFileName': originalFileName,
      'archiveBookEntry': archiveBookEntry,
      'archiveCoverEntry': archiveCoverEntry,
      'currentPage': currentPage,
      'totalPages': totalPages,
      'sectionIndex': sectionIndex,
      'scrollPosition': scrollPosition,
      'readingMode': readingMode,
      'lastReadingSentenceStart': lastReadingSentenceStart,
      'lastReadingSentenceEnd': lastReadingSentenceEnd,
      'lastTtsSentenceStart': lastTtsSentenceStart,
      'lastTtsSentenceEnd': lastTtsSentenceEnd,
      'lastTtsPage': lastTtsPage,
      'lastTtsSection': lastTtsSection,
      'fileSize': fileSize,
      'fileLastModifiedMs': fileLastModifiedMs,
      'hasBeenOpened': hasBeenOpened,
      'lastOpenedMs': lastOpenedMs,
      'addedAtMs': addedAtMs,
      'originalSourceType': originalSourceType,
    };
  }

  Book toBook({
    required String filePath,
    String? coverPath,
    BookSourceType sourceType = BookSourceType.imported,
    String? sourceUri,
    int? overrideFileSize,
  }) {
    return Book(
      id: id,
      title: title,
      author: author,
      filePath: filePath,
      format: format,
      currentPage: currentPage,
      totalPages: totalPages,
      sectionIndex: sectionIndex,
      scrollPosition: scrollPosition,
      coverPath: coverPath,
      sourceType: sourceType,
      sourceUri: sourceUri,
      readingMode: parseReadingMode(readingMode),
      lastReadingSentenceStart: lastReadingSentenceStart,
      lastReadingSentenceEnd: lastReadingSentenceEnd,
      lastTtsSentenceStart: lastTtsSentenceStart,
      lastTtsSentenceEnd: lastTtsSentenceEnd,
      lastTtsPage: lastTtsPage,
      lastTtsSection: lastTtsSection,
      fileSize: overrideFileSize ?? fileSize,
      fileLastModified: fileLastModifiedMs != null
          ? DateTime.fromMillisecondsSinceEpoch(fileLastModifiedMs!)
          : null,
      hasBeenOpened: hasBeenOpened,
      lastOpened: DateTime.fromMillisecondsSinceEpoch(lastOpenedMs),
      addedAt: DateTime.fromMillisecondsSinceEpoch(addedAtMs),
    );
  }

  String get preferredRestoredFileName {
    final shortId = id.length >= 8 ? id.substring(0, 8) : id;
    return sanitizeBackupFileName(
      originalFileName,
      fallbackBase: 'book_$shortId',
      format: format,
    );
  }
}

@immutable
class BackupAnnotationRecord {
  final String id;
  final String bookId;
  final String selectedText;
  final String? note;
  final int chapterIndex;
  final int startOffset;
  final int endOffset;
  final int color;
  final int createdAtMs;

  const BackupAnnotationRecord({
    required this.id,
    required this.bookId,
    required this.selectedText,
    this.note,
    required this.chapterIndex,
    required this.startOffset,
    required this.endOffset,
    required this.color,
    required this.createdAtMs,
  });

  factory BackupAnnotationRecord.fromAnnotation(Annotation annotation) {
    return BackupAnnotationRecord(
      id: annotation.id,
      bookId: annotation.bookId,
      selectedText: annotation.selectedText,
      note: annotation.note,
      chapterIndex: annotation.chapterIndex,
      startOffset: annotation.startOffset,
      endOffset: annotation.endOffset,
      color: annotation.color,
      createdAtMs: annotation.createdAt.millisecondsSinceEpoch,
    );
  }

  factory BackupAnnotationRecord.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim() ?? '';
    final bookId = (json['bookId'] as String?)?.trim() ?? '';
    if (id.isEmpty || bookId.isEmpty) {
      throw const BackupException(
        'Backup manifest contains an annotation with an empty id or bookId.',
      );
    }
    return BackupAnnotationRecord(
      id: id,
      bookId: bookId,
      selectedText: (json['selectedText'] as String?) ?? '',
      note: json['note'] as String?,
      chapterIndex: _asInt(json['chapterIndex']) ?? 0,
      startOffset: _asInt(json['startOffset']) ?? 0,
      endOffset: _asInt(json['endOffset']) ?? 0,
      color: _asInt(json['color']) ?? 0xFFE0623A,
      createdAtMs: _asInt(json['createdAtMs']) ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'bookId': bookId,
      'selectedText': selectedText,
      'note': note,
      'chapterIndex': chapterIndex,
      'startOffset': startOffset,
      'endOffset': endOffset,
      'color': color,
      'createdAtMs': createdAtMs,
    };
  }

  Annotation toAnnotation({String? overrideBookId}) {
    return Annotation(
      id: id,
      bookId: overrideBookId ?? bookId,
      selectedText: selectedText,
      note: note,
      chapterIndex: chapterIndex,
      startOffset: startOffset,
      endOffset: endOffset,
      color: color,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
    );
  }
}

@immutable
class BackupCollectionRecord {
  final String id;
  final String name;
  final List<String> bookIds;
  final int createdAtMs;

  const BackupCollectionRecord({
    required this.id,
    required this.name,
    required this.bookIds,
    required this.createdAtMs,
  });

  factory BackupCollectionRecord.fromCollection(Collection collection) {
    return BackupCollectionRecord(
      id: collection.id,
      name: collection.name,
      bookIds: List<String>.unmodifiable(collection.bookIds),
      createdAtMs: collection.createdAt.millisecondsSinceEpoch,
    );
  }

  factory BackupCollectionRecord.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?)?.trim() ?? '';
    if (id.isEmpty) {
      throw const BackupException(
        'Backup manifest contains a collection with an empty id.',
      );
    }
    final rawIds = json['bookIds'];
    final bookIds = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        if (item is String && item.isNotEmpty) {
          bookIds.add(item);
        }
      }
    }
    return BackupCollectionRecord(
      id: id,
      name: (json['name'] as String?) ?? 'Collection',
      bookIds: List<String>.unmodifiable(bookIds),
      createdAtMs: _asInt(json['createdAtMs']) ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'bookIds': bookIds,
      'createdAtMs': createdAtMs,
    };
  }

  Collection toCollection({List<String>? overrideBookIds}) {
    return Collection(
      id: id,
      name: name,
      bookIds: List<String>.from(overrideBookIds ?? bookIds),
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
    );
  }
}

@immutable
class BackupReaderThemeRecord {
  final double fontSize;
  final String fontFamily;
  final double lineHeight;
  final double paragraphSpacing;
  final String textAlign;
  final bool pageMargins;
  final bool pageFlip;
  final double wordSpacing;
  final bool paragraphIndent;
  final bool hyphenation;
  final int fontWeight;
  final String paperTexture;
  final bool showBookSpine;
  final bool usePublisherStyles;

  const BackupReaderThemeRecord({
    this.fontSize = 12.0,
    this.fontFamily = 'Merriweather',
    this.lineHeight = 1.5,
    this.paragraphSpacing = 4.0,
    this.textAlign = 'justify',
    this.pageMargins = true,
    this.pageFlip = true,
    this.wordSpacing = 0.0,
    this.paragraphIndent = true,
    this.hyphenation = true,
    this.fontWeight = 400,
    this.paperTexture = 'natural',
    this.showBookSpine = true,
    this.usePublisherStyles = false,
  });

  factory BackupReaderThemeRecord.fromConfig(ReaderThemeConfig config) {
    return BackupReaderThemeRecord(
      fontSize: config.fontSize,
      fontFamily: config.fontFamily,
      lineHeight: config.lineHeight,
      paragraphSpacing: config.paragraphSpacing,
      textAlign: config.textAlign,
      pageMargins: config.pageMargins,
      pageFlip: config.pageFlip,
      wordSpacing: config.wordSpacing,
      paragraphIndent: config.paragraphIndent,
      hyphenation: config.hyphenation,
      fontWeight: config.fontWeight,
      paperTexture: config.paperTexture,
      showBookSpine: config.showBookSpine,
      usePublisherStyles: config.usePublisherStyles,
    );
  }

  factory BackupReaderThemeRecord.fromJson(Map<String, dynamic> json) {
    const defaults = ReaderThemeConfig();
    final fontSize = (_asDouble(json['fontSize']) ?? defaults.fontSize).clamp(12.0, 100.0);
    final lineHeight = ReaderThemeConfig.sanitizeLineHeight(
      _asDouble(json['lineHeight']) ?? defaults.lineHeight,
    );
    final paragraphSpacing =
        _asDouble(json['paragraphSpacing']) ?? defaults.paragraphSpacing;
    final wordSpacing = _asDouble(json['wordSpacing']) ?? defaults.wordSpacing;

    return BackupReaderThemeRecord(
      fontSize: fontSize,
      fontFamily: (json['fontFamily'] as String?) ?? defaults.fontFamily,
      lineHeight: lineHeight,
      paragraphSpacing: paragraphSpacing.isFinite ? paragraphSpacing : defaults.paragraphSpacing,
      textAlign: (json['textAlign'] as String?) ?? defaults.textAlign,
      pageMargins: (json['pageMargins'] as bool?) ?? defaults.pageMargins,
      pageFlip: (json['pageFlip'] as bool?) ?? defaults.pageFlip,
      wordSpacing: wordSpacing.isFinite ? wordSpacing : defaults.wordSpacing,
      paragraphIndent: (json['paragraphIndent'] as bool?) ?? defaults.paragraphIndent,
      hyphenation: (json['hyphenation'] as bool?) ?? defaults.hyphenation,
      fontWeight: (_asInt(json['fontWeight']) ?? defaults.fontWeight).clamp(100, 900),
      paperTexture: (json['paperTexture'] as String?) ?? defaults.paperTexture,
      showBookSpine: (json['showBookSpine'] as bool?) ?? defaults.showBookSpine,
      usePublisherStyles:
          (json['usePublisherStyles'] as bool?) ?? defaults.usePublisherStyles,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'fontSize': fontSize,
      'fontFamily': fontFamily,
      'lineHeight': lineHeight,
      'paragraphSpacing': paragraphSpacing,
      'textAlign': textAlign,
      'pageMargins': pageMargins,
      'pageFlip': pageFlip,
      'wordSpacing': wordSpacing,
      'paragraphIndent': paragraphIndent,
      'hyphenation': hyphenation,
      'fontWeight': fontWeight,
      'paperTexture': paperTexture,
      'showBookSpine': showBookSpine,
      'usePublisherStyles': usePublisherStyles,
    };
  }

  ReaderThemeConfig toConfig() {
    return ReaderThemeConfig(
      fontSize: fontSize.clamp(12.0, 100.0),
      fontFamily: fontFamily,
      lineHeight: ReaderThemeConfig.sanitizeLineHeight(lineHeight),
      paragraphSpacing: paragraphSpacing,
      textAlign: textAlign,
      pageMargins: pageMargins,
      pageFlip: pageFlip,
      wordSpacing: wordSpacing,
      paragraphIndent: paragraphIndent,
      hyphenation: hyphenation,
      fontWeight: fontWeight.clamp(100, 900),
      paperTexture: paperTexture,
      showBookSpine: showBookSpine,
      usePublisherStyles: usePublisherStyles,
    );
  }
}

@immutable
class BackupManifest {
  final int schemaVersion;
  final String appVersion;
  final String platform;
  final DateTime createdAt;
  final bool includesBookFiles;
  final bool includesCovers;
  final int totalUnpackedBookBytes;
  final int totalUnpackedCoverBytes;
  final List<BackupBookRecord> books;
  final List<BackupAnnotationRecord> annotations;
  final List<BackupCollectionRecord> collections;
  final BackupReaderThemeRecord? readerThemeConfig;
  final Map<String, dynamic> settings;

  const BackupManifest({
    this.schemaVersion = kBackupSchemaVersion,
    required this.appVersion,
    required this.platform,
    required this.createdAt,
    required this.includesBookFiles,
    required this.includesCovers,
    required this.totalUnpackedBookBytes,
    required this.totalUnpackedCoverBytes,
    required this.books,
    required this.annotations,
    required this.collections,
    this.readerThemeConfig,
    required this.settings,
  });

  int get totalUnpackedBytes => totalUnpackedBookBytes + totalUnpackedCoverBytes;

  factory BackupManifest.fromJsonString(String rawJson) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException catch (e) {
      throw BackupException(
        'Backup manifest is corrupted or unreadable.',
        code: 'INVALID_MANIFEST',
        originalError: e,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const BackupException(
        'Backup manifest has an unexpected structure.',
        code: 'INVALID_MANIFEST',
      );
    }
    return BackupManifest.fromJson(decoded);
  }

  factory BackupManifest.fromJson(Map<String, dynamic> json) {
    final schemaVersion = _asInt(json['schemaVersion']);
    if (schemaVersion == null || schemaVersion < 1) {
      throw const BackupException(
        'This file is not a valid Ferrous backup.',
        code: 'INVALID_SCHEMA',
      );
    }
    if (schemaVersion > kBackupSchemaVersion) {
      throw BackupException(
        'This backup was created by a newer version of Ferrous (schema v$schemaVersion). Please update Ferrous to restore it.',
        code: 'UNSUPPORTED_SCHEMA',
      );
    }

    final createdAtRaw = json['createdAt'] as String?;
    final createdAt = (createdAtRaw != null
            ? DateTime.tryParse(createdAtRaw)
            : null) ??
        DateTime.now().toUtc();

    final rawBooks = json['books'];
    final books = <BackupBookRecord>[];
    if (rawBooks is List) {
      for (final item in rawBooks) {
        if (item is Map) {
          books.add(
            BackupBookRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final rawAnnotations = json['annotations'];
    final annotations = <BackupAnnotationRecord>[];
    if (rawAnnotations is List) {
      for (final item in rawAnnotations) {
        if (item is Map) {
          annotations.add(
            BackupAnnotationRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final rawCollections = json['collections'];
    final collections = <BackupCollectionRecord>[];
    if (rawCollections is List) {
      for (final item in rawCollections) {
        if (item is Map) {
          collections.add(
            BackupCollectionRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final rawTheme = json['readerThemeConfig'];
    final readerThemeConfig = rawTheme is Map
        ? BackupReaderThemeRecord.fromJson(Map<String, dynamic>.from(rawTheme))
        : null;

    final rawSettings = json['settings'];
    final settings = rawSettings is Map
        ? filterBackupSettings(rawSettings)
        : <String, dynamic>{};

    return BackupManifest(
      schemaVersion: schemaVersion,
      appVersion: (json['appVersion'] as String?) ?? 'unknown',
      platform: (json['platform'] as String?) ?? 'unknown',
      createdAt: createdAt,
      includesBookFiles: (json['includesBookFiles'] as bool?) ?? false,
      includesCovers: (json['includesCovers'] as bool?) ?? false,
      totalUnpackedBookBytes:
          (_asInt(json['totalUnpackedBookBytes']) ?? 0).clamp(0, 1 << 62),
      totalUnpackedCoverBytes:
          (_asInt(json['totalUnpackedCoverBytes']) ?? 0).clamp(0, 1 << 62),
      books: List<BackupBookRecord>.unmodifiable(books),
      annotations: List<BackupAnnotationRecord>.unmodifiable(annotations),
      collections: List<BackupCollectionRecord>.unmodifiable(collections),
      readerThemeConfig: readerThemeConfig,
      settings: Map<String, dynamic>.unmodifiable(settings),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'appVersion': appVersion,
      'platform': platform,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'includesBookFiles': includesBookFiles,
      'includesCovers': includesCovers,
      'totalUnpackedBookBytes': totalUnpackedBookBytes,
      'totalUnpackedCoverBytes': totalUnpackedCoverBytes,
      'books': books.map((b) => b.toJson()).toList(growable: false),
      'annotations': annotations.map((a) => a.toJson()).toList(growable: false),
      'collections': collections.map((c) => c.toJson()).toList(growable: false),
      'readerThemeConfig': readerThemeConfig?.toJson(),
      'settings': filterBackupSettings(settings),
    };
  }

  String toJsonString() => jsonEncode(toJson());
}

@immutable
class BackupSourceEntry {
  final String archivePath;
  final String? bookId;
  final String displayName;
  final String? sourcePath;
  final String? sourceUri;
  final bool isCompressible;
  final int expectedBytes;
  final bool isCover;

  const BackupSourceEntry({
    required this.archivePath,
    this.bookId,
    required this.displayName,
    this.sourcePath,
    this.sourceUri,
    required this.isCompressible,
    required this.expectedBytes,
    this.isCover = false,
  });

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'archivePath': archivePath,
      'bookId': bookId,
      'displayName': displayName,
      'sourcePath': sourcePath,
      'sourceUri': sourceUri,
      'isCompressible': isCompressible,
      'expectedBytes': expectedBytes,
      'isCover': isCover,
    };
  }
}

@immutable
class BackupSkippedFile {
  final String? bookId;
  final String title;
  final String archivePath;
  final String reason;

  const BackupSkippedFile({
    this.bookId,
    required this.title,
    required this.archivePath,
    required this.reason,
  });

  factory BackupSkippedFile.fromMap(Map<dynamic, dynamic> map) {
    return BackupSkippedFile(
      bookId: map['bookId'] as String?,
      title: (map['title'] as String?) ?? (map['displayName'] as String?) ?? 'Unknown file',
      archivePath: (map['archivePath'] as String?) ?? '',
      reason: (map['reason'] as String?) ?? 'Unreadable file',
    );
  }
}

@immutable
class BackupProgress {
  final String phase;
  final int bytesProcessed;
  final int totalBytes;
  final int itemsProcessed;
  final int totalItems;
  final String currentItemName;
  final double bytesPerSecond;

  const BackupProgress({
    required this.phase,
    required this.bytesProcessed,
    required this.totalBytes,
    required this.itemsProcessed,
    required this.totalItems,
    required this.currentItemName,
    this.bytesPerSecond = 0.0,
  });

  factory BackupProgress.fromMap(Map<dynamic, dynamic> map) {
    return BackupProgress(
      phase: (map['phase'] as String?) ?? 'streaming',
      bytesProcessed: _asInt(map['bytesProcessed']) ?? 0,
      totalBytes: _asInt(map['totalBytes']) ?? 0,
      itemsProcessed: _asInt(map['itemsProcessed']) ?? 0,
      totalItems: _asInt(map['totalItems']) ?? 0,
      currentItemName: (map['currentItemName'] as String?) ?? '',
      bytesPerSecond: _asDouble(map['bytesPerSecond']) ?? 0.0,
    );
  }

  /// Fractional completion in `[0.0, 1.0]`, or `null` when indeterminate.
  double? get fraction {
    if (totalBytes > 0) {
      return (bytesProcessed / totalBytes).clamp(0.0, 1.0);
    }
    if (totalItems > 0) {
      return (itemsProcessed / totalItems).clamp(0.0, 1.0);
    }
    return null;
  }
}

@immutable
class BackupInspectResult {
  final String sourcePathOrUri;
  final String displayName;
  final int backupFileSize;
  final BackupManifest manifest;
  final int? availableStorageBytes;

  const BackupInspectResult({
    required this.sourcePathOrUri,
    required this.displayName,
    required this.backupFileSize,
    required this.manifest,
    this.availableStorageBytes,
  });

  int get requiredUnpackedBytes => manifest.totalUnpackedBytes;

  bool get hasInsufficientStorage {
    final available = availableStorageBytes;
    if (available == null) return false;
    return available < (requiredUnpackedBytes + kBackupMinStorageHeadroomBytes);
  }
}

@immutable
class BackupExportResult {
  final String destinationLabel;
  final String destinationPathOrUri;
  final int bytesWritten;
  final int bookCount;
  final int bundledBookFileCount;
  final int coverCount;
  final int annotationCount;
  final int collectionCount;
  final bool includesBookFiles;
  final List<BackupSkippedFile> skippedFiles;
  final Duration elapsed;

  const BackupExportResult({
    required this.destinationLabel,
    required this.destinationPathOrUri,
    required this.bytesWritten,
    required this.bookCount,
    required this.bundledBookFileCount,
    required this.coverCount,
    required this.annotationCount,
    required this.collectionCount,
    required this.includesBookFiles,
    this.skippedFiles = const [],
    required this.elapsed,
  });
}

@immutable
class BackupRestoreResult {
  final BackupRestoreMode mode;
  final int booksRestored;
  final int booksUpdated;
  final int unmatchedProgressOnlyBooks;
  final int annotationsRestored;
  final int collectionsRestored;
  final bool settingsRestored;
  final List<BackupSkippedFile> skippedFiles;
  final bool needsBubbleOverlayPermission;
  final bool needsNotificationPermission;
  final Duration elapsed;

  const BackupRestoreResult({
    required this.mode,
    required this.booksRestored,
    required this.booksUpdated,
    this.unmatchedProgressOnlyBooks = 0,
    required this.annotationsRestored,
    required this.collectionsRestored,
    required this.settingsRestored,
    this.skippedFiles = const [],
    this.needsBubbleOverlayPermission = false,
    this.needsNotificationPermission = false,
    required this.elapsed,
  });
}

@immutable
class BackupEstimate {
  final int bookCount;
  final int annotationCount;
  final int collectionCount;
  final int estimatedBookBytes;
  final int estimatedCoverBytes;

  const BackupEstimate({
    required this.bookCount,
    required this.annotationCount,
    required this.collectionCount,
    required this.estimatedBookBytes,
    required this.estimatedCoverBytes,
  });

  int get estimatedFullBytes => estimatedBookBytes + estimatedCoverBytes;
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

double? _asDouble(dynamic value) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}
