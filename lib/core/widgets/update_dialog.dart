import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/services/update_service.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';

/// Shows themed update dialog and returns true if user chose to update.
Future<bool> showUpdateDialog(
  BuildContext context,
  UpdateInfo updateInfo,
) async {
  final result = await showAmbianceDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _UpdateDialog(updateInfo: updateInfo),
  );
  return result ?? false;
}

class _UpdateDialog extends StatelessWidget {
  final UpdateInfo updateInfo;

  const _UpdateDialog({required this.updateInfo});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;

    return AmbianceDialogFrame(
      title: Row(
        children: [
          Icon(
            Icons.system_update,
            color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
          ),
          const SizedBox(width: 12),
          const Expanded(child: Text('Update Available')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _VersionRow(
            label: 'Current version',
            version: updateInfo.currentVersion,
          ),
          const SizedBox(height: 8),
          _VersionRow(
            label: 'New version',
            version: updateInfo.latestVersion,
            highlight: true,
          ),
          const SizedBox(height: 16),
          Text(
            'A new version of Ferrous is available. Update now to get the latest features and improvements.',
            style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
              color: isEInk
                  ? EInkTokens.secondaryInk
                  : theme.colorScheme.onSurface.withValues(alpha: 0.74),
            ),
          ),
        ],
      ),
      actions: [
        AmbianceActionButton(
          label: 'Later',
          compact: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        AmbianceActionButton(
          label: 'Update',
          icon: Icons.download,
          isPrimary: true,
          compact: true,
          onPressed: () async {
            final url = updateInfo.downloadUrl.isNotEmpty
                ? updateInfo.downloadUrl
                : updateInfo.htmlUrl;

            if (await canLaunchUrl(Uri.parse(url))) {
              await launchUrl(
                Uri.parse(url),
                mode: LaunchMode.externalApplication,
              );
            }
            if (context.mounted) {
              Navigator.of(context).pop(true);
            }
          },
        ),
      ],
    );
  }
}

class _VersionRow extends StatelessWidget {
  final String label;
  final String version;
  final bool highlight;

  const _VersionRow({
    required this.label,
    required this.version,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
            color: ambiance.isEInk
                ? EInkTokens.secondaryInk
                : theme.colorScheme.onSurface.withValues(alpha: 0.72),
          ),
        ),
        AmbianceBadge(
          label: 'v$version',
          isHighlighted: highlight,
        ),
      ],
    );
  }
}
