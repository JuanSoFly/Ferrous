import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/data/services/annotation_reminder_platform_service.dart';
import 'package:ferrous/data/services/bubble_platform_service.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Opt-in settings screen for Daily "Annotation of the Day" notifications.
///
/// Mirrors [BubbleSettingsScreen] visual grammar across all 8 [AppTheme]
/// palettes including monochrome [AppTheme.eInk].
class AnnotationReminderSettingsScreen extends StatefulWidget {
  /// Optional override used by tests to inject battery/OEM metadata without
  /// requiring a full [BubbleSessionController] in the widget tree.
  final BubblePlatformService? bubblePlatform;

  const AnnotationReminderSettingsScreen({
    super.key,
    this.bubblePlatform,
  });

  @override
  State<AnnotationReminderSettingsScreen> createState() =>
      _AnnotationReminderSettingsScreenState();
}

class _AnnotationReminderSettingsScreenState
    extends State<AnnotationReminderSettingsScreen>
    with WidgetsBindingObserver {
  bool _loadingStatus = true;
  AnnotationNotificationStatus _status =
      const AnnotationNotificationStatus.unsupported();
  BubbleBatteryInfo _batteryInfo = const BubbleBatteryInfo.unsupported();

  bool _permissionBlockedAfterAttempt = false;
  bool _pendingEnableAfterSettingsReturn = false;
  bool _sendingTest = false;

  BubblePlatformService? _resolveBubblePlatform() {
    if (widget.bubblePlatform != null) return widget.bubblePlatform;
    try {
      return context.read<BubbleSessionController>().platform;
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshStatus();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStatus(fromResume: true);
    }
  }

  Future<void> _refreshStatus({bool fromResume = false}) async {
    if (!mounted) return;
    final controller = context.read<AnnotationReminderController>();
    final status = await controller.platform.getNotificationStatus();

    BubbleBatteryInfo batteryInfo = const BubbleBatteryInfo.unsupported();
    final bubblePlatform = _resolveBubblePlatform();
    if (bubblePlatform != null && bubblePlatform.isSupported) {
      batteryInfo = await bubblePlatform.openBatteryOptimizationInfo(
        openSettings: false,
      );
    }

    if (!mounted) return;

    bool blocked = _permissionBlockedAfterAttempt;
    if (status.isFullyAllowed) {
      blocked = false;
      if (fromResume && _pendingEnableAfterSettingsReturn) {
        _pendingEnableAfterSettingsReturn = false;
        await controller.setEnabled(true);
      }
    } else if (fromResume && _pendingEnableAfterSettingsReturn) {
      _pendingEnableAfterSettingsReturn = false;
      blocked = true;
    }

    if (!mounted) return;
    setState(() {
      _loadingStatus = false;
      _status = status;
      _batteryInfo = batteryInfo;
      _permissionBlockedAfterAttempt = blocked;
    });
  }

  Future<void> _handleMasterToggle(bool value) async {
    HapticFeedback.lightImpact();
    final controller = context.read<AnnotationReminderController>();

    if (!value) {
      _pendingEnableAfterSettingsReturn = false;
      setState(() {
        _permissionBlockedAfterAttempt = false;
      });
      await controller.setEnabled(false);
      return;
    }

    final status = await controller.platform.getNotificationStatus();
    if (!mounted) return;

    if (status.isFullyAllowed) {
      setState(() {
        _loadingStatus = false;
        _status = status;
        _permissionBlockedAfterAttempt = false;
      });
      await controller.setEnabled(true);
      return;
    }

    if (status.canRequestPermission) {
      final granted = await controller.platform.requestNotificationPermission();
      final refreshed = await controller.platform.getNotificationStatus();
      if (!mounted) return;

      if (granted && refreshed.isFullyAllowed) {
        setState(() {
          _loadingStatus = false;
          _status = refreshed;
          _permissionBlockedAfterAttempt = false;
        });
        await controller.setEnabled(true);
        return;
      }

      setState(() {
        _loadingStatus = false;
        _status = refreshed;
        _permissionBlockedAfterAttempt = true;
      });
      return;
    }

    // Permanently denied on Android 13+, app notifications disabled, or channel
    // muted in Android system settings.
    setState(() {
      _loadingStatus = false;
      _status = status;
      _permissionBlockedAfterAttempt = true;
    });
  }

  Future<void> _handleOpenNotificationSettings() async {
    HapticFeedback.lightImpact();
    final controller = context.read<AnnotationReminderController>();
    if (!controller.enabled) {
      _pendingEnableAfterSettingsReturn = true;
    }
    await controller.platform.openNotificationSettings();
  }

  Future<void> _handlePickTime() async {
    HapticFeedback.lightImpact();
    final controller = context.read<AnnotationReminderController>();
    final picked = await showTimePicker(
      context: context,
      initialTime: controller.reminderTime,
    );
    if (picked == null || !mounted) return;
    await controller.setReminderTimeOfDay(picked);
  }

  Future<void> _handleSendTestNotification() async {
    if (_sendingTest) return;
    HapticFeedback.lightImpact();
    final controller = context.read<AnnotationReminderController>();
    setState(() {
      _sendingTest = true;
    });

    try {
      final result = await controller.sendTestNotification();
      if (!mounted) return;
      final message = result.sent
          ? 'Test notification sent. Pull down the notification shade to read the full highlight.'
          : switch (result.reason) {
              'permission_denied' =>
                'Notifications are currently blocked. Open Notification Settings to enable them.',
              'no_annotations' =>
                'Add at least one annotation to a book before sending a preview.',
              _ => 'Unable to send test notification right now.',
            };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _sendingTest = false;
        });
      }
    }
  }

  Future<void> _handleOpenAppInfo() async {
    HapticFeedback.lightImpact();
    await _resolveBubblePlatform()?.openAppDetailsSettings();
  }

  Future<void> _handleOpenBatterySettings() async {
    HapticFeedback.lightImpact();
    final bubblePlatform = _resolveBubblePlatform();
    if (bubblePlatform == null) return;
    final info = await bubblePlatform.openBatteryOptimizationInfo(
      openSettings: true,
    );
    if (mounted) {
      setState(() {
        _batteryInfo = info;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;
    final controller = context.watch<AnnotationReminderController>();
    final isAndroid = controller.platform.isSupported;

    final formattedTime = MaterialLocalizations.of(context).formatTimeOfDay(
      controller.reminderTime,
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

    final eligibleCount = controller.eligibleAnnotationCount;
    final eligibleBooks = controller.eligibleBookCount;

    final showBlockedCard = isAndroid &&
        !_loadingStatus &&
        !_status.isFullyAllowed &&
        (_permissionBlockedAfterAttempt ||
            controller.enabled ||
            !_status.channelEnabled);

    final canSendTest = isAndroid &&
        !_sendingTest &&
        !_loadingStatus &&
        _status.isFullyAllowed &&
        eligibleCount > 0;

    final showOemOrBatteryHint = isAndroid &&
        (_batteryInfo.hasStrictOemPopupRestrictions ||
            !_batteryInfo.isIgnoringBatteryOptimizations);

    final masterSubtitle = !isAndroid
        ? 'Daily annotation notifications are supported on Android devices'
        : controller.enabled
            ? (eligibleCount > 0
                ? 'Scheduled daily around $formattedTime'
                : 'On ($formattedTime) — will schedule automatically once you add an annotation')
            : 'Off by default. Receive one rotating highlight each day';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Daily Annotation Reminder'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          children: [
            _buildIntroAndStatusBanner(
              theme,
              isEInk: isEInk,
              eligibleCount: eligibleCount,
              eligibleBooks: eligibleBooks,
            ),
            const SizedBox(height: 20),

            // 1. Master Opt-In Toggle
            _buildSectionHeader(theme, 'Daily Reminder', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildInsetGroup(
              theme: theme,
              isEInk: isEInk,
              children: [
                _buildSwitchTile(
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.notifications_active_outlined,
                  title: 'Enable Daily Annotation Reminder',
                  subtitle: masterSubtitle,
                  value: controller.enabled,
                  enabled: isAndroid,
                  onChanged: _handleMasterToggle,
                ),
              ],
            ),

            if (showBlockedCard) ...[
              const SizedBox(height: 12),
              _buildNotificationsBlockedCard(theme, isEInk: isEInk),
            ],

            // 2. Schedule & Smart Skip
            const SizedBox(height: 24),
            _buildSectionHeader(theme, 'Schedule & Smart Skip', isEInk: isEInk),
            const SizedBox(height: 8),
            Opacity(
              opacity: controller.enabled ? 1.0 : 0.52,
              child: _buildInsetGroup(
                theme: theme,
                isEInk: isEInk,
                children: [
                  _buildTimeTile(
                    theme: theme,
                    isEInk: isEInk,
                    formattedTime: formattedTime,
                    enabled: controller.enabled,
                    onTap: _handlePickTime,
                  ),
                  _buildDivider(theme, isEInk: isEInk),
                  _buildSwitchTile(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.event_available_outlined,
                    title: 'Skip if reviewed today',
                    subtitle:
                        "Skip today's notification if you already opened the Annotations tab earlier today.",
                    value: controller.skipIfViewedToday,
                    enabled: controller.enabled,
                    onChanged: (value) {
                      HapticFeedback.lightImpact();
                      controller.setSkipIfViewedToday(value);
                    },
                  ),
                ],
              ),
            ),

            // 3. Preview / Test
            const SizedBox(height: 24),
            _buildSectionHeader(theme, 'Preview', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildPreviewGroup(
              theme: theme,
              isEInk: isEInk,
              isAndroid: isAndroid,
              eligibleCount: eligibleCount,
              canSendTest: canSendTest,
            ),

            // 4. OEM Battery Hint Card
            if (showOemOrBatteryHint) ...[
              const SizedBox(height: 16),
              _buildOemBatteryHintCard(theme, isEInk: isEInk),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildIntroAndStatusBanner(
    ThemeData theme, {
    required bool isEInk,
    required int eligibleCount,
    required int eligibleBooks,
  }) {
    final statusText = eligibleCount > 0
        ? '$eligibleCount ${eligibleCount == 1 ? 'annotation' : 'annotations'} across '
            '$eligibleBooks ${eligibleBooks == 1 ? 'book' : 'books'} eligible'
        : 'No annotations yet — highlight passages while reading to start receiving daily reminders';

    if (isEInk) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: EInkTokens.paperSecondary,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.format_quote_rounded,
                  size: 22,
                  color: EInkTokens.carbonInk,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Revisit one rotating Annotation of the Day each day. Pull down the notification to read your full highlight and note without opening Ferrous — skipped automatically if your list is empty.',
                    style: GoogleFonts.robotoSlab(
                      fontSize: 12.5,
                      height: 1.4,
                      color: EInkTokens.carbonInk,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: EInkTokens.paperSurface,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: EInkTokens.carbonInk, width: 1),
              ),
              child: Text(
                statusText,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: EInkTokens.carbonInk,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.format_quote_rounded,
                size: 22,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Revisit one rotating Annotation of the Day each day. Pull down the notification to read your full highlight and note without opening Ferrous — skipped automatically if your list is empty.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12.5,
                    height: 1.45,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.18),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  eligibleCount > 0
                      ? Icons.check_circle_outline
                      : Icons.info_outline,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    statusText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationsBlockedCard(
    ThemeData theme, {
    required bool isEInk,
  }) {
    final borderColor = isEInk
        ? EInkTokens.carbonInk
        : theme.colorScheme.error.withValues(alpha: 0.4);
    final bgColor = isEInk
        ? EInkTokens.paperSecondary
        : theme.colorScheme.errorContainer.withValues(alpha: 0.35);
    final fgColor = isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final subColor = isEInk
        ? EInkTokens.secondaryInk
        : theme.colorScheme.onSurfaceVariant;

    final reasonText = !_status.channelEnabled && _status.notificationsEnabled
        ? 'The "Daily Annotation Reminders" channel is muted in Android settings. Re-enable it to receive daily highlights.'
        : 'Notification permission is currently denied for Ferrous. Allow notifications in Android settings to receive your daily highlight.';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.lg),
        border: Border.all(color: borderColor, width: isEInk ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.notifications_off_outlined,
                size: 19,
                color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Notifications Blocked',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: fgColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            reasonText,
            style: TextStyle(fontSize: 12, height: 1.45, color: subColor),
          ),
          const SizedBox(height: 12),
          _buildActionButton(
            theme: theme,
            isEInk: isEInk,
            label: 'Open Notification Settings',
            icon: Icons.settings_outlined,
            primary: true,
            onPressed: _handleOpenNotificationSettings,
          ),
        ],
      ),
    );
  }

  Widget _buildTimeTile({
    required ThemeData theme,
    required bool isEInk,
    required String formattedTime,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final timeChip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: isEInk
            ? EInkTokens.paperSurface
            : theme.colorScheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.sm),
        border: Border.all(
          color: isEInk
              ? EInkTokens.carbonInk
              : theme.colorScheme.primary.withValues(alpha: 0.3),
          width: isEInk ? 1.2 : 1,
        ),
      ),
      child: Text(
        formattedTime,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
        ),
      ),
    );

    return ListTile(
      minTileHeight: 64,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: _buildLeadingIcon(
        theme,
        Icons.schedule_outlined,
        isEInk: isEInk,
      ),
      title: Text(
        'Reminder Time',
        style: TextStyle(
          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
          fontSize: 15,
          letterSpacing: -0.2,
          color: isEInk ? EInkTokens.carbonInk : null,
        ),
      ),
      subtitle: Text(
        'Approximate local delivery time (battery-friendly)',
        style: TextStyle(
          color: isEInk
              ? EInkTokens.inactiveNavInk
              : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
          fontSize: 12,
        ),
      ),
      trailing: timeChip,
      onTap: enabled ? onTap : null,
    );
  }

  Widget _buildPreviewGroup({
    required ThemeData theme,
    required bool isEInk,
    required bool isAndroid,
    required int eligibleCount,
    required bool canSendTest,
  }) {
    final helperText = !isAndroid
        ? 'Notification previews are available on Android devices.'
        : eligibleCount == 0
            ? 'Add at least one annotation to preview a daily highlight notification.'
            : !_status.isFullyAllowed
                ? 'Allow notifications to preview an Annotation of the Day.'
                : 'Posts an expandable highlight right now without changing your daily rotation or schedule.';

    return _buildInsetGroup(
      theme: theme,
      isEInk: isEInk,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _buildLeadingIcon(
                    theme,
                    Icons.send_outlined,
                    isEInk: isEInk,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Test Notification',
                          style: TextStyle(
                            fontWeight:
                                isEInk ? FontWeight.w700 : FontWeight.w600,
                            fontSize: 15,
                            letterSpacing: -0.2,
                            color: isEInk ? EInkTokens.carbonInk : null,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          helperText,
                          style: TextStyle(
                            color: isEInk
                                ? EInkTokens.inactiveNavInk
                                : theme.colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.72),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: _buildTestButton(
                  theme: theme,
                  isEInk: isEInk,
                  enabled: canSendTest,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTestButton({
    required ThemeData theme,
    required bool isEInk,
    required bool enabled,
  }) {
    final onPressed = enabled ? _handleSendTestNotification : null;
    final labelText = _sendingTest ? 'Sending…' : 'Send Test Notification';

    if (isEInk) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(
          Icons.notifications_outlined,
          size: 17,
          color: enabled ? EInkTokens.paperSurface : EInkTokens.inactiveNavInk,
        ),
        label: Text(
          labelText,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color:
                enabled ? EInkTokens.paperSurface : EInkTokens.inactiveNavInk,
          ),
        ),
        style: OutlinedButton.styleFrom(
          backgroundColor:
              enabled ? EInkTokens.carbonInk : EInkTokens.paperSurface,
          disabledBackgroundColor: EInkTokens.paperSurface,
          side: BorderSide(
            color: enabled ? EInkTokens.carbonInk : EInkTokens.hairlineInk,
            width: 1.5,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
      );
    }

    return FilledButton.tonalIcon(
      onPressed: onPressed,
      icon: const Icon(Icons.notifications_outlined, size: 17),
      label: Text(labelText),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    );
  }

  Widget _buildOemBatteryHintCard(ThemeData theme, {required bool isEInk}) {
    final manufacturer = _batteryInfo.manufacturer.trim();
    final hasStrictOem = _batteryInfo.hasStrictOemPopupRestrictions;
    final title = hasStrictOem && manufacturer.isNotEmpty
        ? '$manufacturer Battery & Alarm Tip'
        : 'Battery Optimization Tip';

    final body = hasStrictOem
        ? 'Devices from Xiaomi, Redmi, POCO, OPPO, and Vivo can delay scheduled background reminders unless Ferrous battery usage is set to Unrestricted.'
        : 'If daily reminders arrive late or are skipped while your phone sleeps, try setting Ferrous battery usage to Unrestricted.';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isEInk
            ? EInkTokens.paperSecondary
            : theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(isEInk ? 2 : AppRadius.lg),
        border: Border.all(
          color: isEInk
              ? EInkTokens.carbonInk
              : theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.battery_saver_outlined,
                size: 19,
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: isEInk ? EInkTokens.carbonInk : null,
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
              height: 1.45,
              color: isEInk
                  ? EInkTokens.secondaryInk
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (hasStrictOem)
                _buildActionButton(
                  theme: theme,
                  isEInk: isEInk,
                  label: 'Open App Info',
                  icon: Icons.open_in_new,
                  primary: true,
                  onPressed: _handleOpenAppInfo,
                ),
              if (!_batteryInfo.isIgnoringBatteryOptimizations)
                _buildActionButton(
                  theme: theme,
                  isEInk: isEInk,
                  label: 'Battery Settings',
                  icon: Icons.battery_charging_full_outlined,
                  primary: !hasStrictOem,
                  onPressed: _handleOpenBatterySettings,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton({
    required ThemeData theme,
    required bool isEInk,
    required String label,
    required IconData icon,
    required bool primary,
    required VoidCallback onPressed,
  }) {
    if (isEInk) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(
          icon,
          size: 16,
          color: primary ? EInkTokens.paperSurface : EInkTokens.carbonInk,
        ),
        label: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: primary ? EInkTokens.paperSurface : EInkTokens.carbonInk,
          ),
        ),
        style: OutlinedButton.styleFrom(
          backgroundColor:
              primary ? EInkTokens.carbonInk : EInkTokens.paperSurface,
          side: const BorderSide(color: EInkTokens.carbonInk, width: 1.5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
      );
    }

    if (primary) {
      return FilledButton.tonalIcon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12.5)),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        ),
      );
    }

    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(2),
          side: const BorderSide(color: EInkTokens.carbonInk, width: 1),
        ),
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
        indent: 64,
        endIndent: 0,
        color: EInkTokens.hairlineInk,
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

  Widget _buildSwitchTile({
    required ThemeData theme,
    required bool isEInk,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required bool enabled,
    required ValueChanged<bool> onChanged,
  }) {
    return ListTile(
      minTileHeight: 64,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: _buildLeadingIcon(theme, icon, isEInk: isEInk),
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
              ? EInkTokens.inactiveNavInk
              : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
          fontSize: 12,
        ),
      ),
      trailing: Switch(
        value: value,
        onChanged: enabled ? onChanged : null,
        trackColor: isEInk
            ? WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return EInkTokens.carbonInk;
                }
                return EInkTokens.paperSurface;
              })
            : null,
        thumbColor: isEInk
            ? WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return EInkTokens.paperSurface;
                }
                return EInkTokens.carbonInk;
              })
            : null,
        trackOutlineColor: isEInk
            ? const WidgetStatePropertyAll(EInkTokens.carbonInk)
            : null,
      ),
      onTap: enabled ? () => onChanged(!value) : null,
    );
  }
}
