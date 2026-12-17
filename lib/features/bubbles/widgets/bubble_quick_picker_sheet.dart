import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_action_helper.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_book_avatar.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Compact Recent + Search library bottom sheet presented strictly inside the
/// bubble reading card's nested [Navigator] when the user taps the `+` head.
///
/// Enforces the 5-book soft cap by prompting via
/// [BubbleActionHelper.showReplaceCapDialog] to replace the oldest inactive
/// non-TTS bubble head before adding a 6th book.
class BubbleQuickPickerSheet extends StatefulWidget {
  const BubbleQuickPickerSheet({super.key});

  /// Opens the quick library picker inside the nearest (nested) [Navigator].
  static Future<void> show(BuildContext context) {
    AppTheme? currentTheme;
    try {
      currentTheme = context.read<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      backgroundColor: Colors.transparent,
      barrierColor:
          isEInk ? const Color(0x401A1A18) : const Color(0x66000000),
      builder: (_) => const BubbleQuickPickerSheet(),
    );
  }

  @override
  State<BubbleQuickPickerSheet> createState() => _BubbleQuickPickerSheetState();
}

class _BubbleQuickPickerSheetState extends State<BubbleQuickPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _isSubmitting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Book> _buildSortedFilteredBooks(List<Book> allBooks, String query) {
    final q = query.trim().toLowerCase();
    final List<Book> filtered;
    if (q.isEmpty) {
      filtered = List<Book>.from(allBooks);
    } else {
      filtered = allBooks.where((book) {
        return book.title.toLowerCase().contains(q) ||
            book.author.toLowerCase().contains(q) ||
            book.format.toLowerCase().contains(q);
      }).toList();
    }

    filtered.sort((a, b) {
      final openedCmp = b.lastOpened.compareTo(a.lastOpened);
      if (openedCmp != 0) return openedCmp;
      return b.addedAt.compareTo(a.addedAt);
    });
    return filtered;
  }

  Future<void> _onSelectBook(Book book) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);

    try {
      final session = context.read<BubbleSessionController>();
      HapticFeedback.selectionClick();

      // Already open in the strip: focus existing head cleanly.
      if (session.containsBook(book.id)) {
        await session.selectBook(book.id);
        if (mounted) Navigator.of(context).pop();
        return;
      }

      // Soft cap check (default 5 books): prompt to replace oldest inactive
      // non-TTS bubble head on the 6th book.
      bool replaceOldestIfFull = false;
      if (session.wouldExceedCap(book.id)) {
        final candidates = session.findReplacementCandidates(
          1,
          excludeBookIds: <String>{book.id},
        );
        final confirmed = await BubbleActionHelper.showReplaceCapDialog(
          context,
          maxCount: session.settings.maxCount,
          candidates: candidates,
        );
        if (!confirmed || !mounted) return;
        replaceOldestIfFull = true;
      }

      final result = await session.openBookInBubble(
        book,
        startExpanded: true,
        replaceOldestIfFull: replaceOldestIfFull,
        launchedFromMainApp: false,
      );

      if (!mounted) return;
      if (result.isSuccess) {
        Navigator.of(context).pop();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open book in bubble.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentTheme = context.watch<AppTheme?>();
    final isEInk = currentTheme == AppTheme.eInk;
    final bookRepo = context.watch<BookRepository>();
    final session = context.watch<BubbleSessionController>();
    final media = MediaQuery.of(context);

    final allBooks = bookRepo.getAllBooks();
    final books = _buildSortedFilteredBooks(allBooks, _query);
    final openBookIds = session.slots.map((s) => s.bookId).toSet();
    final activeBookId = session.activeBookId;

    final Color sheetBg =
        isEInk ? EInkTokens.paperSurface : theme.colorScheme.surface;
    final Color primaryText =
        isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final Color secondaryText =
        isEInk ? EInkTokens.secondaryInk : theme.colorScheme.onSurfaceVariant;
    final Color dividerColor = isEInk
        ? EInkTokens.hairlineInk
        : theme.colorScheme.outlineVariant.withValues(alpha: 0.45);
    final Color searchFill = isEInk
        ? EInkTokens.paperSecondary
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55);

    final double maxHeight = (media.size.height * 0.80).clamp(220.0, 560.0);

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: isEInk
                ? const BorderRadius.vertical(top: Radius.circular(2))
                : const BorderRadius.vertical(top: Radius.circular(20)),
            border: isEInk
                ? const Border(
                    top: BorderSide(color: EInkTokens.carbonInk, width: 1.5),
                    left: BorderSide(color: EInkTokens.carbonInk, width: 1.5),
                    right: BorderSide(color: EInkTokens.carbonInk, width: 1.5),
                  )
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 8),
              // Subtle grabber handle
              DecoratedBox(
                decoration: BoxDecoration(
                  color: isEInk
                      ? EInkTokens.hairlineInk
                      : secondaryText.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(isEInk ? 0 : 2),
                ),
                child: const SizedBox(width: 34, height: 3.5),
              ),
              // Compact header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              'Add to Bubbles',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: primaryText,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: isEInk
                                  ? EInkTokens.paperSecondary
                                  : theme.colorScheme.primaryContainer,
                              borderRadius:
                                  BorderRadius.circular(isEInk ? 2 : 10),
                              border: isEInk
                                  ? Border.all(
                                      color: EInkTokens.carbonInk,
                                      width: 1,
                                    )
                                  : null,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              child: Text(
                                '${session.slotCount}/${session.settings.maxCount}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: isEInk
                                      ? EInkTokens.carbonInk
                                      : theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close_rounded, size: 20, color: primaryText),
                      tooltip: 'Close',
                      constraints: const BoxConstraints(
                        minWidth: 38,
                        minHeight: 38,
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              // Search input
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _query = value),
                  textInputAction: TextInputAction.search,
                  style: TextStyle(fontSize: 14, color: primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: searchFill,
                    hintText: 'Search books, comics, authors...',
                    hintStyle: TextStyle(
                      fontSize: 13.5,
                      color: secondaryText,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 19,
                      color: secondaryText,
                    ),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 38,
                      minHeight: 38,
                    ),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: secondaryText,
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 36,
                              minHeight: 36,
                            ),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                          ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(isEInk ? 2 : 12),
                      borderSide: isEInk
                          ? const BorderSide(
                              color: EInkTokens.carbonInk,
                              width: 1.25,
                            )
                          : BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(isEInk ? 2 : 12),
                      borderSide: isEInk
                          ? const BorderSide(
                              color: EInkTokens.carbonInk,
                              width: 1.25,
                            )
                          : BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(isEInk ? 2 : 12),
                      borderSide: BorderSide(
                        color: isEInk
                            ? EInkTokens.carbonInk
                            : theme.colorScheme.primary,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
              // Section subtitle
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Row(
                  children: <Widget>[
                    Text(
                      _query.trim().isEmpty
                          ? 'Recent'
                          : 'Matches (${books.length})',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: secondaryText,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const Spacer(),
                    if (session.slotCount >= session.settings.maxCount)
                      Text(
                        'Cap reached • prompts to replace',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: secondaryText,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: dividerColor),
              // Lazy list of books
              Expanded(
                child: books.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            allBooks.isEmpty
                                ? 'No books in your library yet.'
                                : 'No matching books found.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: secondaryText,
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: books.length,
                        itemExtent: 64,
                        itemBuilder: (context, index) {
                          final book = books[index];
                          final isOpen = openBookIds.contains(book.id);
                          final isActive = book.id == activeBookId;
                          return _QuickPickerBookTile(
                            book: book,
                            isOpen: isOpen,
                            isActive: isActive,
                            isEInk: isEInk,
                            onTap: () => _onSelectBook(book),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickPickerBookTile extends StatelessWidget {
  final Book book;
  final bool isOpen;
  final bool isActive;
  final bool isEInk;
  final VoidCallback onTap;

  const _QuickPickerBookTile({
    required this.book,
    required this.isOpen,
    required this.isActive,
    required this.isEInk,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color primaryText =
        isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final Color secondaryText =
        isEInk ? EInkTokens.secondaryInk : theme.colorScheme.onSurfaceVariant;

    final int progressPercent = (book.progress * 100).round().clamp(0, 100);
    final String formatTag = book.format.toUpperCase();
    final String subtitle = book.author.trim().isNotEmpty
        ? '${book.author.trim()} · $formatTag${progressPercent > 0 ? ' · $progressPercent%' : ''}'
        : '$formatTag${progressPercent > 0 ? ' · $progressPercent%' : ''}';

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: <Widget>[
            BubbleBookAvatar(
              title: book.title,
              coverPath: book.coverPath,
              size: 42,
              isEInkOverride: isEInk,
              borderRadius: BorderRadius.circular(isEInk ? 2 : 8),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: primaryText,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: secondaryText,
                      fontSize: 12,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (isOpen)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: isEInk
                      ? (isActive ? EInkTokens.carbonInk : EInkTokens.paperSecondary)
                      : (isActive
                          ? theme.colorScheme.primary
                          : theme.colorScheme.secondaryContainer),
                  borderRadius: BorderRadius.circular(isEInk ? 2 : 12),
                  border: isEInk
                      ? Border.all(color: EInkTokens.carbonInk, width: 1)
                      : null,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  child: Text(
                    isActive ? 'Active' : 'Open',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isEInk
                          ? (isActive
                              ? EInkTokens.paperSurface
                              : EInkTokens.carbonInk)
                          : (isActive
                              ? theme.colorScheme.onPrimary
                              : theme.colorScheme.onSecondaryContainer),
                    ),
                  ),
                ),
              )
            else
              Icon(
                Icons.add_circle_outline_rounded,
                size: 22,
                color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
              ),
          ],
        ),
      ),
    );
  }
}
