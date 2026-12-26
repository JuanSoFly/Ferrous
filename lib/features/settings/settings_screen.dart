import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/core/services/update_service.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/core/widgets/update_dialog.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/settings/annotation_reminder_settings_screen.dart';
import 'package:ferrous/features/settings/appearance_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/backup_restore_screen.dart';
import 'package:ferrous/features/settings/bubble_settings_screen.dart';
import 'package:ferrous/features/settings/library_locations/library_locations_screen.dart';
import 'package:ferrous/features/settings/widgets/diagnostic_log_sheet.dart';
import 'package:ferrous/features/settings/widgets/feedback_options_sheet.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final Future<PackageInfo> _packageInfoFuture;
  bool _isCheckingForUpdates = false;
  int _cacheSizeBytes = 0;
  bool _isClearingCache = false;

  @override
  void initState() {
    super.initState();
    _packageInfoFuture = PackageInfo.fromPlatform();
    _loadCacheSize();
  }

  Future<void> _loadCacheSize() async {
    try {
      final size = await AppCacheService.calculateCacheSizeBytes();
      if (mounted) {
        setState(() {
          _cacheSizeBytes = size;
        });
      }
    } catch (_) {}
  }

  Future<void> _handleClearCache() async {
    if (_isClearingCache) return;
    setState(() {
      _isClearingCache = true;
    });

    try {
      final freedBytes = await AppCacheService.clearAllCaches();
      await _loadCacheSize();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            freedBytes > 0
                ? 'Cache cleared (${AppCacheService.formatBytes(freedBytes)} freed). Books and progress are untouched.'
                : 'Cache is already clean.',
          ),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Failed to clear cache. Please try again.'),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isClearingCache = false;
        });
      }
    }
  }

  Future<void> _handleCheckForUpdates() async {
    if (_isCheckingForUpdates) return;

    setState(() {
      _isCheckingForUpdates = true;
    });

    try {
      final updateInfo = await UpdateService.checkForUpdate();
      if (!mounted) return;

      if (updateInfo == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Unable to check for updates. Please try again later.',
            ),
            behavior: SnackBarBehavior.floating,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
      } else if (updateInfo.isUpdateAvailable) {
        showUpdateDialog(context, updateInfo);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('Ferrous is up to date (v${updateInfo.currentVersion})'),
            behavior: SnackBarBehavior.floating,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('An error occurred while checking for updates.'),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isCheckingForUpdates = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    BubbleSettingsController? bubbleSettings;
    try {
      bubbleSettings = context.watch<BubbleSettingsController>();
    } catch (_) {}
    final bubblesEnabled = bubbleSettings?.bubbleModeEnabled ?? false;

    AnnotationReminderController? annotationReminder;
    try {
      annotationReminder = context.watch<AnnotationReminderController>();
    } catch (_) {}

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: AmbianceViewportBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            children: [
              const AmbianceSectionHeader(
                title: 'Aesthetics & Layout',
                padding: EdgeInsets.only(left: 4, bottom: 8),
              ),
              AmbianceInsetGroup(
                children: [
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.palette_outlined,
                    title: 'Appearance & Dimensions',
                    subtitle:
                        'Customize layouts, themes, dynamic dock, and typography',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const AppearanceScreen(),
                        ),
                      );
                    },
                    showChevron: true,
                  ),
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.folder_open_outlined,
                    title: 'Library Locations',
                    subtitle: 'Configure book scan directories',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const LibraryLocationsScreen(),
                        ),
                      );
                    },
                    showChevron: true,
                  ),
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.picture_in_picture_alt_outlined,
                    title: 'Floating Reading Bubbles',
                    subtitle: bubblesEnabled
                        ? 'Enabled • Read in floating bubbles over other apps'
                        : 'Off • Optional floating multi-book reading bubbles',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const BubbleSettingsScreen(),
                        ),
                      );
                    },
                    showChevron: true,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const AmbianceSectionHeader(
                title: 'Notifications & Reminders',
                padding: EdgeInsets.only(left: 4, bottom: 8),
              ),
              AmbianceInsetGroup(
                children: [
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.notifications_active_outlined,
                    title: 'Daily Annotation Reminder',
                    subtitle: _buildAnnotationReminderSubtitle(
                      context,
                      annotationReminder,
                    ),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              const AnnotationReminderSettingsScreen(),
                        ),
                      );
                    },
                    showChevron: true,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const AmbianceSectionHeader(
                title: 'Storage & Backup',
                padding: EdgeInsets.only(left: 4, bottom: 8),
              ),
              AmbianceInsetGroup(
                children: [
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.backup_outlined,
                    title: 'Backup & Restore',
                    subtitle:
                        'Export or restore books, progress, notes & settings',
                    showChevron: true,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const BackupRestoreScreen(),
                        ),
                      );
                    },
                  ),
                  _buildSettingsTile(
                    context: context,
                    theme: theme,
                    ambiance: ambiance,
                    icon: Icons.cleaning_services_outlined,
                    title: 'Clear Cache',
                    subtitle:
                        'Temporary Cache • ${AppCacheService.formatBytes(_cacheSizeBytes)}',
                    trailing: _isClearingCache
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: isEInk
                                  ? EInkTokens.carbonInk
                                  : theme.colorScheme.primary,
                            ),
                          )
                        : null,
                    showChevron: !_isClearingCache,
                    onTap: _isClearingCache ? null : _handleClearCache,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const AmbianceSectionHeader(
                title: 'Application Info',
                padding: EdgeInsets.only(left: 4, bottom: 8),
              ),
              FutureBuilder<PackageInfo>(
                future: _packageInfoFuture,
                builder: (context, snapshot) {
                  final version = snapshot.data?.version ?? '1.1.0';
                  return AmbianceInsetGroup(
                    children: [
                      _buildSettingsTile(
                        context: context,
                        theme: theme,
                        ambiance: ambiance,
                        icon: Icons.info_outline,
                        title: 'About Ferrous',
                        subtitle: 'Version $version',
                        showChevron: false,
                      ),
                      _buildSettingsTile(
                        context: context,
                        theme: theme,
                        ambiance: ambiance,
                        icon: Icons.system_update_outlined,
                        title: 'Check for Updates',
                        subtitle: _isCheckingForUpdates
                            ? 'Checking for updates...'
                            : 'Check for the latest release',
                        trailing: _isCheckingForUpdates
                            ? SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: isEInk
                                      ? EInkTokens.carbonInk
                                      : theme.colorScheme.primary,
                                ),
                              )
                            : null,
                        showChevron: !_isCheckingForUpdates,
                        onTap: _isCheckingForUpdates
                            ? null
                            : _handleCheckForUpdates,
                      ),
                      _buildSettingsTile(
                        context: context,
                        theme: theme,
                        ambiance: ambiance,
                        icon: Icons.rate_review_outlined,
                        title: 'Feedback & Bug Report',
                        subtitle: 'Report a problem or suggest an improvement',
                        showChevron: true,
                        onTap: () {
                          final currentThemeName =
                              currentTheme?.name ?? ambiance.appTheme.name;
                          FeedbackOptionsSheet.show(
                            context,
                            isEInk: isEInk,
                            currentThemeName: currentThemeName,
                          );
                        },
                      ),
                      _buildSettingsTile(
                        context: context,
                        theme: theme,
                        ambiance: ambiance,
                        icon: Icons.terminal_outlined,
                        title: 'Diagnostics & Logs',
                        subtitle: 'View buffered events or copy debug trace',
                        showChevron: true,
                        onTap: () {
                          DiagnosticLogSheet.show(context, isEInk: isEInk);
                        },
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _buildAnnotationReminderSubtitle(
    BuildContext context,
    AnnotationReminderController? controller,
  ) {
    if (controller == null || !controller.enabled) {
      return 'Off • Get a daily Annotation of the Day highlight reminder';
    }
    final formattedTime = MaterialLocalizations.of(context).formatTimeOfDay(
      controller.reminderTime,
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final count = controller.eligibleAnnotationCount;
    if (count > 0) {
      return 'Daily at $formattedTime • $count ${count == 1 ? 'annotation' : 'annotations'}';
    }
    return 'On ($formattedTime) • Waiting for your first annotation';
  }

  Widget _buildSettingsTile({
    required BuildContext context,
    required ThemeData theme,
    required AppAmbianceTheme ambiance,
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    bool showChevron = false,
    Widget? trailing,
  }) {
    final isEInk = ambiance.isEInk;
    final leadingWidget = Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isEInk
            ? EInkTokens.paperSurface
            : theme.colorScheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(ambiance.radius.control),
        border: Border.all(
          color: isEInk
              ? EInkTokens.carbonInk
              : ambiance.surface.borderColor,
          width: ambiance.surface.hairlineBorderWidth,
        ),
      ),
      child: Icon(
        icon,
        color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
        size: 20,
      ),
    );

    return ListTile(
      minTileHeight: 60,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: leadingWidget,
      title: Text(
        title,
        style: TextStyle(
          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
          fontSize: 15,
          letterSpacing: -0.2,
          color: isEInk ? EInkTokens.carbonInk : null,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: isEInk
              ? EInkTokens.secondaryInk
              : theme.colorScheme.onSurface.withValues(alpha: 0.70),
          fontSize: 12,
        ),
      ),
      trailing: trailing ??
          (showChevron
              ? Icon(
                  Icons.chevron_right,
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.45),
                  size: 20,
                )
              : null),
      onTap: onTap,
    );
  }
}
