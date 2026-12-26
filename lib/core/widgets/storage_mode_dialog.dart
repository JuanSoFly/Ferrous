import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/services/saf_service.dart';

/// Target type for storage mode selection.
enum StorageTargetType {
  books,
  folder,
}

/// A theme-aware, accessible dialog for choosing between Linked and Imported storage modes.
class StorageModeDialog extends StatefulWidget {
  final StorageTargetType targetType;

  const StorageModeDialog({
    super.key,
    required this.targetType,
  });

  /// Displays the storage mode dialog and returns the selected [SafStorageMode],
  /// or null if the user cancelled.
  static Future<SafStorageMode?> show(
    BuildContext context, {
    required StorageTargetType targetType,
  }) {
    return showAmbianceDialog<SafStorageMode>(
      context: context,
      builder: (dialogContext) => StorageModeDialog(targetType: targetType),
    );
  }

  @override
  State<StorageModeDialog> createState() => _StorageModeDialogState();
}

class _StorageModeDialogState extends State<StorageModeDialog> {
  SafStorageMode _selectedMode = SafStorageMode.linked;

  bool get _isBooks => widget.targetType == StorageTargetType.books;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final title = _isBooks ? 'Add Books' : 'Add Folder';
    final subtitle = _isBooks
        ? 'Choose how to store and manage selected books:'
        : 'Choose how books in this folder should be stored and managed:';
    final primaryButtonLabel = _isBooks ? 'Select Books' : 'Choose Folder';
    final primaryIcon =
        _isBooks ? Icons.note_add_outlined : Icons.folder_open_rounded;

    return AmbianceDialogFrame(
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: ambiance.surface.secondarySurface,
              borderRadius: BorderRadius.circular(ambiance.radius.control),
              border: Border.all(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : ambiance.surface.borderColor,
                width: ambiance.surface.hairlineBorderWidth,
              ),
            ),
            child: Icon(
              _isBooks
                  ? Icons.menu_book_outlined
                  : Icons.create_new_folder_outlined,
              color:
                  isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(title)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              subtitle,
              style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                fontSize: 12.5,
                height: 1.35,
                color: isEInk
                    ? EInkTokens.secondaryInk
                    : theme.colorScheme.onSurface.withValues(alpha: 0.74),
              ),
            ),
            const SizedBox(height: 14),
            _buildOptionCard(
              context: context,
              ambiance: ambiance,
              mode: SafStorageMode.linked,
              title: _isBooks
                  ? 'Link Files (Recommended)'
                  : 'Link Folder (Recommended)',
              badge: 'ZERO EXTRA STORAGE',
              description: _isBooks
                  ? 'Read books directly from their original location on your device. Changes stay in sync and no duplicate space is used.'
                  : 'Stream books directly from this folder. Ideal for SD cards, downloads, and large libraries without duplicating files.',
            ),
            const SizedBox(height: 10),
            _buildOptionCard(
              context: context,
              ambiance: ambiance,
              mode: SafStorageMode.imported,
              title: _isBooks ? 'Import Files' : 'Import Folder',
              badge: 'PERSISTENT COPY',
              description: _isBooks
                  ? 'Copy books into Ferrous internal storage. Files stay safe in your library even if original documents are moved or deleted.'
                  : 'Copy all books from this folder into Ferrous private storage for completely independent offline access.',
            ),
          ],
        ),
      ),
      actions: [
        AmbianceActionButton(
          label: 'Cancel',
          compact: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AmbianceActionButton(
          label: primaryButtonLabel,
          icon: primaryIcon,
          isPrimary: true,
          compact: true,
          onPressed: () => Navigator.of(context).pop(_selectedMode),
        ),
      ],
    );
  }

  Widget _buildOptionCard({
    required BuildContext context,
    required AppAmbianceTheme ambiance,
    required SafStorageMode mode,
    required String title,
    required String badge,
    required String description,
  }) {
    final theme = Theme.of(context);
    final isSelected = _selectedMode == mode;
    final isEInk = ambiance.isEInk;
    final primary = isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

    return AmbianceSurfaceCard(
      isSelected: isSelected,
      padding: const EdgeInsets.all(12),
      onTap: () {
        if (_selectedMode != mode) {
          HapticFeedback.selectionClick();
          setState(() => _selectedMode = mode);
        }
      },
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 10, left: 2),
            child: AnimatedContainer(
              duration: ambiance.motion.effectiveDuration(
                context,
                ambiance.motion.microDuration,
              ),
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? primary : Colors.transparent,
                border: Border.all(
                  color: isSelected ? primary : ambiance.surface.borderColor,
                  width: 1.5,
                ),
              ),
              child: isSelected
                  ? Center(
                      child: SizedBox(
                        width: 8,
                        height: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isEInk
                                ? EInkTokens.paperSurface
                                : theme.colorScheme.onPrimary,
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: (theme.textTheme.titleSmall ?? const TextStyle())
                      .copyWith(
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    fontSize: 14,
                    color: isEInk ? EInkTokens.carbonInk : null,
                  ),
                ),
                const SizedBox(height: 5),
                AmbianceBadge(
                  label: badge,
                  isHighlighted: isSelected,
                  compact: true,
                ),
                const SizedBox(height: 6),
                Text(
                  description,
                  style: (theme.textTheme.bodySmall ?? const TextStyle())
                      .copyWith(
                    fontSize: 11.5,
                    height: 1.35,
                    color: isEInk
                        ? (isSelected
                            ? EInkTokens.carbonInk
                            : EInkTokens.secondaryInk)
                        : theme.colorScheme.onSurface.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
