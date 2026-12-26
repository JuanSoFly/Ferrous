import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/services/app_cache_service.dart';
import 'package:ferrous/core/services/update_service.dart';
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
            content: const Text('Unable to check for updates. Please try again later.'),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
      } else if (updateInfo.isUpdateAvailable) {
        showUpdateDialog(context, updateInfo);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ferrous is up to date (v${updateInfo.currentVersion})'),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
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
    final currentTheme = context.watch<AppTheme?>();
    final isEInk = currentTheme == AppTheme.eInk;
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
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          children: [
            _buildSectionHeader(theme, 'Aesthetics & Layout', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildInsetGroup(
              theme: theme,
              isEInk: isEInk,
              children: [
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.palette_outlined,
                  title: 'Appearance & Dimensions',
                  subtitle: 'Customize layouts, themes, dynamic dock, and typography',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const AppearanceScreen()),
                    );
                  },
                  showChevron: true,
                ),
                _buildDivider(theme, isEInk: isEInk),
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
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
                _buildDivider(theme, isEInk: isEInk),
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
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
            _buildSectionHeader(theme, 'Notifications & Reminders', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildInsetGroup(
              theme: theme,
              isEInk: isEInk,
              children: [
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.notifications_active_outlined,
                  title: 'Daily Annotation Reminder',
                  subtitle: _buildAnnotationReminderSubtitle(
                    context,
                    annotationReminder,
                  ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const AnnotationReminderSettingsScreen(),
                      ),
                    );
                  },
                  showChevron: true,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _buildSectionHeader(theme, 'Storage & Backup', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildInsetGroup(
              theme: theme,
              isEInk: isEInk,
              children: [
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.backup_outlined,
                  title: 'Backup & Restore',
                  subtitle: 'Export or restore books, progress, notes & settings',
                  showChevron: true,
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const BackupRestoreScreen(),
                      ),
                    );
                  },
                ),
                _buildDivider(theme, isEInk: isEInk),
                _buildSettingsTile(
                  context: context,
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.cleaning_services_outlined,
                  title: 'Clear Cache',
                  subtitle: 'Temporary Cache • ${AppCacheService.formatBytes(_cacheSizeBytes)}',
                  trailing: _isClearingCache
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                          ),
                        )
                      : null,
                  showChevron: !_isClearingCache,
                  onTap: _isClearingCache ? null : _handleClearCache,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _buildSectionHeader(theme, 'Application Info', isEInk: isEInk),
            const SizedBox(height: 8),
            FutureBuilder<PackageInfo>(
              future: _packageInfoFuture,
              builder: (context, snapshot) {
                final version = snapshot.data?.version ?? '1.1.0';
                return _buildInsetGroup(
                  theme: theme,
                  isEInk: isEInk,
                  children: [
                    _buildSettingsTile(
                      context: context,
                      theme: theme,
                      isEInk: isEInk,
                      icon: Icons.info_outline,
                      title: 'About Ferrous',
                      subtitle: 'Version $version',
                      showChevron: false,
                    ),
                    _buildDivider(theme, isEInk: isEInk),
                    _buildSettingsTile(
                      context: context,
                      theme: theme,
                      isEInk: isEInk,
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
                                color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                              ),
                            )
                          : null,
                      showChevron: !_isCheckingForUpdates,
                      onTap: _isCheckingForUpdates ? null : _handleCheckForUpdates,
                    ),
                    _buildDivider(theme, isEInk: isEInk),
                    _buildSettingsTile(
                      context: context,
                      theme: theme,
                      isEInk: isEInk,
                      icon: Icons.rate_review_outlined,
                      title: 'Feedback & Bug Report',
                      subtitle: 'Report a problem or suggest an improvement',
                      showChevron: true,
                      onTap: () {
                        final currentThemeName = currentTheme?.name ?? 'default';
                        FeedbackOptionsSheet.show(
                          context,
                          isEInk: isEInk,
                          currentThemeName: currentThemeName,
                        );
                      },
                    ),
                    _buildDivider(theme, isEInk: isEInk),
                    _buildSettingsTile(
                      context: context,
                      theme: theme,
                      isEInk: isEInk,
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

  Widget _buildSectionHeader(ThemeData theme, String title, {bool isEInk = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 12, bottom: 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
          color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
          letterSpacing: 1.1,
        ),
      ),
    );
  }

  Widget _buildInsetGroup({
    required ThemeData theme,
    required List<Widget> children,
    bool isEInk = false,
  }) {
    if (isEInk) {
      return Container(
        decoration: BoxDecoration(
          color: const Color(0xFFE0DCD3),
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: const Color(0xFF1A1A18), width: 1),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: Column(
            children: children,
          ),
        ),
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
      child: Column(
        children: children,
      ),
    );
  }

  Widget _buildDivider(ThemeData theme, {bool isEInk = false}) {
    if (isEInk) {
      return const Divider(
        height: 1,
        thickness: 1,
        indent: 64,
        endIndent: 0,
        color: Color(0xFF9E9A90),
      );
    }

    return Divider(
      height: 1,
      thickness: 0.5,
      indent: 64,
      endIndent: 0,
      color: theme.brightness == Brightness.dark
          ? Colors.white.withValues(alpha: 0.06)
          : Colors.black.withValues(alpha: 0.04),
    );
  }

  Widget _buildSettingsTile({
    required BuildContext context,
    required ThemeData theme,
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    bool showChevron = false,
    Widget? trailing,
    bool isEInk = false,
  }) {
    final leadingWidget = isEInk
        ? Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFFEAE6DF),
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: const Color(0xFF1A1A18), width: 1),
            ),
            child: Icon(
              icon,
              color: const Color(0xFF1A1A18),
              size: 20,
            ),
          )
        : Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              icon,
              color: theme.colorScheme.primary,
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
          color: isEInk ? const Color(0xFF1A1A18) : null,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: isEInk
              ? const Color(0xFF4A4945)
              : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
          fontSize: 12,
        ),
      ),
      trailing: trailing ??
          (showChevron
              ? Icon(
                  Icons.chevron_right,
                  color: isEInk
                      ? const Color(0xFF1A1A18)
                      : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
                  size: 20,
                )
              : null),
      onTap: onTap,
    );
  }
}
