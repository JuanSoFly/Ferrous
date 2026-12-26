import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/collection.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/core/widgets/delete_book_dialog.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/data/repositories/collection_repository.dart';
import 'package:ferrous/features/library/widgets/book_cover.dart';
import 'package:ferrous/features/reader/reader_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class CollectionDetailScreen extends StatefulWidget {
  final Collection collection;

  const CollectionDetailScreen({super.key, required this.collection});

  @override
  State<CollectionDetailScreen> createState() => _CollectionDetailScreenState();
}

class _CollectionDetailScreenState extends State<CollectionDetailScreen> {
  @override
  Widget build(BuildContext context) {
    final bookRepo = context.read<BookRepository>();
    final collection =
        context.watch<CollectionRepository>().getCollection(widget.collection.id) ??
            widget.collection;
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bool sharp = isEInk || ambiance.appTheme == AppTheme.console;

    final books = collection.bookIds
        .map((id) => bookRepo.getBook(id))
        .whereType<Book>()
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(collection.name),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(
            isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          ),
          child: Divider(
            height: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
            thickness: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
            color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
          ),
        ),
      ),
      body: AmbianceViewportBackdrop(
        child: books.isEmpty
            ? Center(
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
                          Icons.collections_bookmark_outlined,
                          size: 38,
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'No books in this collection',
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
                        'Long-press any book in your library and select "Add to Collection" to add books here.',
                        textAlign: TextAlign.center,
                        style: (theme.textTheme.bodyMedium ?? const TextStyle())
                            .copyWith(
                          color: isEInk
                              ? EInkTokens.secondaryInk
                              : theme.colorScheme.onSurface
                                  .withValues(alpha: 0.72),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : ListView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                children: [
                  AmbianceInsetGroup(
                    children: books.map((book) {
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        leading: BookCoverSmall(book: book),
                        title: Text(
                          book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight:
                                isEInk ? FontWeight.w700 : FontWeight.w600,
                            fontSize: 15,
                            color: isEInk ? EInkTokens.carbonInk : null,
                          ),
                        ),
                        subtitle: Text(
                          book.author.isNotEmpty
                              ? book.author
                              : 'Unknown Author',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: isEInk
                                ? EInkTokens.secondaryInk
                                : theme.colorScheme.onSurface
                                    .withValues(alpha: 0.7),
                          ),
                        ),
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Book options',
                          color: ambiance.surface.primarySurface,
                          surfaceTintColor: Colors.transparent,
                          elevation: isEInk ? 0 : 4,
                          shape: AmbiancePopupShape.fromAmbiance(ambiance),
                          icon: Icon(
                            Icons.more_vert,
                            size: 20,
                            color: isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.onSurface
                                    .withValues(alpha: 0.72),
                          ),
                          onSelected: (value) async {
                            if (value == 'remove') {
                              await context
                                  .read<CollectionRepository>()
                                  .removeBookFromCollection(
                                    collection.id,
                                    book.id,
                                  );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Removed "${book.title}" from ${collection.name}',
                                    ),
                                  ),
                                );
                              }
                            } else if (value == 'delete') {
                              await _confirmAndDeleteBook(context, book);
                            }
                          },
                          itemBuilder: (ctx) => const <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              value: 'remove',
                              padding: EdgeInsets.zero,
                              child: AmbiancePopupItem(
                                icon: Icons.remove_circle_outline,
                                label: 'Remove from collection',
                              ),
                            ),
                            AmbiancePopupDivider(),
                            PopupMenuItem<String>(
                              value: 'delete',
                              padding: EdgeInsets.zero,
                              child: AmbiancePopupItem(
                                icon: Icons.delete_outline,
                                label: 'Delete book',
                                isDestructive: true,
                              ),
                            ),
                          ],
                        ),
                        onLongPress: () {
                          HapticFeedback.lightImpact();
                          _confirmAndDeleteBook(context, book);
                        },
                        onTap: () {
                          HapticFeedback.selectionClick();
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => ReaderScreen(book: book),
                            ),
                          );
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
      ),
    );
  }

  Future<void> _confirmAndDeleteBook(BuildContext context, Book book) async {
    final result = await showDeleteBookDialog(
      context: context,
      book: book,
    );

    if (result != null && result.confirmed && context.mounted) {
      final bookRepo = context.read<BookRepository>();
      final collectionRepo = context.read<CollectionRepository>();
      final annotationRepo = context.read<AnnotationRepository>();

      await collectionRepo.removeBookFromAllCollections(book.id);
      await annotationRepo.deleteAnnotationsForBook(book.id);
      await bookRepo.deleteBook(
        book.id,
        deleteFile: result.deletePhysicalFile,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Deleted "${book.title}" from library'),
            action: SnackBarAction(
              label: 'Dismiss',
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
              },
            ),
          ),
        );
      }
    }
  }
}
