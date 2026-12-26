import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';

/// Shows a themed dialog to add one or multiple books to a collection.
Future<void> showAddToCollectionDialog(
  BuildContext context, {
  required Iterable<String> bookIds,
  VoidCallback? onCompleted,
}) async {
  final idList = bookIds.toList();
  if (idList.isEmpty) return;

  final collectionRepo = context.read<CollectionRepository>();
  final collections = collectionRepo.getAllCollections();
  final ambiance = context.ambiance;

  // Case 1: No collections created yet -> prompt immediately to create one!
  if (collections.isEmpty) {
    final name = await promptCreateCollection(context, isEInk: ambiance.isEInk);
    if (name != null && name.trim().isNotEmpty && context.mounted) {
      final newCol = await collectionRepo.createCollection(name.trim());
      await collectionRepo.addBooksToCollection(newCol.id, idList);
      if (context.mounted) {
        final message = idList.length == 1
            ? 'Added to "${newCol.name}"'
            : 'Added ${idList.length} books to "${newCol.name}"';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
        onCompleted?.call();
      }
    }
    return;
  }

  // Case 2: Collections already exist -> show themed picker with `+` icon.
  await showAmbianceDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final dialogAmbiance = dialogContext.ambiance;
      final isEInk = dialogAmbiance.isEInk;

      return AmbianceDialogFrame(
        title: Row(
          children: [
            const Expanded(child: Text('Add to Collection')),
            IconButton(
              icon: const Icon(Icons.add),
              tooltip: 'New Collection',
              onPressed: () async {
                final name = await promptCreateCollection(
                  context,
                  isEInk: isEInk,
                );
                if (name != null &&
                    name.trim().isNotEmpty &&
                    context.mounted) {
                  final newCol =
                      await collectionRepo.createCollection(name.trim());
                  final added = await collectionRepo.addBooksToCollection(
                    newCol.id,
                    idList,
                  );
                  if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                  if (context.mounted) {
                    final message = idList.length == 1
                        ? 'Added to "${newCol.name}"'
                        : 'Added $added books to "${newCol.name}"';
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(message)));
                    onCompleted?.call();
                  }
                }
              },
            ),
          ],
        ),
        contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: collections.length,
            separatorBuilder: (_, __) => const AmbianceDivider(),
            itemBuilder: (context, index) {
              final collection = collections[index];
              final allContained =
                  idList.every((id) => collection.bookIds.contains(id));
              final anyContained =
                  idList.any((id) => collection.bookIds.contains(id));
              final isPartiallyContained = anyContained && !allContained;

              return ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                dense: true,
                leading: isPartiallyContained
                    ? Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: dialogAmbiance.surface.secondarySurface,
                          borderRadius: BorderRadius.circular(
                            isEInk ? 2 : 11,
                          ),
                          border: Border.all(
                            color: isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.primary,
                            width: 1.5,
                          ),
                        ),
                        child: Center(
                          child: Container(
                            width: 8,
                            height: 2,
                            color: isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.primary,
                          ),
                        ),
                      )
                    : AmbianceSelectionCheckbox(
                        isSelected: allContained,
                        ambianceOverride: dialogAmbiance,
                      ),
                title: Text(
                  collection.name,
                  style: TextStyle(
                    fontWeight: allContained ? FontWeight.bold : FontWeight.w500,
                    color: isEInk ? EInkTokens.carbonInk : null,
                  ),
                ),
                subtitle: Text(
                  '${collection.bookIds.length} ${collection.bookIds.length == 1 ? 'book' : 'books'}',
                  style: (theme.textTheme.bodySmall ?? const TextStyle())
                      .copyWith(
                    fontSize: 11,
                    color: isEInk
                        ? EInkTokens.secondaryInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
                onTap: () async {
                  final added = await collectionRepo.addBooksToCollection(
                    collection.id,
                    idList,
                  );
                  if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                  if (context.mounted) {
                    final message = added > 0
                        ? (idList.length == 1
                            ? 'Added to "${collection.name}"'
                            : 'Added $added books to "${collection.name}"')
                        : 'Already in "${collection.name}"';
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(message)));
                    onCompleted?.call();
                  }
                },
              );
            },
          ),
        ),
        actions: [
          AmbianceActionButton(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      );
    },
  );
}

/// Displays a themed inline prompt dialog to create a new collection.
///
/// Owns its [TextEditingController] inside a [StatefulWidget] so disposal
/// happens strictly after the animated route unmounts (avoiding use-after-dispose
/// during reverse exit transitions on animated themes).
Future<String?> promptCreateCollection(
  BuildContext context, {
  required bool isEInk,
}) {
  return showAmbianceDialog<String>(
    context: context,
    builder: (_) => const _CreateCollectionDialog(),
  );
}

class _CreateCollectionDialog extends StatefulWidget {
  const _CreateCollectionDialog();

  @override
  State<_CreateCollectionDialog> createState() =>
      _CreateCollectionDialogState();
}

class _CreateCollectionDialogState extends State<_CreateCollectionDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isNotEmpty) {
      Navigator.of(context).pop(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AmbianceDialogFrame(
      title: const Text('New Collection'),
      content: TextField(
        controller: _controller,
        decoration: const InputDecoration(labelText: 'Collection Name'),
        autofocus: true,
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        AmbianceActionButton(
          label: 'Cancel',
          compact: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AmbianceActionButton(
          label: 'Create',
          icon: Icons.check,
          isPrimary: true,
          compact: true,
          onPressed: _submit,
        ),
      ],
    );
  }
}
