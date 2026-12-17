import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/data/services/bubble_platform_service.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Optional settings and Android permission onboarding screen for
/// Floating Reading Bubbles.
///
/// Mirrors [SettingsScreen] visual grammar across all 8 [AppTheme] palettes
/// including monochrome [AppTheme.eInk]. Never requests Android permissions
/// automatically on mount; permission intents fire only on explicit user action.
class BubbleSettingsScreen extends StatefulWidget {
  const BubbleSettingsScreen({super.key});

  @override
  State<BubbleSettingsScreen> createState() => _BubbleSettingsScreenState();
}

class _BubbleSettingsScreenState extends State<BubbleSettingsScreen>
    with WidgetsBindingObserver {
  bool _loadingStatus = true;
  bool _hasOverlayPermission = false;
  bool _hasNotificationPermission = true;
  BubbleBatteryInfo _batteryInfo = const BubbleBatteryInfo.unsupported();

  /// Set when the user tapped the master switch or Grant Overlay button so we
  /// can automatically finish enabling on return—or surface the Android 13+
  /// "Allow restricted settings" 2-step guide if still denied.
  bool _pendingEnableAfterOverlayReturn = false;
  bool _attemptedOverlayRequest = false;
  bool _overlayDeniedAfterAttempt = false;
  bool _showRestrictedSettingsGuide = false;

  BubblePlatformService get _platform =>
      context.read<BubbleSessionController>().platform;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshPermissionStatus();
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
      _refreshPermissionStatus(fromResume: true);
    }
  }

  Future<void> _refreshPermissionStatus({bool fromResume = false}) async {
    if (!mounted) return;
    final platform = _platform;
    final settings = context.read<BubbleSettingsController>();

    final overlay = await platform.hasOverlayPermission();
    final notification = await platform.hasNotificationPermission();
    final battery = await platform.openBatteryOptimizationInfo(
      openSettings: false,
    );

    if (!mounted) return;

    bool deniedAfterAttempt = _overlayDeniedAfterAttempt;
    bool showRestrictedGuide = _showRestrictedSettingsGuide;

    if (overlay) {
      deniedAfterAttempt = false;
      showRestrictedGuide = false;
      if (_pendingEnableAfterOverlayReturn) {
        _pendingEnableAfterOverlayReturn = false;
        await settings.setBubbleModeEnabled(true);
      }
    } else if (fromResume && _attemptedOverlayRequest) {
      deniedAfterAttempt = true;
      if (battery.sdkInt >= 33) {
        showRestrictedGuide = true;
      }
      _pendingEnableAfterOverlayReturn = false;
    }

    if (!mounted) return;
    setState(() {
      _loadingStatus = false;
      _hasOverlayPermission = overlay;
      _hasNotificationPermission = notification;
      _batteryInfo = battery;
      _overlayDeniedAfterAttempt = deniedAfterAttempt;
      _showRestrictedSettingsGuide = showRestrictedGuide;
    });
  }

  Future<void> _handleMasterToggle(bool value) async {
    HapticFeedback.lightImpact();
    final settings = context.read<BubbleSettingsController>();

    if (!value) {
      _pendingEnableAfterOverlayReturn = false;
      await settings.setBubbleModeEnabled(false);
      return;
    }

    final hasOverlay = await _platform.hasOverlayPermission();
    if (!mounted) return;

    if (hasOverlay) {
      setState(() {
        _hasOverlayPermission = true;
        _overlayDeniedAfterAttempt = false;
        _showRestrictedSettingsGuide = false;
      });
      await settings.setBubbleModeEnabled(true);
      return;
    }

    // Guide the user into Android's "Display over other apps" settings and
    // auto-enable once they return with permission granted.
    _pendingEnableAfterOverlayReturn = true;
    _attemptedOverlayRequest = true;
    await _platform.requestOverlayPermission();
  }

  Future<void> _handleRequestOverlayPermission() async {
    HapticFeedback.lightImpact();
    _attemptedOverlayRequest = true;
    await _platform.requestOverlayPermission();
  }

  Future<void> _handleRequestNotificationPermission() async {
    HapticFeedback.lightImpact();
    await _platform.requestNotificationPermission();
    // Re-check shortly in case the system permission dialog resolves immediately.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (mounted) {
      await _refreshPermissionStatus();
    }
  }

  Future<void> _handleOpenAppInfo() async {
    HapticFeedback.lightImpact();
    await _platform.openAppDetailsSettings();
  }

  Future<void> _handleOpenBatterySettings() async {
    HapticFeedback.lightImpact();
    final info = await _platform.openBatteryOptimizationInfo(openSettings: true);
    if (mounted) {
      setState(() {
        _batteryInfo = info;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentTheme = context.watch<AppTheme?>();
    final isEInk = currentTheme == AppTheme.eInk;
    final settings = context.watch<BubbleSettingsController>();
    final isAndroid = _platform.isSupported;
    final isAndroid13Plus = _batteryInfo.sdkInt >= 33;
    final showNotificationTile =
        isAndroid && (isAndroid13Plus || !_hasNotificationPermission);
    final showOemOrBatteryHint = isAndroid &&
        (_batteryInfo.hasStrictOemPopupRestrictions ||
            !_batteryInfo.isIgnoringBatteryOptimizations);
    final showRestrictedCard = isAndroid &&
        !_hasOverlayPermission &&
        isAndroid13Plus &&
        (_overlayDeniedAfterAttempt || _showRestrictedSettingsGuide);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Floating Reading Bubbles'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          children: [
            _buildIntroBanner(theme, isEInk: isEInk),
            const SizedBox(height: 20),

            // 1. Master Opt-In Toggle
            _buildSectionHeader(theme, 'Bubble Mode', isEInk: isEInk),
            const SizedBox(height: 8),
            _buildInsetGroup(
              theme: theme,
              isEInk: isEInk,
              children: [
                _buildSwitchTile(
                  theme: theme,
                  isEInk: isEInk,
                  icon: Icons.picture_in_picture_alt_outlined,
                  title: 'Enable Floating Reading Bubbles',
                  subtitle: settings.bubbleModeEnabled
                      ? 'Bubble actions are shown in Library menus, readers, and Split View'
                      : 'Off by default. No overlay permissions or background services are used while off',
                  value: settings.bubbleModeEnabled,
                  enabled: isAndroid,
                  onChanged: _handleMasterToggle,
                ),
              ],
            ),

            // 2. Permissions & Android Setup
            if (isAndroid) ...[
              const SizedBox(height: 24),
              _buildSectionHeader(theme, 'Permissions & Setup', isEInk: isEInk),
              const SizedBox(height: 8),
              _buildInsetGroup(
                theme: theme,
                isEInk: isEInk,
                children: [
                  _buildPermissionTile(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.layers_outlined,
                    title: 'Display over other apps',
                    subtitle: _hasOverlayPermission
                        ? 'Allowed — floating book heads can appear over other apps'
                        : 'Required to float a compact cover bubble over other apps',
                    granted: _hasOverlayPermission,
                    requiredBadgeLabel: 'Required',
                    loading: _loadingStatus,
                    onTap: _hasOverlayPermission
                        ? null
                        : _handleRequestOverlayPermission,
                  ),
                  if (showNotificationTile) ...[
                    _buildDivider(theme, isEInk: isEInk),
                    _buildPermissionTile(
                      theme: theme,
                      isEInk: isEInk,
                      icon: Icons.notifications_outlined,
                      title: 'Bubble & Read Aloud Notification',
                      subtitle: _hasNotificationPermission
                          ? 'Allowed — shows quick controls for open bubbles and background TTS'
                          : 'Recommended on Android 13+ for quick hide/show and TTS controls',
                      granted: _hasNotificationPermission,
                      requiredBadgeLabel: 'Allow',
                      loading: _loadingStatus,
                      onTap: _hasNotificationPermission
                          ? null
                          : _handleRequestNotificationPermission,
                    ),
                  ],
                ],
              ),

              if (!_hasOverlayPermission &&
                  isAndroid13Plus &&
                  !showRestrictedCard) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () {
                      setState(() {
                        _showRestrictedSettingsGuide = true;
                      });
                    },
                    icon: Icon(
                      Icons.help_outline,
                      size: 16,
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.primary,
                    ),
                    label: Text(
                      'Overlay switch greyed out on Android 13+?',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: isEInk
                            ? EInkTokens.carbonInk
                            : theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ],

              // Android 13+ sideloaded APK "Allow restricted settings" 2-step guide
              if (showRestrictedCard) ...[
                const SizedBox(height: 12),
                _buildRestrictedSettingsCard(theme, isEInk: isEInk),
              ],

              // OEM Background Pop-up & Battery Optimization hint
              if (showOemOrBatteryHint) ...[
                const SizedBox(height: 12),
                _buildOemHintCard(theme, isEInk: isEInk),
              ],
            ],

            // 3. Behavior Sub-toggles
            const SizedBox(height: 24),
            _buildSectionHeader(theme, 'Behavior', isEInk: isEInk),
            const SizedBox(height: 8),
            Opacity(
              opacity: settings.bubbleModeEnabled ? 1.0 : 0.52,
              child: _buildInsetGroup(
                theme: theme,
                isEInk: isEInk,
                children: [
                  _buildSwitchTile(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.home_outlined,
                    title: 'Auto-minimize on Home press',
                    subtitle:
                        'Drop your active full-screen book into a collapsed bubble when pressing Home',
                    value: settings.autoMinimizeOnHome,
                    enabled: settings.bubbleModeEnabled,
                    onChanged: (value) {
                      HapticFeedback.lightImpact();
                      settings.setAutoMinimizeOnHome(value);
                    },
                  ),
                  _buildDivider(theme, isEInk: isEInk),
                  _buildSwitchTile(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.dock_outlined,
                    title: 'Auto-tuck collapsed bubble after 5s',
                    subtitle:
                        'Tuck 25% into the snapped screen edge at 78% opacity when idle; restores on touch',
                    value: settings.autoTuck,
                    enabled: settings.bubbleModeEnabled,
                    onChanged: (value) {
                      HapticFeedback.lightImpact();
                      settings.setAutoTuck(value);
                    },
                  ),
                  _buildDivider(theme, isEInk: isEInk),
                  _buildInfoRow(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.filter_5_outlined,
                    title: 'Simultaneous Bubble Limit',
                    subtitle:
                        'Up to ${settings.maxCount} books stay open at once; opening a ${settings.maxCount + 1}th prompts to replace the oldest inactive non-TTS bubble',
                  ),
                  _buildDivider(theme, isEInk: isEInk),
                  _buildInfoRow(
                    theme: theme,
                    isEInk: isEInk,
                    icon: Icons.record_voice_over_outlined,
                    title: 'Background Read Aloud (TTS)',
                    subtitle:
                        'Switching bubbles keeps the current book reading aloud in the background until you press Play in another book',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildIntroBanner(ThemeData theme, {required bool isEInk}) {
    if (isEInk) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: EInkTokens.paperSecondary,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1.5),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.auto_stories_outlined,
              size: 22,
              color: EInkTokens.carbonInk,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Keep up to 5 books floating as compact cover bubbles over any app. Tap a bubble to read inside a floating card, switch books instantly, or drag down to X to close.',
                style: GoogleFonts.robotoSlab(
                  fontSize: 12.5,
                  height: 1.4,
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
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.auto_stories_outlined,
            size: 22,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Keep up to 5 books floating as compact cover bubbles over any app. Tap a bubble to read inside a floating card, switch books instantly, or drag down to X to close.',
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                height: 1.45,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRestrictedSettingsCard(ThemeData theme, {required bool isEInk}) {
    final borderColor = isEInk
        ? EInkTokens.carbonInk
        : theme.colorScheme.tertiary.withValues(alpha: 0.45);
    final bgColor = isEInk
        ? EInkTokens.paperSecondary
        : theme.colorScheme.tertiaryContainer.withValues(alpha: 0.35);
    final fgColor = isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final subColor = isEInk
        ? EInkTokens.secondaryInk
        : theme.colorScheme.onSurfaceVariant;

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
                Icons.shield_outlined,
                size: 19,
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.tertiary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Android 13+ Restricted Settings (Sideloaded APK)',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: fgColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'If "Allow display over other apps" is greyed out because Ferrous was installed via GitHub Releases or Obtainium:',
            style: TextStyle(fontSize: 12, height: 1.4, color: subColor),
          ),
          const SizedBox(height: 8),
          Text(
            '1. Tap "Open App Info" below, tap the ⋮ menu in the top-right corner, and choose "Allow restricted settings".\n'
            '2. Return here and tap "Display over other apps" again.',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              fontWeight: FontWeight.w500,
              color: fgColor,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildActionButton(
                theme: theme,
                isEInk: isEInk,
                label: 'Open App Info',
                icon: Icons.settings_applications_outlined,
                primary: true,
                onPressed: _handleOpenAppInfo,
              ),
              _buildActionButton(
                theme: theme,
                isEInk: isEInk,
                label: 'Retry Overlay Permission',
                icon: Icons.layers_outlined,
                primary: false,
                onPressed: _handleRequestOverlayPermission,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOemHintCard(ThemeData theme, {required bool isEInk}) {
    final manufacturer = _batteryInfo.manufacturer.trim();
    final hasStrictOem = _batteryInfo.hasStrictOemPopupRestrictions;
    final title = hasStrictOem && manufacturer.isNotEmpty
        ? '$manufacturer Background Pop-up & Battery Tip'
        : 'Battery Optimization Tip';

    final body = hasStrictOem
        ? 'Devices from Xiaomi, Redmi, POCO, OPPO, and Vivo often block tapping a floating bubble from opening the reader unless "Display pop-up windows while running in the background" is allowed and battery saver is set to Unrestricted.'
        : 'Disabling battery optimization for Ferrous helps keep collapsed bubbles and background Read Aloud from being killed while switching apps.';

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
          width: isEInk ? 1 : 1,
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
      return Container(
        decoration: BoxDecoration(
          color: EInkTokens.paperSecondary,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: Column(children: children),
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

  Widget _buildPermissionTile({
    required ThemeData theme,
    required bool isEInk,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool granted,
    required String requiredBadgeLabel,
    required bool loading,
    VoidCallback? onTap,
  }) {
    Widget statusBadge;
    if (loading) {
      statusBadge = SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
        ),
      );
    } else if (granted) {
      statusBadge = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isEInk
              ? EInkTokens.carbonInk
              : theme.colorScheme.primary.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(isEInk ? 2 : 999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check,
              size: 14,
              color:
                  isEInk ? EInkTokens.paperSurface : theme.colorScheme.primary,
            ),
            const SizedBox(width: 4),
            Text(
              'Granted',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: isEInk
                    ? EInkTokens.paperSurface
                    : theme.colorScheme.primary,
              ),
            ),
          ],
        ),
      );
    } else {
      statusBadge = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: isEInk
              ? EInkTokens.paperSurface
              : theme.colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(isEInk ? 2 : 999),
          border: Border.all(
            color: isEInk
                ? EInkTokens.carbonInk
                : theme.colorScheme.primary.withValues(alpha: 0.45),
            width: isEInk ? 1.5 : 1,
          ),
        ),
        child: Text(
          requiredBadgeLabel,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
          ),
        ),
      );
    }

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
      trailing: statusBadge,
      onTap: onTap,
    );
  }

  Widget _buildInfoRow({
    required ThemeData theme,
    required bool isEInk,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return ListTile(
      minTileHeight: 60,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: _buildLeadingIcon(theme, icon, isEInk: isEInk),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
          fontSize: 14.5,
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
    );
  }
}
