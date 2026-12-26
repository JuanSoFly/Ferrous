import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';

/// Result returned by [showDeleteBookDialog].
class DeleteBookResult {
  final bool confirmed;
  final bool deletePhysicalFile;

  const DeleteBookResult({
    required this.confirmed,
    this.deletePhysicalFile = false,
  });
}

/// Shows a themed confirmation dialog for deleting a book.
Future<DeleteBookResult?> showDeleteBookDialog({
  required BuildContext context,
  required Book book,
}) {
  final hasLocalFile = book.filePath.isNotEmpty;
  bool deletePhysicalFile =
      book.sourceType == BookSourceType.imported && hasLocalFile;

  return showAmbianceDialog<DeleteBookResult>(
    context: context,
    builder: (dialogCtx) {
      final theme = Theme.of(dialogCtx);
      final ambiance = dialogCtx.ambiance;
      final isEInk = ambiance.isEInk;

      return StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          return AmbianceDialogFrame(
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: isEInk
                        ? EInkTokens.paperSecondary
                        : theme.colorScheme.errorContainer,
                    borderRadius:
                        BorderRadius.circular(ambiance.radius.control),
                    border: Border.all(
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.error.withValues(alpha: 0.35),
                      width: ambiance.surface.hairlineBorderWidth,
                    ),
                  ),
                  child: Icon(
                    Icons.delete_outline,
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.error,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(child: Text('Delete Book')),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RichText(
                  text: TextSpan(
                    style: (theme.textTheme.bodyMedium ?? const TextStyle())
                        .copyWith(
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.onSurface,
                      height: 1.4,
                    ),
                    children: [
                      const TextSpan(text: 'Are you sure you want to delete '),
                      TextSpan(
                        text: '"${book.title}"',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const TextSpan(text: ' from your library?'),
                    ],
                  ),
                ),
                if (hasLocalFile) ...[
                  const SizedBox(height: 16),
                  InkWell(
                    onTap: () => setDialogState(
                      () => deletePhysicalFile = !deletePhysicalFile,
                    ),
                    borderRadius:
                        BorderRadius.circular(ambiance.radius.control),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4.0),
                      child: Row(
                        children: [
                          AmbianceSelectionCheckbox(
                            isSelected: deletePhysicalFile,
                            ambianceOverride: ambiance,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Also delete file from device',
                                  style: (theme.textTheme.bodyMedium ??
                                          const TextStyle())
                                      .copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  book.sourceType == BookSourceType.imported
                                      ? 'Frees up space in app storage'
                                      : 'Permanently deletes source file',
                                  style: (theme.textTheme.bodySmall ??
                                          const TextStyle())
                                      .copyWith(
                                    color: isEInk
                                        ? EInkTokens.secondaryInk
                                        : theme.colorScheme.onSurface
                                            .withValues(alpha: 0.68),
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else if (book.sourceType == BookSourceType.linked) ...[
                  const SizedBox(height: 12),
                  Text(
                    'The book will be removed from Ferrous. Your original file in the linked folder will remain untouched.',
                    style: (theme.textTheme.bodySmall ?? const TextStyle())
                        .copyWith(
                      color: isEInk
                          ? EInkTokens.secondaryInk
                          : theme.colorScheme.onSurface.withValues(alpha: 0.68),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              AmbianceActionButton(
                label: 'Cancel',
                compact: true,
                onPressed: () => Navigator.of(dialogCtx).pop(
                  const DeleteBookResult(confirmed: false),
                ),
              ),
              AmbianceActionButton(
                label: 'Delete',
                icon: Icons.delete_outline,
                isPrimary: true,
                isDestructive: true,
                compact: true,
                onPressed: () => Navigator.of(dialogCtx).pop(
                  DeleteBookResult(
                    confirmed: true,
                    deletePhysicalFile: deletePhysicalFile,
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );
}
