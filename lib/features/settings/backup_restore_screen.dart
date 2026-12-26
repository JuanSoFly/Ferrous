import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/errors/exceptions.dart';
import 'package:ferrous/core/models/backup_models.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/data/repositories/library_location_repository.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/services/backup_service.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/features/settings/theme_controller.dart';

/// Offline single-file `.ferrous` Backup & Restore screen.
///
/// Mirrors [SettingsScreen] and [BubbleSettingsScreen] visual grammar across
/// all 8 [AppTheme] palettes including monochrome [AppTheme.eInk].
class BackupRestoreScreen extends StatefulWidget {
  /// Optional injected [BackupService] for widget tests.
  final BackupService? backupService;

  const BackupRestoreScreen({
    super.key,
    this.backupService,
  });

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  BackupService? _resolvedService;
  bool _includeBookFiles = true;
  bool _isBusy = false;

  BackupService _getService(BuildContext context) {
    final injected = widget.backupService;
    if (injected != null) return injected;
    return _resolvedService ??= BackupService(
      bookRepository: context.read<BookRepository>(),
      annotationRepository: context.read<AnnotationRepository>(),
      collectionRepository: context.read<CollectionRepository>(),
      readerThemeRepository: context.read<ReaderThemeRepository>(),
      themeController: context.read<ThemeController>(),
      dimensionController: context.read<DimensionController>(),
      bubbleSettingsController: context.read<BubbleSettingsController>(),
      bubbleSessionController: _tryRead<BubbleSessionController>(context),
      annotationReminderController:
          _tryRead<AnnotationReminderController>(context),
      libraryLocationRepository: _tryRead<LibraryLocationRepository>(context),
      ttsCoordinator: _tryRead<TtsCoordinator>(context),
    );
  }

  T? _tryRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } catch (_) {
      return null;
    }
  }

  T? _tryWatch<T>(BuildContext context) {
    try {
      return context.watch<T>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _handleCreateBackup() async {
    if (_isBusy) return;
    HapticFeedback.lightImpact();

    final service = _getService(context);
    final isEInk = _tryRead<AppTheme?>(context) == AppTheme.eInk;

    setState(() => _isBusy = true);

    final progressNotifier = ValueNotifier<BackupProgress>(
      const BackupProgress(
        phase: 'preparing',
        bytesProcessed: 0,
        totalBytes: 0,
        itemsProcessed: 0,
        totalItems: 0,
        currentItemName: 'Preparing backup...',
      ),
    );
    final cancellingNotifier = ValueNotifier<bool>(false);
    var progressDialogOpen = false;

    void ensureProgressDialogOpen() {
      if (progressDialogOpen || !mounted) return;
      progressDialogOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _BackupProgressDialog(
          title: 'Creating Backup',
          isEInk: isEInk,
          progressNotifier: progressNotifier,
          cancellingNotifier: cancellingNotifier,
          onCancel: () {
            if (cancellingNotifier.value) return;
            cancellingNotifier.value = true;
            service.cancel();
          },
        ),
      ).whenComplete(() {
        progressDialogOpen = false;
      });
    }

    void closeProgressDialogIfOpen() {
      if (progressDialogOpen && mounted) {
        progressDialogOpen = false;
        Navigator.of(context, rootNavigator: false).pop();
      }
    }

    try {
      final result = await service.createBackup(
        includeBooks: _includeBookFiles,
        onProgress: (progress) {
          progressNotifier.value = progress;
          ensureProgressDialogOpen();
        },
      );

      closeProgressDialogIfOpen();
      if (!mounted) return;
      if (result == null) return;

      await _showExportSummaryDialog(result, isEInk: isEInk);
    } on BackupCancelledException {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar('Backup cancelled. No partial file was kept.');
    } on BackupException catch (e) {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar(e.message);
    } catch (e) {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar('Backup failed: $e');
    } finally {
      progressNotifier.dispose();
      cancellingNotifier.dispose();
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _handleChooseBackupFile() async {
    if (_isBusy) return;
    HapticFeedback.lightImpact();

    final service = _getService(context);
    final isEInk = _tryRead<AppTheme?>(context) == AppTheme.eInk;

    setState(() => _isBusy = true);
    BackupInspectResult? inspected;
    try {
      inspected = await service.pickAndInspectBackup();
    } on BackupException catch (e) {
      if (mounted) {
        _showSnackBar(e.message);
      }
    } catch (e) {
      if (mounted) {
        _showSnackBar('Could not read backup file: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }

    if (!mounted || inspected == null) return;

    final estimate = service.estimateBackupSize();
    final confirmation = await showModalBottomSheet<_RestoreConfirmChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => _RestorePreviewSheet(
        inspected: inspected!,
        existingBookCount: estimate.bookCount,
        isEInk: isEInk,
      ),
    );

    if (!mounted || confirmation == null) return;
    await _executeRestore(
      inspected,
      mode: confirmation.mode,
      restoreSettings: confirmation.restoreSettings,
    );
  }

  Future<void> _executeRestore(
    BackupInspectResult inspected, {
    required BackupRestoreMode mode,
    required bool restoreSettings,
  }) async {
    if (_isBusy) return;
    final service = _getService(context);
    final isEInk = _tryRead<AppTheme?>(context) == AppTheme.eInk;

    setState(() => _isBusy = true);

    final progressNotifier = ValueNotifier<BackupProgress>(
      BackupProgress(
        phase: 'extracting',
        bytesProcessed: 0,
        totalBytes: inspected.requiredUnpackedBytes,
        itemsProcessed: 0,
        totalItems: inspected.manifest.books.length,
        currentItemName: 'Preparing restore...',
      ),
    );
    final cancellingNotifier = ValueNotifier<bool>(false);
    var progressDialogOpen = true;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _BackupProgressDialog(
        title: 'Restoring Backup',
        isEInk: isEInk,
        progressNotifier: progressNotifier,
        cancellingNotifier: cancellingNotifier,
        onCancel: () {
          if (cancellingNotifier.value) return;
          cancellingNotifier.value = true;
          service.cancel();
        },
      ),
    ).whenComplete(() {
      progressDialogOpen = false;
    });

    void closeProgressDialogIfOpen() {
      if (progressDialogOpen && mounted) {
        progressDialogOpen = false;
        Navigator.of(context, rootNavigator: false).pop();
      }
    }

    try {
      final result = await service.restoreBackup(
        inspected,
        mode: mode,
        restoreSettings: restoreSettings,
        onProgress: (progress) {
          progressNotifier.value = progress;
        },
      );

      closeProgressDialogIfOpen();
      if (!mounted) return;
      final postRestoreEInk = _tryRead<AppTheme?>(context) == AppTheme.eInk;
      await _showRestoreSummaryDialog(result, isEInk: postRestoreEInk);
    } on BackupCancelledException {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar('Restore cancelled. Your previous library is intact.');
    } on BackupException catch (e) {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar(e.message);
    } catch (e) {
      closeProgressDialogIfOpen();
      if (!mounted) return;
      _showSnackBar('Restore failed: $e');
    } finally {
      progressNotifier.dispose();
      cancellingNotifier.dispose();
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _showExportSummaryDialog(
    BackupExportResult result, {
    required bool isEInk,
  }) async {
    final theme = Theme.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.lg),
            side: isEInk
                ? const BorderSide(color: EInkTokens.carbonInk, width: 1.5)
                : BorderSide.none,
          ),
          title: Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              const Expanded(child: Text('Backup Created')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.destinationLabel,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                _SummaryRow(
                  label: 'Archive size',
                  value: AppCacheService.formatBytes(result.bytesWritten),
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Books in catalog',
                  value: '${result.bookCount}',
                  isEInk: isEInk,
                ),
                if (result.includesBookFiles)
                  _SummaryRow(
                    label: 'Book files bundled',
                    value: '${result.bundledBookFileCount}',
                    isEInk: isEInk,
                  ),
                _SummaryRow(
                  label: 'Covers bundled',
                  value: '${result.coverCount}',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Highlights & notes',
                  value: '${result.annotationCount}',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Collections',
                  value: '${result.collectionCount}',
                  isEInk: isEInk,
                ),
                if (result.skippedFiles.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _NoticeBox(
                    isEInk: isEInk,
                    icon: Icons.warning_amber_rounded,
                    title:
                        '${result.skippedFiles.length} ${result.skippedFiles.length == 1 ? 'file was' : 'files were'} skipped',
                    body: result.skippedFiles
                        .take(5)
                        .map((f) => '• ${f.title}: ${f.reason}')
                        .join('\n'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showRestoreSummaryDialog(
    BackupRestoreResult result, {
    required bool isEInk,
  }) async {
    final theme = Theme.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.lg),
            side: isEInk
                ? const BorderSide(color: EInkTokens.carbonInk, width: 1.5)
                : BorderSide.none,
          ),
          title: Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              const Expanded(child: Text('Restore Complete')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SummaryRow(
                  label: 'Books restored',
                  value: '${result.booksRestored}',
                  isEInk: isEInk,
                ),
                if (result.booksUpdated > 0)
                  _SummaryRow(
                    label: 'Existing books updated',
                    value: '${result.booksUpdated}',
                    isEInk: isEInk,
                  ),
                if (result.unmatchedProgressOnlyBooks > 0)
                  _SummaryRow(
                    label: 'Unmatched progress entries',
                    value: '${result.unmatchedProgressOnlyBooks}',
                    isEInk: isEInk,
                  ),
                _SummaryRow(
                  label: 'Highlights & notes',
                  value: '${result.annotationsRestored}',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Collections',
                  value: '${result.collectionsRestored}',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Settings & appearance',
                  value: result.settingsRestored ? 'Applied' : 'Unchanged',
                  isEInk: isEInk,
                ),
                if (result.needsBubbleOverlayPermission) ...[
                  const SizedBox(height: 12),
                  _NoticeBox(
                    isEInk: isEInk,
                    icon: Icons.layers_outlined,
                    title: 'Overlay permission needed',
                    body:
                        'Your bubble preferences were restored, but Floating Reading Bubbles stays off until you grant "Display over other apps" in Settings → Floating Reading Bubbles.',
                  ),
                ],
                if (result.needsNotificationPermission) ...[
                  const SizedBox(height: 12),
                  _NoticeBox(
                    isEInk: isEInk,
                    icon: Icons.notifications_outlined,
                    title: 'Notification permission needed',
                    body:
                        'Your reminder schedule was restored, but Daily Annotation Reminder stays off until you allow notifications in Settings → Daily Annotation Reminder.',
                  ),
                ],
                if (result.skippedFiles.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _NoticeBox(
                    isEInk: isEInk,
                    icon: Icons.info_outline,
                    title:
                        '${result.skippedFiles.length} ${result.skippedFiles.length == 1 ? 'book' : 'books'} omitted',
                    body: result.skippedFiles
                        .take(5)
                        .map((f) => '• ${f.title}: ${f.reason}')
                        .join('\n'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentTheme = _tryWatch<AppTheme?>(context);
    final isEInk = currentTheme == AppTheme.eInk;

    // Watch live repositories when mounted in the full app tree so snapshot
    // counts update immediately after restore.
    _tryWatch<BookRepository>(context);
    _tryWatch<AnnotationRepository>(context);
    _tryWatch<CollectionRepository>(context);

    final estimate = _getService(context).estimateBackupSize();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Backup & Restore'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              children: [
                _buildLibrarySnapshotCard(theme, estimate, isEInk: isEInk),
                const SizedBox(height: 24),
                _buildSectionHeader(theme, 'Create Backup', isEInk: isEInk),
                const SizedBox(height: 8),
                _buildInsetGroup(
                  theme: theme,
                  isEInk: isEInk,
                  children: [
                    ListTile(
                      minTileHeight: 64,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      leading: _buildLeadingIcon(
                        theme,
                        Icons.library_books_outlined,
                        isEInk: isEInk,
                      ),
                      title: Text(
                        'Include book files',
                        style: TextStyle(
                          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
                          fontSize: 15,
                          color: isEInk ? EInkTokens.carbonInk : null,
                        ),
                      ),
                      subtitle: Text(
                        _includeBookFiles
                            ? 'Full backup • Est. ${AppCacheService.formatBytes(estimate.estimatedFullBytes)} (bundles linked books too)'
                            : 'Progress, highlights & settings only (< 1 MB)',
                        style: TextStyle(
                          fontSize: 12,
                          color: isEInk
                              ? EInkTokens.secondaryInk
                              : theme.colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.78),
                        ),
                      ),
                      trailing: Switch(
                        value: _includeBookFiles,
                        onChanged: _isBusy
                            ? null
                            : (val) {
                                HapticFeedback.lightImpact();
                                setState(() => _includeBookFiles = val);
                              },
                      ),
                      onTap: _isBusy
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              setState(
                                () => _includeBookFiles = !_includeBookFiles,
                              );
                            },
                    ),
                    _buildDivider(theme, isEInk: isEInk),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: _buildPrimaryActionButton(
                          theme: theme,
                          isEInk: isEInk,
                          icon: Icons.backup_outlined,
                          label: 'Create Backup',
                          onPressed: _isBusy ? null : _handleCreateBackup,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                _buildSectionHeader(theme, 'Restore from Backup', isEInk: isEInk),
                const SizedBox(height: 8),
                _buildInsetGroup(
                  theme: theme,
                  isEInk: isEInk,
                  children: [
                    ListTile(
                      minTileHeight: 64,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      leading: _buildLeadingIcon(
                        theme,
                        Icons.restore_outlined,
                        isEInk: isEInk,
                      ),
                      title: Text(
                        'Transfer or recover a .ferrous backup',
                        style: TextStyle(
                          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
                          fontSize: 15,
                          color: isEInk ? EInkTokens.carbonInk : null,
                        ),
                      ),
                      subtitle: Text(
                        'Previews contents instantly and streams books straight into Ferrous with zero extra temp copies.',
                        style: TextStyle(
                          fontSize: 12,
                          color: isEInk
                              ? EInkTokens.secondaryInk
                              : theme.colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.78),
                        ),
                      ),
                    ),
                    _buildDivider(theme, isEInk: isEInk),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: _buildSecondaryActionButton(
                          theme: theme,
                          isEInk: isEInk,
                          icon: Icons.folder_open_outlined,
                          label: 'Choose Backup File (.ferrous)',
                          onPressed: _isBusy ? null : _handleChooseBackupFile,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLibrarySnapshotCard(
    ThemeData theme,
    BackupEstimate estimate, {
    required bool isEInk,
  }) {
    final countsText =
        '${_plural(estimate.bookCount, 'book')} • ${_plural(estimate.annotationCount, 'highlight')} • ${_plural(estimate.collectionCount, 'collection')}';
    final estSize = AppCacheService.formatBytes(estimate.estimatedFullBytes);

    if (isEInk) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: EInkTokens.paperSecondary,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 20,
                  color: EInkTokens.carbonInk,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Current Library Snapshot',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: EInkTokens.carbonInk,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              countsText,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: EInkTokens.carbonInk,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Estimated full backup size: $estSize',
              style: const TextStyle(
                fontSize: 12.5,
                color: EInkTokens.secondaryInk,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.22),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.inventory_2_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Current Library Snapshot',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            countsText,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Estimated full backup size: $estSize',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(
    ThemeData theme,
    String title, {
    required bool isEInk,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 12, bottom: 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
          color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
          letterSpacing: 1.1,
        ),
      ),
    );
  }

  Widget _buildInsetGroup({
    required ThemeData theme,
    required List<Widget> children,
    required bool isEInk,
  }) {
    if (isEInk) {
      return Material(
        color: EInkTokens.paperSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(2),
          side: const BorderSide(color: EInkTokens.carbonInk, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: children),
      );
    }

    final borderColor = theme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: borderColor, width: 1),
      ),
      child: Column(children: children),
    );
  }

  Widget _buildDivider(ThemeData theme, {required bool isEInk}) {
    if (isEInk) {
      return const Divider(
        height: 1,
        thickness: 1,
        color: EInkTokens.hairlineInk,
      );
    }

    return Divider(
      height: 1,
      thickness: 0.5,
      color: theme.brightness == Brightness.dark
          ? Colors.white.withValues(alpha: 0.06)
          : Colors.black.withValues(alpha: 0.04),
    );
  }

  Widget _buildLeadingIcon(
    ThemeData theme,
    IconData icon, {
    required bool isEInk,
  }) {
    if (isEInk) {
      return Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: EInkTokens.paperSurface,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1),
        ),
        child: Icon(icon, color: EInkTokens.carbonInk, size: 20),
      );
    }

    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Icon(icon, color: theme.colorScheme.primary, size: 20),
    );
  }

  Widget _buildPrimaryActionButton({
    required ThemeData theme,
    required bool isEInk,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    if (isEInk) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: EInkTokens.paperSurface),
        label: Text(
          label,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: EInkTokens.paperSurface,
          ),
        ),
        style: OutlinedButton.styleFrom(
          backgroundColor: EInkTokens.carbonInk,
          side: const BorderSide(color: EInkTokens.carbonInk, width: 1.5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
      );
    }

    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
        ),
      ),
    );
  }

  Widget _buildSecondaryActionButton({
    required ThemeData theme,
    required bool isEInk,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    if (isEInk) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: EInkTokens.carbonInk),
        label: Text(
          label,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: EInkTokens.carbonInk,
          ),
        ),
        style: OutlinedButton.styleFrom(
          backgroundColor: EInkTokens.paperSurface,
          side: const BorderSide(color: EInkTokens.carbonInk, width: 1.5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
      );
    }

    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
        ),
      ),
    );
  }
}

class _RestoreConfirmChoice {
  final BackupRestoreMode mode;
  final bool restoreSettings;

  const _RestoreConfirmChoice({
    required this.mode,
    required this.restoreSettings,
  });
}

class _RestorePreviewSheet extends StatefulWidget {
  final BackupInspectResult inspected;
  final int existingBookCount;
  final bool isEInk;

  const _RestorePreviewSheet({
    required this.inspected,
    required this.existingBookCount,
    required this.isEInk,
  });

  @override
  State<_RestorePreviewSheet> createState() => _RestorePreviewSheetState();
}

class _RestorePreviewSheetState extends State<_RestorePreviewSheet> {
  late BackupRestoreMode _mode;
  bool _restoreSettings = true;

  bool get _isExistingLibraryEmpty => widget.existingBookCount == 0;

  @override
  void initState() {
    super.initState();
    if (_isExistingLibraryEmpty && widget.inspected.manifest.includesBookFiles) {
      _mode = BackupRestoreMode.replace;
    } else {
      _mode = BackupRestoreMode.merge;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEInk = widget.isEInk;
    final manifest = widget.inspected.manifest;
    final lowStorage = widget.inspected.hasInsufficientStorage;
    final createdLocal = manifest.createdAt.toLocal();
    final dateLabel =
        '${createdLocal.year}-${createdLocal.month.toString().padLeft(2, '0')}-${createdLocal.day.toString().padLeft(2, '0')} '
        '${createdLocal.hour.toString().padLeft(2, '0')}:${createdLocal.minute.toString().padLeft(2, '0')}';

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Backup Preview',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: isEInk ? EInkTokens.carbonInk : null,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            widget.inspected.displayName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: isEInk
                  ? EInkTokens.secondaryInk
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isEInk
                  ? EInkTokens.paperSecondary
                  : theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.md),
              border: Border.all(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Column(
              children: [
                _SummaryRow(label: 'Created', value: dateLabel, isEInk: isEInk),
                _SummaryRow(
                  label: 'Ferrous version',
                  value: manifest.appVersion,
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Contents',
                  value:
                      '${_plural(manifest.books.length, 'book')}, ${_plural(manifest.annotations.length, 'highlight')}, ${_plural(manifest.collections.length, 'collection')}',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Backup type',
                  value: manifest.includesBookFiles
                      ? 'Full backup (books + settings)'
                      : 'Progress, notes & settings only',
                  isEInk: isEInk,
                ),
                _SummaryRow(
                  label: 'Unpacked size',
                  value: AppCacheService.formatBytes(
                    widget.inspected.requiredUnpackedBytes,
                  ),
                  isEInk: isEInk,
                ),
                if (widget.inspected.availableStorageBytes != null)
                  _SummaryRow(
                    label: 'Free device space',
                    value: AppCacheService.formatBytes(
                      widget.inspected.availableStorageBytes!,
                    ),
                    isEInk: isEInk,
                  ),
              ],
            ),
          ),
          if (lowStorage) ...[
            const SizedBox(height: 14),
            _NoticeBox(
              isEInk: isEInk,
              isError: true,
              icon: Icons.error_outline,
              title: 'Insufficient storage space',
              body:
                  'This backup needs ${AppCacheService.formatBytes(widget.inspected.requiredUnpackedBytes + kBackupMinStorageHeadroomBytes)} (including 50 MB headroom), '
                  'but only ${AppCacheService.formatBytes(widget.inspected.availableStorageBytes ?? 0)} is free. Free up space before restoring.',
            ),
          ],
          if (!_isExistingLibraryEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'RESTORE MODE',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            _ModeOptionCard(
              title: 'Merge with current library',
              subtitle:
                  'Keep existing books, add missing books, and merge newer reading progress, highlights & collections.',
              selected: _mode == BackupRestoreMode.merge,
              enabled: true,
              isEInk: isEInk,
              onTap: () => setState(() => _mode = BackupRestoreMode.merge),
            ),
            const SizedBox(height: 8),
            _ModeOptionCard(
              title: 'Replace current library',
              subtitle: manifest.includesBookFiles
                  ? 'Replaces all current books, highlights, and collections on this device with this backup.'
                  : 'Unavailable for progress-only backups (no book files bundled).',
              selected: _mode == BackupRestoreMode.replace,
              enabled: manifest.includesBookFiles,
              isEInk: isEInk,
              onTap: manifest.includesBookFiles
                  ? () => setState(() => _mode = BackupRestoreMode.replace)
                  : null,
            ),
          ],
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Restore custom settings & theme',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 14.5,
                color: isEInk ? EInkTokens.carbonInk : null,
              ),
            ),
            subtitle: Text(
              'App theme, dimension, sort/view mode, reader typography, and TTS speed.',
              style: TextStyle(
                fontSize: 12,
                color: isEInk
                    ? EInkTokens.secondaryInk
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
            value: _restoreSettings,
            onChanged: (v) => setState(() => _restoreSettings = v),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        isEInk ? 2 : AppRadius.control,
                      ),
                    ),
                    side: isEInk
                        ? const BorderSide(
                            color: EInkTokens.carbonInk,
                            width: 1.5,
                          )
                        : null,
                  ),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton(
                  onPressed: lowStorage
                      ? null
                      : () {
                          Navigator.of(context).pop(
                            _RestoreConfirmChoice(
                              mode: _mode,
                              restoreSettings: _restoreSettings,
                            ),
                          );
                        },
                  style: FilledButton.styleFrom(
                    backgroundColor: isEInk ? EInkTokens.carbonInk : null,
                    foregroundColor: isEInk ? EInkTokens.paperSurface : null,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        isEInk ? 2 : AppRadius.control,
                      ),
                    ),
                  ),
                  child: Text(
                    _isExistingLibraryEmpty
                        ? 'Restore Everything'
                        : 'Restore Backup',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModeOptionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final bool isEInk;
  final VoidCallback? onTap;

  const _ModeOptionCard({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.isEInk,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderColor = isEInk
        ? (selected ? EInkTokens.carbonInk : EInkTokens.hairlineInk)
        : (selected
            ? theme.colorScheme.primary
            : theme.colorScheme.outlineVariant.withValues(alpha: 0.6));

    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        button: enabled,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.md),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isEInk
                  ? (selected ? EInkTokens.paperSecondary : EInkTokens.paperSurface)
                  : (selected
                      ? theme.colorScheme.primary.withValues(alpha: 0.08)
                      : Colors.transparent),
              borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.md),
              border: Border.all(
                color: borderColor,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 20,
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : (selected
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: isEInk ? EInkTokens.carbonInk : null,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: isEInk
                              ? EInkTokens.secondaryInk
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BackupProgressDialog extends StatelessWidget {
  final String title;
  final bool isEInk;
  final ValueNotifier<BackupProgress> progressNotifier;
  final ValueNotifier<bool> cancellingNotifier;
  final VoidCallback onCancel;

  const _BackupProgressDialog({
    required this.title,
    required this.isEInk,
    required this.progressNotifier,
    required this.cancellingNotifier,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.lg),
          side: isEInk
              ? const BorderSide(color: EInkTokens.carbonInk, width: 1.5)
              : BorderSide.none,
        ),
        title: Text(title),
        content: ValueListenableBuilder<BackupProgress>(
          valueListenable: progressNotifier,
          builder: (context, progress, _) {
            final fraction = progress.fraction;
            final speedText = progress.bytesPerSecond >= 1024
                ? '${AppCacheService.formatBytes(progress.bytesPerSecond.round())}/s'
                : null;
            final bytesText = progress.totalBytes > 0
                ? '${AppCacheService.formatBytes(progress.bytesProcessed)} / ${AppCacheService.formatBytes(progress.totalBytes)}'
                : null;

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: fraction,
                  minHeight: 6,
                  color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
                  backgroundColor: isEInk
                      ? EInkTokens.hairlineInk
                      : theme.colorScheme.surfaceContainerHighest,
                ),
                const SizedBox(height: 12),
                if (progress.currentItemName.isNotEmpty)
                  Text(
                    progress.currentItemName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isEInk ? EInkTokens.carbonInk : null,
                    ),
                  ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        bytesText ??
                            (progress.totalItems > 0
                                ? '${progress.itemsProcessed} / ${progress.totalItems} items'
                                : 'Working...'),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isEInk
                              ? EInkTokens.secondaryInk
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (speedText != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        speedText,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : theme.colorScheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            );
          },
        ),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: cancellingNotifier,
            builder: (context, cancelling, _) {
              return TextButton(
                onPressed: cancelling ? null : onCancel,
                child: Text(cancelling ? 'Cancelling...' : 'Cancel'),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isEInk;

  const _SummaryRow({
    required this.label,
    required this.value,
    required this.isEInk,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: isEInk
                    ? EInkTokens.secondaryInk
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: isEInk ? EInkTokens.carbonInk : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeBox extends StatelessWidget {
  final bool isEInk;
  final bool isError;
  final IconData icon;
  final String title;
  final String body;

  const _NoticeBox({
    required this.isEInk,
    this.isError = false,
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accentColor = isEInk
        ? EInkTokens.carbonInk
        : (isError ? theme.colorScheme.error : theme.colorScheme.tertiary);
    final bgColor = isEInk
        ? EInkTokens.paperSecondary
        : (isError
            ? theme.colorScheme.errorContainer.withValues(alpha: 0.45)
            : theme.colorScheme.tertiaryContainer.withValues(alpha: 0.35));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.md),
        border: Border.all(
          color: isEInk
              ? EInkTokens.carbonInk
              : accentColor.withValues(alpha: 0.45),
          width: isEInk ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: isEInk ? EInkTokens.carbonInk : accentColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: isEInk
                  ? EInkTokens.carbonInk
                  : theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

String _plural(int count, String singular) {
  return '$count ${count == 1 ? singular : '${singular}s'}';
}
