import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/app_constants.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/library_location.dart';
import 'package:ferrous/core/widgets/delete_book_dialog.dart';
import 'package:ferrous/core/widgets/add_to_collection_dialog.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_action_helper.dart';
import 'package:ferrous/features/library/library_state.dart';
import 'package:ferrous/features/library/widgets/book_cover.dart';
import 'package:ferrous/features/library/widgets/kindle_book_action_sheet.dart';
import 'package:ferrous/features/reader/reader_screen.dart';
import 'package:ferrous/features/reader/split_reader_screen.dart';

/// Central action handler for all book view items to guarantee 100% feature
/// parity across all 8 view modes (tap, split mode, long-press, more options).
class BookItemActionHandler {
  BookItemActionHandler._();

  static void handleTap(BuildContext context, Book book, LibraryController controller) {
    final state = context.read<LibraryState>();
    if (state.isSelectionMode) {
      HapticFeedback.selectionClick();
      controller.toggleBookSelection(book.id);
      return;
    }

    final hasPendingSplit = state.splitPendingBook != null;
    final isSplitPendingBook = state.splitPendingBook?.id == book.id;

    if (hasPendingSplit && !isSplitPendingBook) {
      final leftBook = state.splitPendingBook!;
      controller.clearSplitPending();
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => SplitReaderScreen(
            leftBook: leftBook,
            rightBook: book,
          ),
        ),
      ).then((_) {
        if (!context.mounted) return;
        controller.loadBooks();
      });
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => ReaderScreen(book: book),
        ),
      ).then((_) {
        if (!context.mounted) return;
        controller.loadBooks();
      });
    }
  }

  static void handleLongPress(BuildContext context, Book book, LibraryController controller) {
    final state = context.read<LibraryState>();
    if (!state.isSelectionMode) {
      HapticFeedback.mediumImpact();
      controller.enterSelectionMode(book.id);
    } else {
      HapticFeedback.selectionClick();
      controller.toggleBookSelection(book.id);
    }
  }

  static void showBookOptionsMenu(BuildContext context, Book book, LibraryController controller) {
    HapticFeedback.lightImpact();
    final currentTheme = context.read<AppTheme>();
    final isEInk = currentTheme == AppTheme.eInk;
    bool bubbleModeEnabled = false;
    try {
      bubbleModeEnabled = context.read<BubbleSettingsController>().bubbleModeEnabled;
    } catch (_) {}

    if (isEInk) {
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Dismiss',
        barrierColor: Colors.transparent,
        transitionDuration: Duration.zero,
        pageBuilder: (ctx, anim1, anim2) {
          return Stack(
            children: [
              // Subtle monochrome halftone dot pattern overlay
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => Navigator.pop(ctx),
                  child: const RepaintBoundary(
                    child: CustomPaint(
                      painter: HalftoneScrimPainter(),
                    ),
                  ),
                ),
              ),
              // Sharp Kindle Dialog Box
              Material(
                color: Colors.transparent,
                child: KindleBookActionSheet(
                  book: book,
                  onOpenInBubble: bubbleModeEnabled
                      ? () {
                          Navigator.pop(ctx);
                          BubbleActionHelper.openFromLibrary(context, book);
                        }
                      : null,
                  onSplitView: () {
                    Navigator.pop(ctx);
                    controller.setSplitPendingBook(book);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Tap another book to open in split view')),
                    );
                  },
                  onAddToCollection: () {
                    Navigator.pop(ctx);
                    showAddToCollectionDialog(context, bookIds: [book.id]);
                  },
                  onDeleteBook: () {
                    Navigator.pop(ctx);
                    _confirmDeleteBook(context, book, controller);
                  },
                  onCancel: () => Navigator.pop(ctx),
                ),
              ),
            ],
          );
        },
      );
      return;
    }

    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      elevation: 4,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (BuildContext ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (book.author.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        book.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              if (bubbleModeEnabled)
                ListTile(
                  leading: const Icon(Icons.picture_in_picture_alt_outlined),
                  title: const Text('Open in Bubble'),
                  onTap: () {
                    Navigator.pop(ctx);
                    BubbleActionHelper.openFromLibrary(context, book);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.vertical_split_outlined),
                title: const Text('Open in Split View'),
                onTap: () {
                  Navigator.pop(ctx);
                  controller.setSplitPendingBook(book);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Tap another book to open in split view')),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.bookmark_add_outlined),
                title: const Text('Add to Collection'),
                onTap: () {
                  Navigator.pop(ctx);
                  showAddToCollectionDialog(context, bookIds: [book.id]);
                },
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                title: Text(
                  'Delete Book',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmDeleteBook(context, book, controller);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  static Future<void> _confirmDeleteBook(BuildContext context, Book book, LibraryController controller) async {
    final result = await showDeleteBookDialog(
      context: context,
      book: book,
    );

    if (result != null && result.confirmed && context.mounted) {
      await controller.deleteBook(book.id, deleteFile: result.deletePhysicalFile);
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

  static String formatDate(DateTime dt, {DateTime? now}) {
    final reference = now ?? DateTime.now();
    final difference = reference.difference(dt);
    if (difference.inDays == 0 && dt.day == reference.day) {
      return 'Today';
    } else if (difference.inDays <= 1 && (reference.day - dt.day == 1 || difference.inDays == 1)) {
      return 'Yesterday';
    } else if (difference.inDays >= 0 && difference.inDays < 7) {
      return '${difference.inDays}d ago';
    } else {
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
    }
  }
}

bool _resolveIsEInk(BuildContext context, bool? override) {
  if (override != null) return override;
  try {
    return context.select<AppTheme?, bool>((t) => t == AppTheme.eInk);
  } catch (_) {
    return false;
  }
}

Widget _buildFormatBadge(BuildContext context, String format, {required bool isEInk}) {
  final theme = Theme.of(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: isEInk ? Colors.transparent : theme.colorScheme.primary.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(isEInk ? 2 : 4),
      border: isEInk ? Border.all(color: const Color(0xFF1A1A18), width: 1.0) : null,
    ),
    child: Text(
      format.toUpperCase(),
      style: TextStyle(
        fontSize: 9,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.5,
        color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
      ),
    ),
  );
}

Widget _buildCoverProgressBar(BuildContext context, double progress, {required bool isEInk, double height = 4.0}) {
  final theme = Theme.of(context);
  return Container(
    height: height,
    width: double.infinity,
    decoration: BoxDecoration(
      color: isEInk ? const Color(0xFFEAE6DF) : theme.colorScheme.primary.withValues(alpha: 0.2),
      border: isEInk ? const Border(top: BorderSide(color: Color(0xFF1A1A18), width: 1.0)) : null,
    ),
    child: Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: progress.clamp(0.0, 1.0),
        child: Container(
          decoration: BoxDecoration(
            color: isEInk ? const Color(0xFF1A1A18) : null,
            borderRadius: isEInk ? BorderRadius.zero : const BorderRadius.horizontal(right: Radius.circular(2)),
            gradient: isEInk
                ? null
                : LinearGradient(
                    colors: [theme.colorScheme.primary, theme.colorScheme.secondary],
                  ),
          ),
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// 1. Extra Large Icons Card
// ---------------------------------------------------------------------------
class BookExtraLargeCard extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookExtraLargeCard({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Card(
      clipBehavior: Clip.antiAlias,
      color: effectiveEInk ? const Color(0xFFE0DCD3) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.lg),
        side: effectiveEInk ? const BorderSide(color: Color(0xFF9E9A90), width: 1.0) : BorderSide.none,
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.bottomCenter,
                children: [
                  BookCover(
                    book: book,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    isEInk: effectiveEInk,
                  ),
                  if (book.progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildCoverProgressBar(context, book.progress, isEInk: effectiveEInk, height: 5),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          book.title,
                          style: (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.2,
                            color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      InkWell(
                        onTap: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                        borderRadius: BorderRadius.circular(16),
                        child: Padding(
                          padding: const EdgeInsets.all(4.0),
                          child: Icon(
                            Icons.more_vert,
                            size: 20,
                            color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    book.author.isNotEmpty ? book.author : 'Unknown Author',
                    style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                      color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                      fontSize: 13,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                LibraryLocation.formatBytes(book.safeFileSize),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (book.progress > 0) ...[
                        const SizedBox(width: 8),
                        Text(
                          "${(book.progress * 100).toInt()}% read",
                          style: TextStyle(
                            fontSize: 12,
                            color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Large Icons Card (Standard Default)
// ---------------------------------------------------------------------------
class BookLargeCard extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookLargeCard({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Card(
      clipBehavior: Clip.antiAlias,
      color: effectiveEInk ? const Color(0xFFE0DCD3) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : 16),
        side: effectiveEInk ? const BorderSide(color: Color(0xFF9E9A90), width: 1.0) : BorderSide.none,
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.bottomCenter,
                children: [
                  BookCover(
                    book: book,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    isEInk: effectiveEInk,
                  ),
                  if (book.progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildCoverProgressBar(context, book.progress, isEInk: effectiveEInk, height: 4),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          book.title,
                          style: (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.1,
                            color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      InkWell(
                        onTap: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                        borderRadius: BorderRadius.circular(16),
                        child: Padding(
                          padding: const EdgeInsets.all(4.0),
                          child: Icon(
                            Icons.more_vert,
                            size: 18,
                            color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    book.author,
                    style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                      color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                      if (book.progress > 0)
                        Flexible(
                          child: Text(
                            "${(book.progress * 100).toInt()}% read",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Medium Icons Card
// ---------------------------------------------------------------------------
class BookMediumCard extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookMediumCard({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Card(
      clipBehavior: Clip.antiAlias,
      color: effectiveEInk ? const Color(0xFFE0DCD3) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.md),
        side: effectiveEInk ? const BorderSide(color: Color(0xFF9E9A90), width: 1.0) : BorderSide.none,
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.bottomCenter,
                children: [
                  BookCover(
                    book: book,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    isEInk: effectiveEInk,
                  ),
                  if (book.progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildCoverProgressBar(context, book.progress, isEInk: effectiveEInk, height: 3),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(7.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    book.title,
                    style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      height: 1.15,
                      color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    book.author.isNotEmpty ? book.author : 'Unknown',
                    style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                      color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                      fontSize: 10,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                      if (book.progress > 0)
                        Flexible(
                          child: Text(
                            "${(book.progress * 100).toInt()}%",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9,
                              color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. Small Icons Card
// ---------------------------------------------------------------------------
class BookSmallCard extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookSmallCard({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Card(
      clipBehavior: Clip.antiAlias,
      color: effectiveEInk ? const Color(0xFFE0DCD3) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.sm),
        side: effectiveEInk ? const BorderSide(color: Color(0xFF9E9A90), width: 1.0) : BorderSide.none,
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.bottomCenter,
                children: [
                  BookCover(
                    book: book,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    isEInk: effectiveEInk,
                  ),
                  if (book.progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildCoverProgressBar(context, book.progress, isEInk: effectiveEInk, height: 2.5),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
              child: Text(
                book.title,
                style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                  color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 5. List Item
// ---------------------------------------------------------------------------
class BookListItem extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookListItem({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Container(
      decoration: BoxDecoration(
        color: effectiveEInk ? const Color(0xFFE0DCD3) : theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.md),
        border: Border.all(
          color: effectiveEInk ? const Color(0xFF9E9A90) : theme.colorScheme.outlineVariant.withValues(alpha: 0.15),
          width: 1.0,
        ),
      ),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              effectiveEInk
                  ? BookCover(
                      book: book,
                      height: 48,
                      width: 34,
                      fit: BoxFit.cover,
                      isEInk: true,
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: BookCover(
                        book: book,
                        height: 48,
                        width: 34,
                        fit: BoxFit.cover,
                        isEInk: false,
                      ),
                    ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      book.title,
                      style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      book.author.isNotEmpty ? book.author : 'Unknown Author',
                      style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                        color: effectiveEInk
                            ? const Color(0xFF3D3C38)
                            : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                        fontSize: 11,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
              if (book.progress > 0) ...[
                const SizedBox(width: 8),
                Text(
                  "${(book.progress * 100).toInt()}%",
                  style: TextStyle(
                    fontSize: 11,
                    color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(width: 4),
              IconButton(
                icon: const Icon(Icons.more_vert, size: 18),
                onPressed: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 6. Details View Header & Item
// ---------------------------------------------------------------------------
class BookDetailsHeader extends StatelessWidget {
  final bool? isEInk;

  const BookDetailsHeader({super.key, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      decoration: BoxDecoration(
        color: effectiveEInk ? const Color(0xFFE0DCD3) : theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.sm),
        border: effectiveEInk ? Border.all(color: const Color(0xFF9E9A90), width: 1.0) : null,
      ),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Text(
              'Name',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              'Format',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              'Size',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.right,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              'Read/Added',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.right,
            ),
          ),
          const SizedBox(width: 24),
        ],
      ),
    );
  }
}

class BookDetailsItem extends StatelessWidget {
  final Book book;
  final bool? isEInk;
  final DateTime? now;

  const BookDetailsItem({
    super.key,
    required this.book,
    this.isEInk,
    this.now,
  });

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);
    bool isSelectionMode = false;
    bool isSelected = false;
    try {
      final selection = context.select<LibraryState?, (bool, bool)>(
        (s) => (s?.isSelectionMode ?? false, s?.isBookSelected(book.id) ?? false),
      );
      isSelectionMode = selection.$1;
      isSelected = selection.$2;
    } catch (_) {}

    final rowBg = effectiveEInk
        ? (isSelected ? EInkTokens.halftoneHighlight : EInkTokens.paperSurface)
        : (isSelected
            ? theme.colorScheme.primary.withValues(alpha: 0.12)
            : theme.colorScheme.surfaceContainerLow);
    final rowBorderColor = effectiveEInk
        ? (isSelected ? EInkTokens.carbonInk : EInkTokens.hairlineInk)
        : (isSelected
            ? theme.colorScheme.primary
            : theme.colorScheme.outlineVariant.withValues(alpha: 0.1));

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: rowBg,
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.sm),
        border: Border.all(
          color: rowBorderColor,
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.sm),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              if (isSelectionMode) ...[
                Container(
                  key: ValueKey('details_select_checkbox_${book.id}'),
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: effectiveEInk
                        ? (isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface)
                        : (isSelected ? theme.colorScheme.primary : Colors.transparent),
                    shape: effectiveEInk ? BoxShape.rectangle : BoxShape.circle,
                    borderRadius: effectiveEInk ? BorderRadius.circular(2) : null,
                    border: Border.all(
                      color: effectiveEInk
                          ? EInkTokens.carbonInk
                          : (isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.65)),
                      width: 1.5,
                    ),
                  ),
                  child: isSelected
                      ? Icon(
                          Icons.check,
                          size: 12,
                          color: effectiveEInk
                              ? EInkTokens.paperSurface
                              : theme.colorScheme.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                flex: 5,
                child: Row(
                  children: [
                    effectiveEInk
                        ? BookCover(
                            book: book,
                            height: 36,
                            width: 26,
                            fit: BoxFit.cover,
                            isEInk: true,
                            showSelectionBadge: false,
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: BookCover(
                              book: book,
                              height: 36,
                              width: 26,
                              fit: BoxFit.cover,
                              isEInk: false,
                              showSelectionBadge: false,
                            ),
                          ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            book.title,
                            style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            book.author.isNotEmpty ? book.author : 'Unknown',
                            style: TextStyle(
                              fontSize: 10,
                              color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: Center(
                  child: _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  LibraryLocation.formatBytes(book.safeFileSize),
                  style: TextStyle(
                    fontSize: 11,
                    color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  book.hasBeenOpened
                      ? BookItemActionHandler.formatDate(book.lastOpened, now: now)
                      : 'Unread',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontStyle: book.hasBeenOpened ? FontStyle.normal : FontStyle.italic,
                    color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
              if (!isSelectionMode)
                InkWell(
                  onTap: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                  borderRadius: BorderRadius.circular(effectiveEInk ? 2 : 12),
                  child: Padding(
                    padding: const EdgeInsets.all(4.0),
                    child: Icon(
                      Icons.more_vert,
                      size: 16,
                      color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 7. Tiles Item
// ---------------------------------------------------------------------------
class BookTileItem extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookTileItem({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Card(
      clipBehavior: Clip.antiAlias,
      color: effectiveEInk ? const Color(0xFFE0DCD3) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.md),
        side: effectiveEInk ? const BorderSide(color: Color(0xFF9E9A90), width: 1.0) : BorderSide.none,
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        child: Padding(
          padding: const EdgeInsets.all(10.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              effectiveEInk
                  ? BookCover(
                      book: book,
                      height: 68,
                      width: 48,
                      fit: BoxFit.cover,
                      isEInk: true,
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.xs),
                      child: BookCover(
                        book: book,
                        height: 68,
                        width: 48,
                        fit: BoxFit.cover,
                        isEInk: false,
                      ),
                    ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      book.title,
                      style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        height: 1.15,
                        color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      book.author.isNotEmpty ? book.author : 'Unknown Author',
                      style: TextStyle(
                        fontSize: 11,
                        color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            LibraryLocation.formatBytes(book.safeFileSize),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                        if (book.progress > 0) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              "• ${(book.progress * 100).toInt()}%",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              InkWell(
                onTap: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                borderRadius: BorderRadius.circular(effectiveEInk ? 2 : 16),
                child: Padding(
                  padding: const EdgeInsets.all(4.0),
                  child: Icon(
                    Icons.more_vert,
                    size: 18,
                    color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 8. Content Item
// ---------------------------------------------------------------------------
class BookContentItem extends StatelessWidget {
  final Book book;
  final bool? isEInk;
  final DateTime? now;

  const BookContentItem({
    super.key,
    required this.book,
    this.isEInk,
    this.now,
  });

  @override
  Widget build(BuildContext context) {
    final controller = context.read<LibraryController>();
    final theme = Theme.of(context);
    final effectiveEInk = _resolveIsEInk(context, isEInk);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: effectiveEInk ? const Color(0xFFE0DCD3) : theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.lg),
        border: Border.all(
          color: effectiveEInk ? const Color(0xFF9E9A90) : theme.colorScheme.outlineVariant.withValues(alpha: 0.2),
          width: 1.0,
        ),
      ),
      child: InkWell(
        onTap: () => BookItemActionHandler.handleTap(context, book, controller),
        onLongPress: () => BookItemActionHandler.handleLongPress(context, book, controller),
        borderRadius: BorderRadius.circular(effectiveEInk ? 2 : AppRadius.lg),
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  effectiveEInk
                      ? BookCover(
                          book: book,
                          height: 96,
                          width: 68,
                          fit: BoxFit.cover,
                          isEInk: true,
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          child: BookCover(
                            book: book,
                            height: 96,
                            width: 68,
                            fit: BoxFit.cover,
                            isEInk: false,
                          ),
                        ),
                  if (book.progress > 0) ...[
                    const SizedBox(height: 4),
                    SizedBox(
                      width: 68,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(effectiveEInk ? 0 : 2),
                        child: LinearProgressIndicator(
                          value: book.progress.clamp(0.0, 1.0),
                          minHeight: 3,
                          backgroundColor: effectiveEInk ? const Color(0xFFEAE6DF) : theme.colorScheme.primary.withValues(alpha: 0.15),
                          valueColor: AlwaysStoppedAnimation(effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            book.title,
                            style: (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              letterSpacing: -0.1,
                              color: effectiveEInk ? const Color(0xFF1A1A18) : null,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        _buildFormatBadge(context, book.format, isEInk: effectiveEInk),
                        InkWell(
                          onTap: () => BookItemActionHandler.showBookOptionsMenu(context, book, controller),
                          borderRadius: BorderRadius.circular(effectiveEInk ? 2 : 16),
                          child: Padding(
                            padding: const EdgeInsets.only(left: 6.0, top: 2.0),
                            child: Icon(
                              Icons.more_vert,
                              size: 18,
                              color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      book.author.isNotEmpty ? book.author : 'Unknown Author',
                      style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                        color: effectiveEInk
                            ? const Color(0xFF3D3C38)
                            : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    if (book.progress > 0)
                      Text(
                        "${(book.progress * 100).toInt()}% read • ${book.currentPage > 0 ? 'Page ${book.currentPage}' : 'Section ${book.sectionIndex + 1}'}",
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: effectiveEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                        ),
                      )
                    else
                      Text(
                        "Not started yet",
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(Icons.sd_storage_outlined, size: 12, color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)),
                        const SizedBox(width: 4),
                        Text(
                          LibraryLocation.formatBytes(book.safeFileSize),
                          style: TextStyle(
                            fontSize: 10,
                            color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(Icons.access_time, size: 12, color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            book.hasBeenOpened
                                ? BookItemActionHandler.formatDate(book.lastOpened, now: now)
                                : 'Added ${BookItemActionHandler.formatDate(book.addedAt, now: now)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          "• ${book.sourceType == BookSourceType.linked ? 'Linked' : 'Imported'}",
                          style: TextStyle(
                            fontSize: 10,
                            color: effectiveEInk ? const Color(0xFF3D3C38) : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
