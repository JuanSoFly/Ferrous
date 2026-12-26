import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:ferrous/core/errors/exceptions.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/models/backup_models.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/collection.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/data/repositories/library_location_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/services/backup_platform_service.dart';
import 'package:ferrous/data/services/bubble_platform_service.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/features/settings/theme_controller.dart';

/// High-level Dart orchestrator for single-file `.ferrous` Backup & Restore.
///
/// Coordinates Hive flushing, manifest encoding, native zero-temp streaming I/O
/// via [BackupPlatformTransport], TTS/bubble quiescing, Merge/Replace commit
/// semantics, live controller reloads, and image cache invalidation.
class BackupService {
  static const int _estimatedCoverSizeBytes = 30 * 1024;

  static const Set<String> _handledControllerSettingKeys = <String>{
    'app_theme',
    'app_dimension',
    'sync_dimension_with_theme',
    'tts_highlight_style',
    'tts_highlight_mode',
    'tts_speech_rate',
    BubbleSettingsController.keyBubbleModeEnabled,
    BubbleSettingsController.keyAutoMinimizeOnHome,
    BubbleSettingsController.keyAutoTuck,
    BubbleSettingsController.keyMaxCount,
    AnnotationReminderController.keyEnabled,
    AnnotationReminderController.keyHour,
    AnnotationReminderController.keyMinute,
    AnnotationReminderController.keySkipIfViewedToday,
  };

  final BookRepository _bookRepository;
  final AnnotationRepository _annotationRepository;
  final CollectionRepository _collectionRepository;
  final ReaderThemeRepository _readerThemeRepository;
  final ThemeController _themeController;
  final DimensionController _dimensionController;
  final BubbleSettingsController _bubbleSettingsController;
  final BubbleSessionController? _bubbleSessionController;
  final AnnotationReminderController? _annotationReminderController;
  final LibraryLocationRepository? _libraryLocationRepository;
  final TtsCoordinator? _ttsCoordinator;
  final BackupPlatformTransport _platform;
  final Future<Box<dynamic>> Function() _openSettingsBox;
  final Future<bool> Function() _checkOverlayPermission;
  final Future<bool> Function() _checkNotificationPermission;
  final Future<String> Function() _getAppVersion;
  final VoidCallback _clearImageCache;
  final String _platformName;

  BackupService({
    required BookRepository bookRepository,
    required AnnotationRepository annotationRepository,
    required CollectionRepository collectionRepository,
    required ReaderThemeRepository readerThemeRepository,
    required ThemeController themeController,
    required DimensionController dimensionController,
    required BubbleSettingsController bubbleSettingsController,
    BubbleSessionController? bubbleSessionController,
    AnnotationReminderController? annotationReminderController,
    LibraryLocationRepository? libraryLocationRepository,
    TtsCoordinator? ttsCoordinator,
    BackupPlatformTransport? platform,
    Future<Box<dynamic>> Function()? openSettingsBox,
    Future<bool> Function()? checkOverlayPermission,
    Future<bool> Function()? checkNotificationPermission,
    Future<String> Function()? getAppVersion,
    VoidCallback? clearImageCache,
    String? platformName,
  })  : _bookRepository = bookRepository,
        _annotationRepository = annotationRepository,
        _collectionRepository = collectionRepository,
        _readerThemeRepository = readerThemeRepository,
        _themeController = themeController,
        _dimensionController = dimensionController,
        _bubbleSettingsController = bubbleSettingsController,
        _bubbleSessionController = bubbleSessionController,
        _annotationReminderController = annotationReminderController,
        _libraryLocationRepository = libraryLocationRepository,
        _ttsCoordinator = ttsCoordinator,
        _platform = platform ?? BackupPlatformService(),
        _openSettingsBox = openSettingsBox ?? _defaultOpenSettingsBox,
        _checkOverlayPermission = checkOverlayPermission ??
            (() async {
              final bubblePlatform = bubbleSessionController?.platform ??
                  BubblePlatformService();
              return bubblePlatform.hasOverlayPermission();
            }),
        _checkNotificationPermission = checkNotificationPermission ??
            (() async {
              final reminder = annotationReminderController;
              if (reminder == null || !reminder.platform.isSupported) {
                return true;
              }
              final status = await reminder.platform.getNotificationStatus();
              return status.isFullyAllowed;
            }),
        _getAppVersion = getAppVersion ?? _defaultGetAppVersion,
        _clearImageCache = clearImageCache ?? _defaultClearImageCache,
        _platformName = platformName ?? _detectPlatformName();

  static Future<Box<dynamic>> _defaultOpenSettingsBox() {
    return Hive.openBox(
      'settings',
      compactionStrategy: (entries, deletedEntries) => deletedEntries > 50,
    );
  }

  static Future<String> _defaultGetAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.buildNumber.isNotEmpty) {
        return '${info.version}+${info.buildNumber}';
      }
      return info.version;
    } catch (_) {
      return 'unknown';
    }
  }

  static void _defaultClearImageCache() {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
  }

  static String _detectPlatformName() {
    if (kIsWeb) return 'web';
    try {
      return Platform.operatingSystem;
    } catch (_) {
      return 'unknown';
    }
  }

  /// Instant library snapshot & size estimate using cached Hive fields (no disk scan).
  BackupEstimate estimateBackupSize() {
    final books = _bookRepository.getAllBooks();
    final annotations = _annotationRepository.getAllAnnotations();
    final collections = _collectionRepository.getAllCollections();

    var bookBytes = 0;
    var coverBytes = 0;
    for (final book in books) {
      bookBytes += book.safeFileSize;
      if (book.coverPath != null && book.coverPath!.isNotEmpty) {
        coverBytes += _estimatedCoverSizeBytes;
      }
    }

    return BackupEstimate(
      bookCount: books.length,
      annotationCount: annotations.length,
      collectionCount: collections.length,
      estimatedBookBytes: bookBytes,
      estimatedCoverBytes: coverBytes,
    );
  }

  /// Creates a `.ferrous` backup archive via direct zero-temp streaming.
  ///
  /// Returns `null` if the user cancels the destination picker.
  Future<BackupExportResult?> createBackup({
    bool includeBooks = true,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    final stopwatch = Stopwatch()..start();

    await _flushAllPersistence();

    final suggestedName = _buildSuggestedBackupFileName(DateTime.now());
    final picked =
        await _platform.pickSaveLocation(suggestedName: suggestedName);
    if (picked == null) return null;

    onProgress?.call(
      const BackupProgress(
        phase: 'preparing',
        bytesProcessed: 0,
        totalBytes: 0,
        itemsProcessed: 0,
        totalItems: 0,
        currentItemName: 'Preparing library snapshot...',
      ),
    );

    final books = _bookRepository.getAllBooks();
    final annotations = _annotationRepository.getAllAnnotations();
    final collections = _collectionRepository.getAllCollections();
    final readerConfig = _readerThemeRepository.config;
    final settingsBox = await _openSettingsBox();
    final filteredSettings = filterBackupSettings(settingsBox.toMap());

    // Ensure current live TTS/theme/dimension/bubble/reminder values are captured.
    filteredSettings['app_theme'] = _themeController.currentTheme.name;
    filteredSettings['app_dimension'] =
        _dimensionController.currentState.dimension.name;
    filteredSettings['sync_dimension_with_theme'] =
        _dimensionController.currentState.autoSyncWithTheme;
    filteredSettings['tts_highlight_style'] =
        _readerThemeRepository.highlightStyle.name;
    filteredSettings['tts_highlight_mode'] =
        _readerThemeRepository.highlightMode.name;
    filteredSettings['tts_speech_rate'] = _readerThemeRepository.ttsSpeechRate;
    filteredSettings[BubbleSettingsController.keyBubbleModeEnabled] =
        _bubbleSettingsController.bubbleModeEnabled;
    filteredSettings[BubbleSettingsController.keyAutoMinimizeOnHome] =
        _bubbleSettingsController.autoMinimizeOnHome;
    filteredSettings[BubbleSettingsController.keyAutoTuck] =
        _bubbleSettingsController.autoTuck;
    filteredSettings[BubbleSettingsController.keyMaxCount] =
        _bubbleSettingsController.maxCount;
    final reminderController = _annotationReminderController;
    if (reminderController != null) {
      filteredSettings[AnnotationReminderController.keyEnabled] =
          reminderController.enabled;
      filteredSettings[AnnotationReminderController.keyHour] =
          reminderController.hour;
      filteredSettings[AnnotationReminderController.keyMinute] =
          reminderController.minute;
      filteredSettings[AnnotationReminderController.keySkipIfViewedToday] =
          reminderController.skipIfViewedToday;
    }

    String? defaultCoversDir;
    try {
      defaultCoversDir = await _platform.getCoversDirectoryPath();
    } catch (_) {}

    final bookRecords = <BackupBookRecord>[];
    final sourceEntries = <BackupSourceEntry>[];
    var totalUnpackedBookBytes = 0;
    var totalUnpackedCoverBytes = 0;
    var hasAnyCover = false;

    for (final book in books) {
      final normalizedFormat = _resolveNormalizedFormat(book);
      String? archiveBookEntry;

      if (includeBooks) {
        final hasFilePath = book.filePath.isNotEmpty;
        final hasSourceUri =
            book.sourceUri != null && book.sourceUri!.isNotEmpty;
        if (hasFilePath || hasSourceUri) {
          archiveBookEntry = 'books/${book.id}.$normalizedFormat';
          var expectedBytes = book.safeFileSize;
          String? readableFilePath;
          if (hasFilePath) {
            final file = File(book.filePath);
            if (await file.exists()) {
              readableFilePath = book.filePath;
              try {
                expectedBytes = await file.length();
              } catch (_) {}
            }
          }

          totalUnpackedBookBytes += expectedBytes;
          sourceEntries.add(
            BackupSourceEntry(
              archivePath: archiveBookEntry,
              bookId: book.id,
              displayName: book.title.isNotEmpty ? book.title : '${book.id}.$normalizedFormat',
              sourcePath: readableFilePath,
              sourceUri: hasSourceUri ? book.sourceUri : null,
              isCompressible: normalizedFormat == 'txt',
              expectedBytes: expectedBytes,
              isCover: false,
            ),
          );
        }
      }

      String? archiveCoverEntry;
      final coverFile = await _resolveExistingCoverFile(book, defaultCoversDir);
      if (coverFile != null) {
        var coverLen = 0;
        try {
          coverLen = await coverFile.length();
        } catch (_) {}
        if (coverLen > 0) {
          hasAnyCover = true;
          archiveCoverEntry = 'covers/${book.id}.png';
          totalUnpackedCoverBytes += coverLen;
          sourceEntries.add(
            BackupSourceEntry(
              archivePath: archiveCoverEntry,
              bookId: book.id,
              displayName: '${book.title} (cover)',
              sourcePath: coverFile.path,
              isCompressible: false,
              expectedBytes: coverLen,
              isCover: true,
            ),
          );
        }
      }

      bookRecords.add(
        BackupBookRecord.fromBook(
          book,
          archiveBookEntry: archiveBookEntry,
          archiveCoverEntry: archiveCoverEntry,
        ),
      );
    }

    final appVersion = await _getAppVersion();
    final manifest = BackupManifest(
      schemaVersion: kBackupSchemaVersion,
      appVersion: appVersion,
      platform: _platformName,
      createdAt: DateTime.now().toUtc(),
      includesBookFiles: includeBooks,
      includesCovers: hasAnyCover,
      totalUnpackedBookBytes: totalUnpackedBookBytes,
      totalUnpackedCoverBytes: totalUnpackedCoverBytes,
      books: bookRecords,
      annotations: annotations
          .map(BackupAnnotationRecord.fromAnnotation)
          .toList(growable: false),
      collections: collections
          .map(BackupCollectionRecord.fromCollection)
          .toList(growable: false),
      readerThemeConfig: BackupReaderThemeRecord.fromConfig(readerConfig),
      settings: filteredSettings,
    );

    final nativeResult = await _platform.exportBackup(
      destPathOrUri: picked.pathOrUri,
      manifestJson: manifest.toJsonString(),
      entries: sourceEntries,
      onProgress: onProgress,
    );

    stopwatch.stop();
    return BackupExportResult(
      destinationLabel: picked.displayName,
      destinationPathOrUri: picked.pathOrUri,
      bytesWritten: nativeResult.bytesWritten,
      bookCount: books.length,
      bundledBookFileCount: nativeResult.bundledBookFileCount,
      coverCount: nativeResult.coverCount,
      annotationCount: annotations.length,
      collectionCount: collections.length,
      includesBookFiles: includeBooks,
      skippedFiles: nativeResult.skippedFiles,
      elapsed: stopwatch.elapsed,
    );
  }

  /// Opens the backup file picker and reads only ZIP Entry #1 (`manifest.json`).
  ///
  /// Returns `null` if the user cancels the picker.
  Future<BackupInspectResult?> pickAndInspectBackup() async {
    final picked = await _platform.pickBackupFile();
    if (picked == null) return null;
    return inspectBackupAt(
      picked.pathOrUri,
      displayName: picked.displayName,
    );
  }

  /// Inspects a specific `.ferrous` backup path or SAF URI without extracting files.
  Future<BackupInspectResult> inspectBackupAt(
    String sourcePathOrUri, {
    String? displayName,
  }) async {
    final payload = await _platform.inspectBackup(
      sourcePathOrUri,
      displayName: displayName,
    );
    final manifest = BackupManifest.fromJsonString(payload.manifestJson);
    return BackupInspectResult(
      sourcePathOrUri: sourcePathOrUri,
      displayName: payload.displayName,
      backupFileSize: payload.backupFileSize,
      manifest: manifest,
      availableStorageBytes: payload.availableStorageBytes,
    );
  }

  /// Restores a previously inspected `.ferrous` backup using [mode].
  Future<BackupRestoreResult> restoreBackup(
    BackupInspectResult inspected, {
    required BackupRestoreMode mode,
    bool restoreSettings = true,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    final stopwatch = Stopwatch()..start();
    final manifest = inspected.manifest;

    // 1. Pre-flight free storage verification before touching any files or Hive.
    if (inspected.hasInsufficientStorage) {
      final needed = AppCacheService.formatBytes(
        inspected.requiredUnpackedBytes + kBackupMinStorageHeadroomBytes,
      );
      final available =
          AppCacheService.formatBytes(inspected.availableStorageBytes ?? 0);
      throw BackupException(
        'Not enough free storage to restore this backup (need $needed, have $available).',
        code: 'INSUFFICIENT_STORAGE',
      );
    }

    // 2. Quiesce active TTS and floating bubble sessions.
    await _ttsCoordinator?.stopAll();
    final bubbleSession = _bubbleSessionController;
    if (bubbleSession != null && bubbleSession.hasActiveOrSuspendedSession) {
      await bubbleSession.closeAllBubbles(closeMainApp: false);
    }

    // 3. Prepare extraction parameters.
    final booksDir = await _platform.getInternalBooksDirectoryPath();
    final coversDir = await _platform.getCoversDirectoryPath();

    final existingBooks = _bookRepository.getAllBooks();
    final existingById = <String, Book>{for (final b in existingBooks) b.id: b};

    // Never wipe existing local book files on disk if the archive is progress-only.
    final effectiveNativeMode = manifest.includesBookFiles
        ? mode
        : BackupRestoreMode.merge;

    final bookTargetNames = <String, String>{};
    final bookEntryIds = <String, String>{};
    final coverEntryIds = <String, String>{};
    final skipBookEntries = <String>[];

    for (final record in manifest.books) {
      final bookEntry = record.archiveBookEntry;
      if (manifest.includesBookFiles && bookEntry != null) {
        bookTargetNames[bookEntry] = record.preferredRestoredFileName;
        bookEntryIds[bookEntry] = record.id;

        if (effectiveNativeMode == BackupRestoreMode.merge) {
          final existing = existingById[record.id];
          if (existing != null && await _bookHasValidSource(existing)) {
            skipBookEntries.add(bookEntry);
          }
        }
      }

      final coverEntry = record.archiveCoverEntry;
      if (manifest.includesCovers && coverEntry != null) {
        coverEntryIds[coverEntry] = record.id;
      }
    }

    // 4. Single-pass streaming extraction.
    final nativeRestore = await _platform.restoreBackup(
      sourcePathOrUri: inspected.sourcePathOrUri,
      mode: effectiveNativeMode,
      booksDir: booksDir,
      coversDir: coversDir,
      bookTargetNames: bookTargetNames,
      bookEntryIds: bookEntryIds,
      coverEntryIds: coverEntryIds,
      skipBookEntries: skipBookEntries,
      totalExpectedBytes: manifest.totalUnpackedBytes,
      onProgress: onProgress,
    );

    // 5. Commit Hive metadata & reload live controllers (rollback native files on error).
    var booksRestored = 0;
    var booksUpdated = 0;
    var unmatchedProgressOnlyBooks = 0;
    var annotationsRestored = 0;
    var collectionsRestored = 0;
    var needsBubbleOverlayPermission = false;
    var needsNotificationPermission = false;
    final skippedFiles = <BackupSkippedFile>[];

    try {
      onProgress?.call(
        const BackupProgress(
          phase: 'committing',
          bytesProcessed: 0,
          totalBytes: 0,
          itemsProcessed: 0,
          totalItems: 0,
          currentItemName: 'Updating library and settings...',
        ),
      );

      if (mode == BackupRestoreMode.replace && manifest.includesBookFiles) {
        final restoredBooks = <Book>[];
        final validBookIds = <String>{};

        for (final record in manifest.books) {
          final extractedPath = nativeRestore.extractedBooks[record.id];
          if (extractedPath == null || extractedPath.isEmpty) {
            skippedFiles.add(
              BackupSkippedFile(
                bookId: record.id,
                title: record.title,
                archivePath: record.archiveBookEntry ?? '',
                reason: 'Book file was not included in this backup archive.',
              ),
            );
            continue;
          }
          final coverPath = nativeRestore.extractedCovers[record.id];
          final extractedSize = nativeRestore.extractedBookSizes[record.id];
          final book = record.toBook(
            filePath: extractedPath,
            coverPath: coverPath,
            sourceType: BookSourceType.imported,
            sourceUri: null,
            overrideFileSize: extractedSize,
          );
          restoredBooks.add(book);
          validBookIds.add(book.id);
        }

        final restoredAnnotations = manifest.annotations
            .where((a) => validBookIds.contains(a.bookId))
            .map((a) => a.toAnnotation())
            .toList(growable: false);

        final restoredCollections = manifest.collections
            .map(
              (c) => c.toCollection(
                overrideBookIds: c.bookIds
                    .where((id) => validBookIds.contains(id))
                    .toList(growable: false),
              ),
            )
            .toList(growable: false);

        await _bookRepository.replaceAllBooks(restoredBooks);
        await _annotationRepository.replaceAllAnnotations(restoredAnnotations);
        await _collectionRepository.replaceAllCollections(restoredCollections);

        booksRestored = restoredBooks.length;
        annotationsRestored = restoredAnnotations.length;
        collectionsRestored = restoredCollections.length;
      } else {
        // Merge mode (or progress-only backup): match existing books cleanly.
        final mergedBooksById = <String, Book>{
          for (final b in existingBooks) b.id: b,
        };
        final upsertedBooks = <Book>[];
        final idRemap = <String, String>{};

        for (final record in manifest.books) {
          var existing = mergedBooksById[record.id];
          if (existing == null && !manifest.includesBookFiles) {
            existing = _findProgressOnlyMatch(record, mergedBooksById.values);
          }

          if (existing != null) {
            idRemap[record.id] = existing.id;
            final merged = await _mergeBookRecord(
              existing: existing,
              incoming: record,
              extractedBookPath: nativeRestore.extractedBooks[record.id],
              extractedBookSize: nativeRestore.extractedBookSizes[record.id],
              extractedCoverPath: nativeRestore.extractedCovers[record.id],
            );
            mergedBooksById[existing.id] = merged;
            upsertedBooks.add(merged);
            booksUpdated++;
          } else if (manifest.includesBookFiles) {
            final extractedPath = nativeRestore.extractedBooks[record.id];
            if (extractedPath == null || extractedPath.isEmpty) {
              skippedFiles.add(
                BackupSkippedFile(
                  bookId: record.id,
                  title: record.title,
                  archivePath: record.archiveBookEntry ?? '',
                  reason: 'Book file was not included in this backup archive.',
                ),
              );
              continue;
            }
            final newBook = record.toBook(
              filePath: extractedPath,
              coverPath: nativeRestore.extractedCovers[record.id],
              sourceType: BookSourceType.imported,
              sourceUri: null,
              overrideFileSize: nativeRestore.extractedBookSizes[record.id],
            );
            mergedBooksById[newBook.id] = newBook;
            upsertedBooks.add(newBook);
            booksRestored++;
          } else {
            unmatchedProgressOnlyBooks++;
          }
        }

        if (upsertedBooks.isNotEmpty) {
          await _bookRepository.upsertBooks(upsertedBooks);
        }

        // Merge annotations by ID, remapping bookId where matched.
        final annotationsToUpsert = <Annotation>[];
        for (final record in manifest.annotations) {
          final targetBookId = idRemap[record.bookId] ?? record.bookId;
          if (!mergedBooksById.containsKey(targetBookId)) {
            continue;
          }
          annotationsToUpsert.add(
            record.toAnnotation(overrideBookId: targetBookId),
          );
        }
        if (annotationsToUpsert.isNotEmpty) {
          await _annotationRepository.upsertAnnotations(annotationsToUpsert);
          annotationsRestored = annotationsToUpsert.length;
        }

        // Merge collections by ID or case-insensitive name, unioning bookIds.
        final existingCollections = _collectionRepository.getAllCollections();
        final byCollectionId = <String, Collection>{
          for (final c in existingCollections) c.id: c,
        };
        final byNormalizedName = <String, Collection>{
          for (final c in existingCollections) c.name.trim().toLowerCase(): c,
        };
        final collectionsToUpsert = <Collection>[];

        for (final record in manifest.collections) {
          final remappedIds = <String>[];
          for (final rawId in record.bookIds) {
            final targetId = idRemap[rawId] ?? rawId;
            if (mergedBooksById.containsKey(targetId) &&
                !remappedIds.contains(targetId)) {
              remappedIds.add(targetId);
            }
          }

          final existingCollection = byCollectionId[record.id] ??
              byNormalizedName[record.name.trim().toLowerCase()];

          if (existingCollection != null) {
            final combined = List<String>.from(existingCollection.bookIds);
            for (final id in remappedIds) {
              if (!combined.contains(id)) {
                combined.add(id);
              }
            }
            final updated = existingCollection.copyWith(bookIds: combined);
            byCollectionId[updated.id] = updated;
            byNormalizedName[updated.name.trim().toLowerCase()] = updated;
            collectionsToUpsert.add(updated);
          } else {
            final created = record.toCollection(overrideBookIds: remappedIds);
            byCollectionId[created.id] = created;
            byNormalizedName[created.name.trim().toLowerCase()] = created;
            collectionsToUpsert.add(created);
          }
        }
        if (collectionsToUpsert.isNotEmpty) {
          await _collectionRepository.upsertCollections(collectionsToUpsert);
          collectionsRestored = collectionsToUpsert.length;
        }
      }

      if (restoreSettings) {
        final perms = await _applyRestoredSettings(manifest);
        needsBubbleOverlayPermission = perms.needsOverlayPermission;
        needsNotificationPermission = perms.needsNotificationPermission;
      }

      await _flushAllPersistence();
    } catch (_) {
      await _platform.rollbackRestore(nativeRestore.restoreToken);
      rethrow;
    }

    // 6. Commit cleanup & refresh live caches.
    onProgress?.call(
      const BackupProgress(
        phase: 'cleaning_up',
        bytesProcessed: 0,
        totalBytes: 0,
        itemsProcessed: 0,
        totalItems: 0,
        currentItemName: 'Finalizing restore...',
      ),
    );
    await _platform.commitRestoreCleanup(nativeRestore.restoreToken);
    try {
      await _libraryLocationRepository?.refreshLocations();
    } catch (e) {
      debugPrint('BackupService: refreshLocations after restore failed: $e');
    }
    _clearImageCache();

    stopwatch.stop();
    return BackupRestoreResult(
      mode: mode,
      booksRestored: booksRestored,
      booksUpdated: booksUpdated,
      unmatchedProgressOnlyBooks: unmatchedProgressOnlyBooks,
      annotationsRestored: annotationsRestored,
      collectionsRestored: collectionsRestored,
      settingsRestored: restoreSettings,
      skippedFiles: skippedFiles,
      needsBubbleOverlayPermission: needsBubbleOverlayPermission,
      needsNotificationPermission: needsNotificationPermission,
      elapsed: stopwatch.elapsed,
    );
  }

  /// Requests cancellation of any in-flight native backup or restore stream.
  Future<void> cancel() => _platform.cancelActiveOperation();

  Future<({bool needsOverlayPermission, bool needsNotificationPermission})>
      _applyRestoredSettings(BackupManifest manifest) async {
    final settings = filterBackupSettings(manifest.settings);
    var needsOverlayPermission = false;
    var needsNotificationPermission = false;

    // 1. AppTheme (isUserInitiated: false so Dimension / ViewMode aren't clobbered).
    final themeName = settings['app_theme'] as String?;
    final restoredTheme = _parseEnumByName(AppTheme.values, themeName);
    if (restoredTheme != null) {
      await _themeController.applyRestoredTheme(restoredTheme);
    }

    // 2. AppDimension & Auto-Sync (without bumping themeLayoutSyncRevision).
    final dimName = settings['app_dimension'] as String?;
    final restoredDim = _parseEnumByName(AppDimension.values, dimName);
    final rawAutoSync = settings['sync_dimension_with_theme'];
    if (restoredDim != null || rawAutoSync is bool) {
      await _dimensionController.applyRestoredState(
        dimension: restoredDim ?? _dimensionController.currentState.dimension,
        autoSyncWithTheme: rawAutoSync is bool
            ? rawAutoSync
            : _dimensionController.currentState.autoSyncWithTheme,
      );
    }

    // 3. ReaderThemeConfig & TTS reader preferences (cancels any E-Ink debounce from step 1).
    final highlightStyle = _parseEnumByName(
      TtsHighlightStyle.values,
      settings['tts_highlight_style'] as String?,
    );
    final highlightMode = _parseEnumByName(
      TtsHighlightMode.values,
      settings['tts_highlight_mode'] as String?,
    );
    final rawSpeechRate = settings['tts_speech_rate'];
    final speechRate = rawSpeechRate is num ? rawSpeechRate.toDouble() : null;

    await _readerThemeRepository.applyRestoredSettings(
      config: manifest.readerThemeConfig?.toConfig() ??
          _readerThemeRepository.config,
      highlightStyle: highlightStyle,
      highlightMode: highlightMode,
      ttsSpeechRate: speechRate,
    );

    // 4. Write remaining allowed keys directly to 'settings' box
    // (triggers LibraryController's settings box watcher immediately).
    final settingsBox = await _openSettingsBox();
    for (final entry in settings.entries) {
      if (_handledControllerSettingKeys.contains(entry.key) ||
          kExcludedSettingsKeys.contains(entry.key)) {
        continue;
      }
      await settingsBox.put(entry.key, entry.value);
    }

    // 5. Floating Bubbles (permission-gated).
    final rawBubbleEnabled =
        settings[BubbleSettingsController.keyBubbleModeEnabled];
    final rawAutoMin =
        settings[BubbleSettingsController.keyAutoMinimizeOnHome];
    final rawAutoTuck = settings[BubbleSettingsController.keyAutoTuck];
    final rawMaxCount = settings[BubbleSettingsController.keyMaxCount];

    bool? resolvedBubbleEnabled;
    if (rawBubbleEnabled is bool) {
      if (rawBubbleEnabled) {
        final hasOverlay = await _checkOverlayPermission();
        if (hasOverlay) {
          resolvedBubbleEnabled = true;
        } else {
          resolvedBubbleEnabled = false;
          needsOverlayPermission = true;
        }
      } else {
        resolvedBubbleEnabled = false;
      }
    }

    if (resolvedBubbleEnabled != null ||
        rawAutoMin is bool ||
        rawAutoTuck is bool ||
        rawMaxCount is num) {
      await _bubbleSettingsController.applyRestoredSettings(
        bubbleModeEnabled: resolvedBubbleEnabled,
        autoMinimizeOnHome: rawAutoMin is bool ? rawAutoMin : null,
        autoTuck: rawAutoTuck is bool ? rawAutoTuck : null,
        maxCount: rawMaxCount is num ? rawMaxCount.toInt() : null,
      );
    }

    // 6. Annotation Reminder (permission-gated).
    final rawReminderEnabled =
        settings[AnnotationReminderController.keyEnabled];
    final rawReminderHour = settings[AnnotationReminderController.keyHour];
    final rawReminderMinute = settings[AnnotationReminderController.keyMinute];
    final rawSkipToday =
        settings[AnnotationReminderController.keySkipIfViewedToday];

    bool? resolvedReminderEnabled;
    if (rawReminderEnabled is bool) {
      if (rawReminderEnabled) {
        final hasNotif = await _checkNotificationPermission();
        if (hasNotif) {
          resolvedReminderEnabled = true;
        } else {
          resolvedReminderEnabled = false;
          needsNotificationPermission = true;
        }
      } else {
        resolvedReminderEnabled = false;
      }
    }

    if (resolvedReminderEnabled != null ||
        rawReminderHour is num ||
        rawReminderMinute is num ||
        rawSkipToday is bool) {
      final reminderController = _annotationReminderController;
      if (reminderController != null) {
        await reminderController.applyRestoredSettings(
          enabled: resolvedReminderEnabled,
          hour: rawReminderHour is num ? rawReminderHour.toInt() : null,
          minute: rawReminderMinute is num ? rawReminderMinute.toInt() : null,
          skipIfViewedToday: rawSkipToday is bool ? rawSkipToday : null,
        );
      } else {
        if (resolvedReminderEnabled != null) {
          await settingsBox.put(
            AnnotationReminderController.keyEnabled,
            resolvedReminderEnabled,
          );
        }
        if (rawReminderHour is num) {
          await settingsBox.put(
            AnnotationReminderController.keyHour,
            rawReminderHour.toInt().clamp(0, 23),
          );
        }
        if (rawReminderMinute is num) {
          await settingsBox.put(
            AnnotationReminderController.keyMinute,
            rawReminderMinute.toInt().clamp(0, 59),
          );
        }
        if (rawSkipToday is bool) {
          await settingsBox.put(
            AnnotationReminderController.keySkipIfViewedToday,
            rawSkipToday,
          );
        }
      }
    }

    await settingsBox.flush();
    return (
      needsOverlayPermission: needsOverlayPermission,
      needsNotificationPermission: needsNotificationPermission,
    );
  }

  Future<Book> _mergeBookRecord({
    required Book existing,
    required BackupBookRecord incoming,
    required String? extractedBookPath,
    required int? extractedBookSize,
    required String? extractedCoverPath,
  }) async {
    final useIncomingProgress = !existing.hasBeenOpened ||
        (incoming.hasBeenOpened &&
            incoming.lastOpenedMs >=
                existing.lastOpened.millisecondsSinceEpoch);

    final hasValidExistingFile = await _bookHasValidSource(existing);
    final String resolvedFilePath;
    final BookSourceType resolvedSourceType;
    final String? resolvedSourceUri;
    final int? resolvedFileSize;

    if (!hasValidExistingFile &&
        extractedBookPath != null &&
        extractedBookPath.isNotEmpty) {
      resolvedFilePath = extractedBookPath;
      resolvedSourceType = BookSourceType.imported;
      resolvedSourceUri = null;
      resolvedFileSize = extractedBookSize ?? incoming.fileSize ?? existing.fileSize;
    } else {
      resolvedFilePath = existing.filePath;
      resolvedSourceType = existing.sourceType;
      resolvedSourceUri = existing.sourceUri;
      resolvedFileSize = existing.fileSize ?? incoming.fileSize;
    }

    String? resolvedCoverPath = existing.coverPath;
    final existingCoverMissing = resolvedCoverPath == null ||
        resolvedCoverPath.isEmpty ||
        !await File(resolvedCoverPath).exists();
    if (existingCoverMissing &&
        extractedCoverPath != null &&
        extractedCoverPath.isNotEmpty) {
      resolvedCoverPath = extractedCoverPath;
    }

    return Book(
      id: existing.id,
      title: existing.title.isNotEmpty ? existing.title : incoming.title,
      author: existing.author.isNotEmpty ? existing.author : incoming.author,
      filePath: resolvedFilePath,
      format: existing.format,
      currentPage:
          useIncomingProgress ? incoming.currentPage : existing.currentPage,
      totalPages: useIncomingProgress
          ? (incoming.totalPages > 0 ? incoming.totalPages : existing.totalPages)
          : (existing.totalPages > 0 ? existing.totalPages : incoming.totalPages),
      sectionIndex:
          useIncomingProgress ? incoming.sectionIndex : existing.sectionIndex,
      scrollPosition: useIncomingProgress
          ? incoming.scrollPosition
          : existing.scrollPosition,
      coverPath: resolvedCoverPath,
      sourceType: resolvedSourceType,
      sourceUri: resolvedSourceUri,
      readingMode: useIncomingProgress
          ? parseReadingMode(incoming.readingMode)
          : existing.readingMode,
      lastReadingSentenceStart: useIncomingProgress
          ? incoming.lastReadingSentenceStart
          : existing.lastReadingSentenceStart,
      lastReadingSentenceEnd: useIncomingProgress
          ? incoming.lastReadingSentenceEnd
          : existing.lastReadingSentenceEnd,
      lastTtsSentenceStart: useIncomingProgress
          ? incoming.lastTtsSentenceStart
          : existing.lastTtsSentenceStart,
      lastTtsSentenceEnd: useIncomingProgress
          ? incoming.lastTtsSentenceEnd
          : existing.lastTtsSentenceEnd,
      lastTtsPage:
          useIncomingProgress ? incoming.lastTtsPage : existing.lastTtsPage,
      lastTtsSection: useIncomingProgress
          ? incoming.lastTtsSection
          : existing.lastTtsSection,
      fileSize: resolvedFileSize,
      fileLastModified: existing.fileLastModified ??
          (incoming.fileLastModifiedMs != null
              ? DateTime.fromMillisecondsSinceEpoch(incoming.fileLastModifiedMs!)
              : null),
      hasBeenOpened: existing.hasBeenOpened || incoming.hasBeenOpened,
      lastOpened: useIncomingProgress
          ? DateTime.fromMillisecondsSinceEpoch(incoming.lastOpenedMs)
          : existing.lastOpened,
      addedAt: existing.addedAt,
    );
  }

  Book? _findProgressOnlyMatch(
    BackupBookRecord record,
    Iterable<Book> candidates,
  ) {
    final targetFmt = record.format.toLowerCase().trim();
    final targetFileName = record.originalFileName.toLowerCase().trim();
    final targetTitle = record.title.toLowerCase().trim();
    final targetSize = record.fileSize;

    Book? titleMatch;
    for (final book in candidates) {
      if (book.format.toLowerCase().trim() != targetFmt) continue;
      final sizeMatches = targetSize == null ||
          book.fileSize == null ||
          book.fileSize == targetSize;
      if (!sizeMatches) continue;

      final existingName = extractFileNameFromPath(book.filePath).toLowerCase().trim();
      if (existingName.isNotEmpty && existingName == targetFileName) {
        return book;
      }
      if (titleMatch == null &&
          targetTitle.isNotEmpty &&
          book.title.toLowerCase().trim() == targetTitle) {
        titleMatch = book;
      }
    }
    return titleMatch;
  }

  Future<bool> _bookHasValidSource(Book book) async {
    if (book.filePath.isNotEmpty) {
      try {
        if (await File(book.filePath).exists()) {
          return true;
        }
      } catch (_) {}
    }
    if (book.sourceType == BookSourceType.linked &&
        book.sourceUri != null &&
        book.sourceUri!.isNotEmpty) {
      return true;
    }
    return false;
  }

  Future<File?> _resolveExistingCoverFile(
    Book book,
    String? defaultCoversDir,
  ) async {
    final explicit = book.coverPath;
    if (explicit != null && explicit.isNotEmpty) {
      final f = File(explicit);
      if (await f.exists()) return f;
    }
    if (defaultCoversDir != null && defaultCoversDir.isNotEmpty) {
      final fallback =
          File('$defaultCoversDir${Platform.pathSeparator}${book.id}.png');
      if (await fallback.exists()) return fallback;
    }
    return null;
  }

  String _resolveNormalizedFormat(Book book) {
    final fmt = book.format
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (fmt.isNotEmpty) return fmt;
    final name = extractFileNameFromPath(book.filePath);
    final dot = name.lastIndexOf('.');
    if (dot > 0 && dot < name.length - 1) {
      final ext = name
          .substring(dot + 1)
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (ext.isNotEmpty) return ext;
    }
    return 'bin';
  }

  Future<void> _flushAllPersistence() async {
    await _readerThemeRepository.flush();
    try {
      await _bookRepository.box.flush();
    } catch (_) {}
    try {
      await _annotationRepository.box.flush();
    } catch (_) {}
    try {
      await _collectionRepository.box.flush();
    } catch (_) {}
    try {
      final settingsBox = await _openSettingsBox();
      await settingsBox.flush();
    } catch (_) {}
  }

  String _buildSuggestedBackupFileName(DateTime now) {
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return 'ferrous-backup-$y$m$d-$hh$mm.ferrous';
  }

  T? _parseEnumByName<T extends Enum>(List<T> values, String? name) {
    if (name == null || name.isEmpty) return null;
    for (final v in values) {
      if (v.name == name) return v;
    }
    return null;
  }
}
