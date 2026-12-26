import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ferrous/core/errors/exceptions.dart';
import 'package:ferrous/core/models/backup_models.dart';
import 'package:ferrous/src/rust/api/backup.dart' as rust_backup;

@immutable
class PickedBackupLocation {
  final String pathOrUri;
  final String displayName;
  final int? size;

  const PickedBackupLocation({
    required this.pathOrUri,
    required this.displayName,
    this.size,
  });
}

@immutable
class NativeInspectPayload {
  final String manifestJson;
  final int backupFileSize;
  final String displayName;
  final int? availableStorageBytes;

  const NativeInspectPayload({
    required this.manifestJson,
    required this.backupFileSize,
    required this.displayName,
    this.availableStorageBytes,
  });
}

@immutable
class NativeExportPayload {
  final int bytesWritten;
  final int bundledBookFileCount;
  final int coverCount;
  final List<BackupSkippedFile> skippedFiles;

  const NativeExportPayload({
    required this.bytesWritten,
    required this.bundledBookFileCount,
    required this.coverCount,
    this.skippedFiles = const [],
  });
}

@immutable
class NativeRestorePayload {
  final String restoreToken;
  final Map<String, String> extractedBooks;
  final Map<String, int> extractedBookSizes;
  final Map<String, String> extractedCovers;

  const NativeRestorePayload({
    required this.restoreToken,
    required this.extractedBooks,
    required this.extractedBookSizes,
    required this.extractedCovers,
  });
}

/// Abstract streaming transport implemented by [BackupPlatformService] and
/// replaceable with in-memory/filesystem fakes in unit tests.
abstract class BackupPlatformTransport {
  Future<PickedBackupLocation?> pickSaveLocation({
    required String suggestedName,
  });

  Future<PickedBackupLocation?> pickBackupFile();

  Future<NativeInspectPayload> inspectBackup(
    String sourcePathOrUri, {
    String? displayName,
  });

  Future<NativeExportPayload> exportBackup({
    required String destPathOrUri,
    required String manifestJson,
    required List<BackupSourceEntry> entries,
    void Function(BackupProgress progress)? onProgress,
  });

  Future<NativeRestorePayload> restoreBackup({
    required String sourcePathOrUri,
    required BackupRestoreMode mode,
    required String booksDir,
    required String coversDir,
    required Map<String, String> bookTargetNames,
    required Map<String, String> bookEntryIds,
    required Map<String, String> coverEntryIds,
    required List<String> skipBookEntries,
    required int totalExpectedBytes,
    void Function(BackupProgress progress)? onProgress,
  });

  Future<void> commitRestoreCleanup(String restoreToken);

  Future<void> rollbackRestore(String restoreToken);

  Future<void> cancelActiveOperation();

  Future<int?> getAvailableStorageBytes();

  Future<String> getInternalBooksDirectoryPath();

  Future<String> getCoversDirectoryPath();

  Future<int> cleanupInterruptedRestoreArtifacts();
}

/// Cross-platform streaming transport layer:
/// - Android: `MethodChannel('com.juansofly.ferrous/backup')` +
///   `EventChannel('com.juansofly.ferrous/backup_progress')` backed by `BackupHandler.kt`.
/// - Desktop: `FilePicker` + Rust FRB streaming engine (`rust/src/api/backup.rs`).
class BackupPlatformService implements BackupPlatformTransport {
  static const String channelName = 'com.juansofly.ferrous/backup';
  static const String progressChannelName =
      'com.juansofly.ferrous/backup_progress';

  final MethodChannel _channel;
  final EventChannel _progressChannel;

  BackupPlatformService({
    MethodChannel? channel,
    EventChannel? progressChannel,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _progressChannel =
            progressChannel ?? const EventChannel(progressChannelName);

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<PickedBackupLocation?> pickSaveLocation({
    required String suggestedName,
  }) async {
    if (_isAndroid) {
      try {
        final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
          'pickBackupSaveLocation',
          <String, dynamic>{'suggestedName': suggestedName},
        );
        if (raw == null) return null;
        final uri = raw['uri'] as String?;
        if (uri == null || uri.isEmpty) return null;
        final name = (raw['displayName'] as String?) ?? suggestedName;
        return PickedBackupLocation(pathOrUri: uri, displayName: name);
      } on PlatformException catch (e) {
        throw _mapPlatformException(e, fallback: 'Unable to open save location picker.');
      }
    }

    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Ferrous Backup',
      fileName: suggestedName,
      type: FileType.custom,
      allowedExtensions: const ['ferrous'],
    );
    if (savedPath == null || savedPath.trim().isEmpty) return null;

    var finalPath = savedPath.trim();
    if (!finalPath.toLowerCase().endsWith('.ferrous')) {
      finalPath = '$finalPath.ferrous';
    }
    return PickedBackupLocation(
      pathOrUri: finalPath,
      displayName: extractFileNameFromPath(finalPath),
    );
  }

  @override
  Future<PickedBackupLocation?> pickBackupFile() async {
    if (_isAndroid) {
      try {
        final raw = await _channel
            .invokeMethod<Map<dynamic, dynamic>>('pickBackupFile');
        if (raw == null) return null;
        final uri = raw['uri'] as String?;
        if (uri == null || uri.isEmpty) return null;
        final name = (raw['displayName'] as String?) ?? 'backup.ferrous';
        final size = (raw['size'] as num?)?.toInt();
        return PickedBackupLocation(
          pathOrUri: uri,
          displayName: name,
          size: size,
        );
      } on PlatformException catch (e) {
        throw _mapPlatformException(e, fallback: 'Unable to open backup file picker.');
      }
    }

    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Choose Ferrous Backup',
      type: FileType.custom,
      allowedExtensions: const ['ferrous', 'zip'],
      allowMultiple: false,
    );
    final file = picked?.files.isNotEmpty == true ? picked!.files.first : null;
    final path = file?.path;
    if (path == null || path.isEmpty) return null;
    return PickedBackupLocation(
      pathOrUri: path,
      displayName: file!.name.isNotEmpty ? file.name : extractFileNameFromPath(path),
      size: file.size,
    );
  }

  @override
  Future<NativeInspectPayload> inspectBackup(
    String sourcePathOrUri, {
    String? displayName,
  }) async {
    if (_isAndroid) {
      try {
        final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
          'inspectBackup',
          <String, dynamic>{'srcUri': sourcePathOrUri},
        );
        if (raw == null) {
          throw const BackupException('Empty response while inspecting backup.');
        }
        return NativeInspectPayload(
          manifestJson: (raw['manifestJson'] as String?) ?? '',
          backupFileSize: (raw['backupFileSize'] as num?)?.toInt() ?? 0,
          displayName: (raw['displayName'] as String?) ??
              displayName ??
              'backup.ferrous',
          availableStorageBytes: (raw['availableStorageBytes'] as num?)?.toInt(),
        );
      } on PlatformException catch (e) {
        throw _mapPlatformException(e, fallback: 'Failed to inspect backup file.');
      }
    }

    try {
      final res =
          await rust_backup.inspectBackupArchive(archivePath: sourcePathOrUri);
      return NativeInspectPayload(
        manifestJson: res.manifestJson,
        backupFileSize: res.backupFileSize.toInt(),
        displayName: displayName ?? extractFileNameFromPath(sourcePathOrUri),
        availableStorageBytes: null,
      );
    } catch (e) {
      throw _mapRustError(e, fallback: 'Failed to inspect backup file.');
    }
  }

  @override
  Future<NativeExportPayload> exportBackup({
    required String destPathOrUri,
    required String manifestJson,
    required List<BackupSourceEntry> entries,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    if (_isAndroid) {
      StreamSubscription<dynamic>? progressSub;
      if (onProgress != null) {
        progressSub = _progressChannel.receiveBroadcastStream().listen(
          (dynamic event) {
            if (event is Map) {
              onProgress(BackupProgress.fromMap(event));
            }
          },
          onError: (_) {},
        );
      }

      try {
        final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
          'exportBackup',
          <String, dynamic>{
            'destUri': destPathOrUri,
            'manifestJson': manifestJson,
            'entries': entries.map((e) => e.toMap()).toList(growable: false),
          },
        );
        if (raw == null) {
          throw const BackupException('Backup export returned no summary.');
        }
        final rawSkipped = raw['skippedFiles'] as List<dynamic>? ?? const [];
        final skipped = rawSkipped
            .whereType<Map<dynamic, dynamic>>()
            .map(BackupSkippedFile.fromMap)
            .toList(growable: false);

        return NativeExportPayload(
          bytesWritten: (raw['bytesWritten'] as num?)?.toInt() ?? 0,
          bundledBookFileCount:
              (raw['bundledBookFileCount'] as num?)?.toInt() ?? 0,
          coverCount: (raw['coverCount'] as num?)?.toInt() ?? 0,
          skippedFiles: skipped,
        );
      } on PlatformException catch (e) {
        throw _mapPlatformException(e, fallback: 'Backup export failed.');
      } finally {
        await progressSub?.cancel();
      }
    }

    final rustEntries = <rust_backup.BackupEntryInput>[];
    final preSkipped = <BackupSkippedFile>[];
    for (final entry in entries) {
      final path = entry.sourcePath;
      if (path == null || path.isEmpty) {
        preSkipped.add(
          BackupSkippedFile(
            bookId: entry.bookId,
            title: entry.displayName,
            archivePath: entry.archivePath,
            reason: 'No readable filesystem path available on this device.',
          ),
        );
        continue;
      }
      rustEntries.add(
        rust_backup.BackupEntryInput(
          archivePath: entry.archivePath,
          bookId: entry.bookId,
          displayName: entry.displayName,
          sourcePath: path,
          isCompressible: entry.isCompressible,
          expectedBytes: BigInt.from(entry.expectedBytes < 0 ? 0 : entry.expectedBytes),
          isCover: entry.isCover,
        ),
      );
    }

    try {
      rust_backup.BackupRustExportSummary? summary;
      final stream = rust_backup.createBackupArchive(
        destPath: destPathOrUri,
        manifestJson: manifestJson,
        entries: rustEntries,
      );
      await for (final event in stream) {
        if (event.exportSummary != null) {
          summary = event.exportSummary;
        }
        onProgress?.call(
          BackupProgress(
            phase: event.phase,
            bytesProcessed: event.bytesProcessed.toInt(),
            totalBytes: event.totalBytes.toInt(),
            itemsProcessed: event.itemsProcessed,
            totalItems: event.totalItems,
            currentItemName: event.currentItemName,
            bytesPerSecond: event.bytesPerSecond,
          ),
        );
      }

      if (summary == null) {
        throw const BackupException('Backup stream ended before finalizing archive.');
      }

      final skipped = <BackupSkippedFile>[
        ...preSkipped,
        ...summary.skippedFiles.map(
          (s) => BackupSkippedFile(
            bookId: s.bookId,
            title: s.title,
            archivePath: s.archivePath,
            reason: s.reason,
          ),
        ),
      ];

      return NativeExportPayload(
        bytesWritten: summary.bytesWritten.toInt(),
        bundledBookFileCount: summary.bundledBookFileCount,
        coverCount: summary.coverCount,
        skippedFiles: skipped,
      );
    } catch (e) {
      if (e is BackupException) rethrow;
      throw _mapRustError(e, fallback: 'Backup export failed.');
    }
  }

  @override
  Future<NativeRestorePayload> restoreBackup({
    required String sourcePathOrUri,
    required BackupRestoreMode mode,
    required String booksDir,
    required String coversDir,
    required Map<String, String> bookTargetNames,
    required Map<String, String> bookEntryIds,
    required Map<String, String> coverEntryIds,
    required List<String> skipBookEntries,
    required int totalExpectedBytes,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    if (_isAndroid) {
      StreamSubscription<dynamic>? progressSub;
      if (onProgress != null) {
        progressSub = _progressChannel.receiveBroadcastStream().listen(
          (dynamic event) {
            if (event is Map) {
              onProgress(BackupProgress.fromMap(event));
            }
          },
          onError: (_) {},
        );
      }

      try {
        final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
          'restoreBackup',
          <String, dynamic>{
            'srcUri': sourcePathOrUri,
            'mode': mode.name,
            'booksDir': booksDir,
            'coversDir': coversDir,
            'bookTargetNames': bookTargetNames,
            'bookEntryIds': bookEntryIds,
            'coverEntryIds': coverEntryIds,
            'skipBookEntries': skipBookEntries,
            'totalExpectedBytes': totalExpectedBytes,
          },
        );
        if (raw == null) {
          throw const BackupException('Restore returned no result.');
        }

        final rawBooks = raw['extractedBooks'] as Map<dynamic, dynamic>? ?? const {};
        final rawSizes =
            raw['extractedBookSizes'] as Map<dynamic, dynamic>? ?? const {};
        final rawCovers =
            raw['extractedCovers'] as Map<dynamic, dynamic>? ?? const {};

        return NativeRestorePayload(
          restoreToken: (raw['restoreToken'] as String?) ?? '',
          extractedBooks: {
            for (final e in rawBooks.entries)
              e.key.toString(): e.value.toString(),
          },
          extractedBookSizes: {
            for (final e in rawSizes.entries)
              e.key.toString(): (e.value as num?)?.toInt() ?? 0,
          },
          extractedCovers: {
            for (final e in rawCovers.entries)
              e.key.toString(): e.value.toString(),
          },
        );
      } on PlatformException catch (e) {
        throw _mapPlatformException(e, fallback: 'Backup restore failed.');
      } finally {
        await progressSub?.cancel();
      }
    }

    try {
      rust_backup.BackupRustRestoreSummary? summary;
      final stream = rust_backup.restoreBackupArchive(
        archivePath: sourcePathOrUri,
        booksDir: booksDir,
        coversDir: coversDir,
        mode: mode.name,
        bookTargetNames: bookTargetNames,
        bookEntryIds: bookEntryIds,
        coverEntryIds: coverEntryIds,
        skipBookEntries: skipBookEntries,
        totalExpectedBytes: BigInt.from(totalExpectedBytes < 0 ? 0 : totalExpectedBytes),
      );
      await for (final event in stream) {
        if (event.restoreSummary != null) {
          summary = event.restoreSummary;
        }
        onProgress?.call(
          BackupProgress(
            phase: event.phase,
            bytesProcessed: event.bytesProcessed.toInt(),
            totalBytes: event.totalBytes.toInt(),
            itemsProcessed: event.itemsProcessed,
            totalItems: event.totalItems,
            currentItemName: event.currentItemName,
            bytesPerSecond: event.bytesPerSecond,
          ),
        );
      }

      if (summary == null) {
        throw const BackupException('Restore stream ended unexpectedly.');
      }

      return NativeRestorePayload(
        restoreToken: summary.restoreToken,
        extractedBooks: Map<String, String>.from(summary.extractedBooks),
        extractedBookSizes: {
          for (final e in summary.extractedBookSizes.entries)
            e.key: e.value.toInt(),
        },
        extractedCovers: Map<String, String>.from(summary.extractedCovers),
      );
    } catch (e) {
      if (e is BackupException) rethrow;
      throw _mapRustError(e, fallback: 'Backup restore failed.');
    }
  }

  @override
  Future<void> commitRestoreCleanup(String restoreToken) async {
    if (restoreToken.isEmpty) return;
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<bool>(
          'commitRestoreCleanup',
          <String, dynamic>{'restoreToken': restoreToken},
        );
      } catch (e) {
        debugPrint('commitRestoreCleanup failed: $e');
      }
      return;
    }

    try {
      await rust_backup.commitBackupRestoreCleanup(restoreToken: restoreToken);
    } catch (e) {
      debugPrint('commitBackupRestoreCleanup failed: $e');
    }
  }

  @override
  Future<void> rollbackRestore(String restoreToken) async {
    if (restoreToken.isEmpty) return;
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<bool>(
          'rollbackRestore',
          <String, dynamic>{'restoreToken': restoreToken},
        );
      } catch (e) {
        debugPrint('rollbackRestore failed: $e');
      }
      return;
    }

    try {
      await rust_backup.rollbackBackupRestore(restoreToken: restoreToken);
    } catch (e) {
      debugPrint('rollbackBackupRestore failed: $e');
    }
  }

  @override
  Future<void> cancelActiveOperation() async {
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<bool>('cancelActiveOperation');
      } catch (_) {}
      return;
    }
    try {
      await rust_backup.cancelBackupOperation();
    } catch (_) {}
  }

  @override
  Future<int?> getAvailableStorageBytes() async {
    if (_isAndroid) {
      try {
        final bytes =
            await _channel.invokeMethod<num>('getAvailableStorageBytes');
        return bytes?.toInt();
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  Future<String> getInternalBooksDirectoryPath() async {
    if (_isAndroid) {
      final path =
          await _channel.invokeMethod<String>('getInternalBooksDirectoryPath');
      if (path != null && path.isNotEmpty) return path;
    }
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}${Platform.pathSeparator}books');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  @override
  Future<String> getCoversDirectoryPath() async {
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}${Platform.pathSeparator}covers');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  @override
  Future<int> cleanupInterruptedRestoreArtifacts() async {
    if (_isAndroid) {
      try {
        String? coversDir;
        try {
          coversDir = await getCoversDirectoryPath();
        } catch (_) {}
        final cleaned = await _channel.invokeMethod<int>(
          'cleanupInterruptedRestore',
          <String, dynamic>{'coversDir': coversDir},
        );
        return cleaned ?? 0;
      } catch (e) {
        debugPrint('cleanupInterruptedRestoreArtifacts (Android) failed: $e');
        return 0;
      }
    }

    // Pure dart:io cleanup on desktop so startup recovery works safely before RustLib.init().
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final booksDir = Directory('${appDir.path}${Platform.pathSeparator}books');
      final coversDir =
          Directory('${appDir.path}${Platform.pathSeparator}covers');
      var cleaned = 0;
      cleaned += await _cleanupTmpFilesInDir(booksDir);
      cleaned += await _cleanupTmpFilesInDir(coversDir);
      cleaned += await _recoverOrPruneOldDirs(appDir, booksDir, 'books_old_');
      cleaned += await _recoverOrPruneOldDirs(appDir, coversDir, 'covers_old_');
      return cleaned;
    } catch (e) {
      debugPrint('cleanupInterruptedRestoreArtifacts (Desktop) failed: $e');
      return 0;
    }
  }

  Future<int> _cleanupTmpFilesInDir(Directory dir) async {
    if (!await dir.exists()) return 0;
    var count = 0;
    await for (final entity in dir.list(recursive: false, followLinks: false)) {
      if (entity is File && entity.path.endsWith('.restore_tmp')) {
        try {
          await entity.delete();
          count++;
        } catch (_) {}
      }
    }
    return count;
  }

  Future<int> _recoverOrPruneOldDirs(
    Directory parent,
    Directory targetDir,
    String prefix,
  ) async {
    if (!await parent.exists()) return 0;
    final oldDirs = <Directory>[];
    await for (final entity in parent.list(recursive: false, followLinks: false)) {
      if (entity is Directory) {
        final name = extractFileNameFromPath(entity.path);
        if (name.startsWith(prefix)) {
          oldDirs.add(entity);
        }
      }
    }
    if (oldDirs.isEmpty) return 0;

    oldDirs.sort(
      (a, b) => extractFileNameFromPath(b.path)
          .compareTo(extractFileNameFromPath(a.path)),
    );

    var actions = 0;
    final targetEmpty = !await targetDir.exists() ||
        await targetDir.list(recursive: false).isEmpty;
    var startIndex = 0;
    if (targetEmpty) {
      try {
        if (await targetDir.exists()) {
          await targetDir.delete();
        }
        await oldDirs.first.rename(targetDir.path);
        actions++;
        startIndex = 1;
      } catch (_) {}
    }

    for (var i = startIndex; i < oldDirs.length; i++) {
      try {
        await oldDirs[i].delete(recursive: true);
        actions++;
      } catch (_) {}
    }
    return actions;
  }

  BackupException _mapPlatformException(
    PlatformException e, {
    required String fallback,
  }) {
    if (e.code == 'CANCELLED') {
      return BackupCancelledException(e.message ?? 'Operation cancelled.');
    }
    return BackupException(
      e.message?.isNotEmpty == true ? e.message! : fallback,
      code: e.code,
      originalError: e,
    );
  }

  BackupException _mapRustError(
    Object error, {
    required String fallback,
  }) {
    final msg = error.toString();
    if (msg.contains('CANCELLED')) {
      return const BackupCancelledException('Operation cancelled.');
    }
    return BackupException(
      msg.isNotEmpty ? msg : fallback,
      originalError: error,
    );
  }
}
