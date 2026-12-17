import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/models/bubble_book_slot.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/bubble_settings_screen.dart';

/// Shared UI flows for opening or minimizing books into Floating Reading Bubbles.
///
/// Handles the 5-book soft cap replacement dialog, revoked overlay permission
/// recovery, and background TTS lease handoff consistently across Library menus,
/// all 6 reader top bars, and Split View.
class BubbleActionHelper {
  BubbleActionHelper._();

  /// Opens [book] from the Library into an expanded floating bubble.
  static Future<void> openFromLibrary(
    BuildContext context,
    Book book,
  ) async {
    BubbleSessionController? session;
    try {
      session = context.read<BubbleSessionController>();
    } catch (_) {
      return;
    }

    final result = await session.openBookInBubble(
      book,
      startExpanded: true,
      replaceOldestIfFull: false,
      launchedFromMainApp: true,
    );
    if (!context.mounted) return;

    await _handleOpenResult(
      context,
      session: session,
      result: result,
      books: <Book>[book],
      startExpanded: true,
    );
  }

  /// Minimizes the currently open full-screen reader for [book] into a
  /// collapsed floating bubble head.
  ///
  /// Confirms 5-book soft cap replacement BEFORE popping the reader so the user
  /// never loses their full-screen screen if they cancel.
  static Future<void> minimizeFullScreenReader(
    BuildContext context,
    Book book,
  ) async {
    BubbleSessionController? session;
    TtsCoordinator? ttsCoordinator;
    try {
      session = context.read<BubbleSessionController>();
      ttsCoordinator = context.read<TtsCoordinator>();
    } catch (_) {
      return;
    }

    if (!session.settings.bubbleModeEnabled) return;

    final hasOverlay = await session.platform.hasOverlayPermission();
    if (!context.mounted) return;
    if (!hasOverlay) {
      _showOverlayPermissionNeededSnackBar(context);
      return;
    }

    bool replaceOldestIfFull = false;
    if (session.wouldExceedCap(book.id)) {
      final candidates = session.findReplacementCandidates(
        1,
        excludeBookIds: {book.id},
      );
      final confirmed = await showReplaceCapDialog(
        context,
        maxCount: session.settings.maxCount,
        candidates: candidates,
      );
      if (!confirmed || !context.mounted) return;
      replaceOldestIfFull = true;
    }

    // Preserve active TTS playback if this book is currently speaking.
    if (ttsCoordinator.isBookActive(book.id)) {
      ttsCoordinator.detachLeaseForBackground(book.id);
    }

    // Pop the full-screen reader so PopScope saves exact reading progress and
    // releases GPU/PDFium/CBZ caches before launching the collapsed head.
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }

    final freshBook = session.freshBookForId(book.id) ?? book;
    await session.openBookInBubble(
      freshBook,
      startExpanded: false,
      replaceOldestIfFull: replaceOldestIfFull,
      launchedFromMainApp: true,
    );
  }

  /// Moves both books from Split View into separate floating bubble heads.
  static Future<void> bubbleSplitViewBooks(
    BuildContext context, {
    required Book leftBook,
    required Book rightBook,
  }) async {
    BubbleSessionController? session;
    TtsCoordinator? ttsCoordinator;
    try {
      session = context.read<BubbleSessionController>();
      ttsCoordinator = context.read<TtsCoordinator>();
    } catch (_) {
      return;
    }

    if (!session.settings.bubbleModeEnabled) return;

    final hasOverlay = await session.platform.hasOverlayPermission();
    if (!context.mounted) return;
    if (!hasOverlay) {
      _showOverlayPermissionNeededSnackBar(context);
      return;
    }

    final books = <Book>[leftBook, rightBook];
    final overflow = session.overflowCountForBooks(books);
    bool replaceOldestIfFull = false;

    if (overflow > 0) {
      final candidates = session.findReplacementCandidates(
        overflow,
        excludeBookIds: {leftBook.id, rightBook.id},
      );
      final confirmed = await showReplaceCapDialog(
        context,
        maxCount: session.settings.maxCount,
        candidates: candidates,
      );
      if (!confirmed || !context.mounted) return;
      replaceOldestIfFull = true;
    }

    if (ttsCoordinator.isBookActive(leftBook.id)) {
      ttsCoordinator.detachLeaseForBackground(leftBook.id);
    } else if (ttsCoordinator.isBookActive(rightBook.id)) {
      ttsCoordinator.detachLeaseForBackground(rightBook.id);
    }

    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }

    await session.openBooksInBubble(
      books,
      startExpanded: false,
      replaceOldestIfFull: replaceOldestIfFull,
      launchedFromMainApp: true,
    );
  }

  static Future<void> _handleOpenResult(
    BuildContext context, {
    required BubbleSessionController session,
    required BubbleOpenResult result,
    required List<Book> books,
    required bool startExpanded,
  }) async {
    switch (result.status) {
      case BubbleOpenStatus.opened:
      case BubbleOpenStatus.focusedExisting:
      case BubbleOpenStatus.disabled:
        return;

      case BubbleOpenStatus.permissionDenied:
        _showOverlayPermissionNeededSnackBar(context);
        return;

      case BubbleOpenStatus.capReached:
        final confirmed = await showReplaceCapDialog(
          context,
          maxCount: session.settings.maxCount,
          candidates: result.replacementCandidates,
        );
        if (!confirmed || !context.mounted) return;
        final retry = await session.openBooksInBubble(
          books,
          startExpanded: startExpanded,
          replaceOldestIfFull: true,
          launchedFromMainApp: true,
        );
        if (!retry.isSuccess && context.mounted) {
          _showLaunchFailedSnackBar(context);
        }
        return;

      case BubbleOpenStatus.failed:
        _showLaunchFailedSnackBar(context);
        return;
    }
  }

  /// Displays the 5-book soft cap confirmation dialog naming the oldest
  /// inactive (non-TTS) bubble(s) that will be replaced.
  static Future<bool> showReplaceCapDialog(
    BuildContext context, {
    required int maxCount,
    required List<BubbleBookSlot> candidates,
  }) async {
    AppTheme? currentTheme;
    try {
      currentTheme = context.read<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;
    final theme = Theme.of(context);

    final candidateLabel = candidates.isEmpty
        ? 'the oldest inactive bubble'
        : candidates.length == 1
            ? '"${candidates.first.title}"'
            : candidates.map((c) => '"${c.title}"').join(' and ');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        if (isEInk) {
          return AlertDialog(
            backgroundColor: EInkTokens.paperSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(2),
              side: const BorderSide(color: EInkTokens.carbonInk, width: 2),
            ),
            title: Text(
              'Bubble Limit Reached ($maxCount)',
              style: GoogleFonts.robotoSlab(
                fontWeight: FontWeight.bold,
                fontSize: 17,
                color: EInkTokens.carbonInk,
              ),
            ),
            content: Text(
              'Up to $maxCount books can stay open in bubbles at once. Replace $candidateLabel? Your reading progress is saved.',
              style: GoogleFonts.robotoSlab(
                fontSize: 13.5,
                color: EInkTokens.secondaryInk,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                style: TextButton.styleFrom(
                  foregroundColor: EInkTokens.carbonInk,
                ),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: EInkTokens.carbonInk,
                  foregroundColor: EInkTokens.paperSurface,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                child: const Text('Replace'),
              ),
            ],
          );
        }

        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: Text('Bubble limit reached ($maxCount)'),
          content: Text(
            'You already have $maxCount books open in Floating Bubbles. Replace $candidateLabel? Your reading progress is saved.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: theme.colorScheme.onPrimary,
              ),
              child: const Text('Replace'),
            ),
          ],
        );
      },
    );

    return confirmed ?? false;
  }

  static void _showOverlayPermissionNeededSnackBar(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Allow "Display over other apps" in Bubble Settings to use floating bubbles.',
        ),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'Settings',
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const BubbleSettingsScreen(),
              ),
            );
          },
        ),
      ),
    );
  }

  static void _showLaunchFailedSnackBar(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Could not start floating bubble. Please check permissions in Settings.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
