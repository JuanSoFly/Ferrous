import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/library_location.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';

class RemoveLocationDecision {
  final bool confirmed;
  final bool removeAssociatedBooks;

  const RemoveLocationDecision({
    required this.confirmed,
    required this.removeAssociatedBooks,
  });
}

class RemoveLocationDialog extends StatefulWidget {
  final LibraryLocation location;

  const RemoveLocationDialog({
    super.key,
    required this.location,
  });

  static Future<RemoveLocationDecision?> show(
    BuildContext context,
    LibraryLocation location,
  ) {
    return showAmbianceDialog<RemoveLocationDecision>(
      context: context,
      builder: (context) => RemoveLocationDialog(location: location),
    );
  }

  @override
  State<RemoveLocationDialog> createState() => _RemoveLocationDialogState();
}

class _RemoveLocationDialogState extends State<RemoveLocationDialog> {
  late bool _removeAssociatedBooks;

  @override
  void initState() {
    super.initState();
    _removeAssociatedBooks = widget.location.bookCount > 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bookCount = widget.location.bookCount;

    return AmbianceDialogFrame(
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: isEInk
                  ? EInkTokens.paperSecondary
                  : theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(ambiance.radius.control),
              border: Border.all(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.error.withValues(alpha: 0.35),
                width: ambiance.surface.hairlineBorderWidth,
              ),
            ),
            child: Icon(
              Icons.delete_outline_rounded,
              color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.error,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(child: Text('Remove Folder')),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              TextSpan(
                text: 'Are you sure you want to remove ',
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                  color: isEInk
                      ? EInkTokens.secondaryInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.78),
                ),
                children: [
                  TextSpan(
                    text: widget.location.displayName,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                  const TextSpan(text: ' from your library locations?'),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ambiance.surface.secondarySurface,
                borderRadius: BorderRadius.circular(ambiance.radius.control),
                border: Border.all(
                  color: ambiance.surface.borderColor,
                  width: ambiance.surface.hairlineBorderWidth,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_outlined,
                    size: 18,
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.location.readablePath,
                      style: TextStyle(
                        fontSize: 12,
                        color: isEInk
                            ? EInkTokens.secondaryInk
                            : theme.colorScheme.onSurface
                                .withValues(alpha: 0.72),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            if (bookCount > 0) ...[
              const SizedBox(height: 16),
              AmbianceSurfaceCard(
                showCornerDecorator: false,
                padding: const EdgeInsets.all(12),
                isSelected: _removeAssociatedBooks,
                borderColor: _removeAssociatedBooks
                    ? (isEInk
                        ? EInkTokens.carbonInk
                        : theme.colorScheme.error.withValues(alpha: 0.55))
                    : ambiance.surface.borderColor,
                onTap: () => setState(
                  () => _removeAssociatedBooks = !_removeAssociatedBooks,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: AmbianceSelectionCheckbox(
                        isSelected: _removeAssociatedBooks,
                        ambianceOverride: ambiance,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Also delete $bookCount book${bookCount == 1 ? '' : 's'} from library',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13.5,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _removeAssociatedBooks
                                ? 'Removes reading history, progress, and entries for these books.'
                                : 'Books will remain listed in your library, but may become unreadable if permission is revoked.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: isEInk
                                  ? EInkTokens.secondaryInk
                                  : theme.colorScheme.onSurface
                                      .withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
          label: 'Remove',
          icon: Icons.delete_outline_rounded,
          isPrimary: true,
          isDestructive: true,
          compact: true,
          onPressed: () {
            Navigator.of(context).pop(
              RemoveLocationDecision(
                confirmed: true,
                removeAssociatedBooks: _removeAssociatedBooks,
              ),
            );
          },
        ),
      ],
    );
  }
}
