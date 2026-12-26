import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/services/feedback_service.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';

/// Modal bottom sheet presenting user feedback and issue reporting options.
class FeedbackOptionsSheet extends StatelessWidget {
  final bool isEInk;
  final String currentThemeName;

  const FeedbackOptionsSheet({
    super.key,
    required this.isEInk,
    required this.currentThemeName,
  });

  /// Static helper to display the sheet with the active theme's animation style.
  static Future<void> show(
    BuildContext context, {
    required bool isEInk,
    required String currentThemeName,
  }) {
    return showAmbianceModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => FeedbackOptionsSheet(
        isEInk: isEInk,
        currentThemeName: currentThemeName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color textColor = isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurface;
    final Color subtitleColor = isEInk
        ? const Color(0xFF4A4945)
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                'Feedback & Community',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
                  letterSpacing: -0.3,
                  color: textColor,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                'Help improve Ferrous or report rendering and reading problems.',
                style: TextStyle(fontSize: 13, color: subtitleColor),
              ),
            ),
            const SizedBox(height: 16),

            _buildOptionTile(
              context: context,
              theme: theme,
              icon: Icons.bug_report_outlined,
              title: 'Report a Problem',
              subtitle: 'Opens GitHub with your device info & copies logs to clipboard',
              onTap: () {
                HapticFeedback.lightImpact();
                Navigator.of(context).pop();
                FeedbackService.openBugReport(currentTheme: currentThemeName);
              },
            ),
            const SizedBox(height: 8),
            _buildOptionTile(
              context: context,
              theme: theme,
              icon: Icons.lightbulb_outline,
              title: 'Suggest an Improvement',
              subtitle: 'Propose a new feature, format, or visual polish',
              onTap: () {
                HapticFeedback.lightImpact();
                Navigator.of(context).pop();
                FeedbackService.openFeatureRequest();
              },
            ),
            const SizedBox(height: 8),
            _buildOptionTile(
              context: context,
              theme: theme,
              icon: Icons.code_outlined,
              title: 'GitHub Repository',
              subtitle: 'Browse source code, releases, and discussions',
              onTap: () {
                HapticFeedback.lightImpact();
                Navigator.of(context).pop();
                FeedbackService.openRepository();
              },
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionTile({
    required BuildContext context,
    required ThemeData theme,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final ambiance = isEInk ? AppAmbianceTheme.eInk : context.ambiance;
    return AmbianceSurfaceCard(
      onTap: onTap,
      showCornerDecorator: false,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      backgroundColor: isEInk
          ? EInkTokens.paperSecondary
          : ambiance.surface.secondarySurface,
      borderColor: isEInk ? EInkTokens.carbonInk : ambiance.surface.borderColor,
      ambianceOverride: ambiance,
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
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
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    color: isEInk
                        ? EInkTokens.secondaryInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right,
            size: 20,
            color: isEInk
                ? EInkTokens.carbonInk
                : theme.colorScheme.onSurface.withValues(alpha: 0.45),
          ),
        ],
      ),
    );
  }
}
