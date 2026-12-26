import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/collection.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/add_to_collection_dialog.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/features/collections/collection_detail_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class CollectionsTab extends StatelessWidget {
  const CollectionsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final collectionRepo = context.watch<CollectionRepository>();
    final collections = collectionRepo.getAllCollections();
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bool sharp = isEInk || ambiance.appTheme == AppTheme.console;

    if (collections.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isEInk
                      ? EInkTokens.paperSurface
                      : ambiance.surface.secondarySurface,
                  shape: sharp ? BoxShape.rectangle : BoxShape.circle,
                  borderRadius: sharp ? BorderRadius.circular(2) : null,
                  border: Border.all(
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : ambiance.surface.borderColor,
                    width: ambiance.surface.structuralBorderWidth,
                  ),
                ),
                child: Icon(
                  Icons.shelves,
                  size: 38,
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'No collections yet',
                style: (theme.textTheme.titleMedium ?? const TextStyle())
                    .copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Organize your reading list into custom folders and series.',
                textAlign: TextAlign.center,
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                  color: isEInk
                      ? EInkTokens.secondaryInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 20),
              AmbianceActionButton(
                label: 'Create Collection',
                icon: Icons.add,
                isPrimary: true,
                onPressed: () => _showCreateDialog(context),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${collections.length} ${collections.length == 1 ? 'collection' : 'collections'}',
                style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                  color: isEInk
                      ? EInkTokens.secondaryInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.68),
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              AmbianceActionButton(
                label: 'New Collection',
                icon: Icons.add,
                isPrimary: isEInk,
                compact: true,
                onPressed: () {
                  HapticFeedback.lightImpact();
                  _showCreateDialog(context);
                },
              ),
            ],
          ),
        ),
        AmbianceInsetGroup(
          children: collections.map((collection) {
            return ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              leading: Container(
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
                  Icons.folder_outlined,
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.primary,
                  size: 20,
                ),
              ),
              title: Text(
                collection.name,
                style: TextStyle(
                  fontWeight: isEInk ? FontWeight.w700 : FontWeight.w600,
                  fontSize: 15,
                  color: isEInk ? EInkTokens.carbonInk : null,
                ),
              ),
              subtitle: Text(
                '${collection.bookIds.length} ${collection.bookIds.length == 1 ? 'book' : 'books'}',
                style: TextStyle(
                  fontSize: 12,
                  color: isEInk
                      ? EInkTokens.secondaryInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.68),
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      size: 20,
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                    tooltip: 'Delete Collection',
                    onPressed: () => _confirmDelete(context, collection),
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
              onTap: () {
                HapticFeedback.selectionClick();
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) =>
                        CollectionDetailScreen(collection: collection),
                  ),
                );
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  Future<void> _showCreateDialog(BuildContext context) async {
    final name = await promptCreateCollection(
      context,
      isEInk: context.ambiance.isEInk,
    );
    if (name != null && name.isNotEmpty && context.mounted) {
      context.read<CollectionRepository>().createCollection(name);
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    Collection collection,
  ) async {
    final confirmed = await showAmbianceDialog<bool>(
      context: context,
      builder: (dialogCtx) => AmbianceDialogFrame(
        title: const Text('Delete Collection?'),
        content: Text(
          'Delete "${collection.name}"? Books inside will remain in your library.',
        ),
        actions: [
          AmbianceActionButton(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(dialogCtx, false),
          ),
          AmbianceActionButton(
            label: 'Delete',
            icon: Icons.delete_outline,
            isPrimary: true,
            isDestructive: true,
            compact: true,
            onPressed: () => Navigator.pop(dialogCtx, true),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      context.read<CollectionRepository>().deleteCollection(collection.id);
    }
  }
}
