import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import '../controllers/pdf_page_controller.dart';
import '../controllers/pdf_tts_controller.dart';
import '../controllers/reader_chrome_controller.dart';
import 'kindle_popup_menu.dart';

class PdfReaderTopBar extends StatelessWidget {
  final Book book;
  final PdfPageController pageController;
  final PdfTtsController ttsController;
  final ReaderChromeController chromeController;
  final VoidCallback onShowReadingModePicker;
  final VoidCallback onOpenTableOfContents;

  const PdfReaderTopBar({
    super.key,
    required this.book,
    required this.pageController,
    required this.ttsController,
    required this.chromeController,
    required this.onShowReadingModePicker,
    required this.onOpenTableOfContents,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentTheme = context.watch<AppTheme>();
    final isEInk = currentTheme == AppTheme.eInk;
    final hostData = ReaderHostContext.of(context);
    final isBubble = hostData.isBubble;
    final onMinimizeToBubble = hostData.isFullScreen ? hostData.onMinimizeToBubble : null;
    final onPromoteToFullApp = isBubble ? hostData.onPromoteToFullApp : null;

    final totalPages = pageController.pageCount > 0
        ? pageController.pageCount
        : (book.totalPages > 0 ? book.totalPages : 0);
    final chapterTitle = pageController.currentChapter?.title;
    final pageProgress = '${pageController.pageIndex + 1} / $totalPages';
    final subtitleText = chapterTitle != null && chapterTitle.trim().isNotEmpty
        ? '$chapterTitle • $pageProgress'
        : pageProgress;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        color: isEInk
            ? const Color(0xFFEAE6DF)
            : theme.colorScheme.surface.withValues(alpha: 0.94),
        elevation: 0,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SafeArea(
              bottom: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: isBubble ? 44 : 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 2.0),
                  child: Row(
                    children: [
                      // Leading: Collapse in bubble mode, Back chevron in full screen
                      IconButton(
                        icon: Icon(
                          isBubble
                              ? Icons.keyboard_arrow_down
                              : Icons.arrow_back_ios_new,
                          size: isBubble ? 24 : 20,
                        ),
                        tooltip: isBubble ? 'Hide to bubble' : 'Back',
                        constraints: BoxConstraints(
                          minWidth: isBubble ? 44 : 48,
                          minHeight: isBubble ? 44 : 48,
                        ),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          if (isBubble && hostData.onCollapseToBubble != null) {
                            hostData.onCollapseToBubble!();
                          } else {
                            Navigator.of(context).maybePop();
                          }
                        },
                      ),

                      // Center: Expanded title & chapter/page count subtitle
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6.0),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                book.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleMedium?.copyWith(
                                   fontWeight: FontWeight.w600,
                                   fontSize: totalPages > 0 ? 14 : 16,
                                   letterSpacing: -0.2,
                                   color: isEInk ? const Color(0xFF1A1A18) : null,
                                ),
                              ),
                              if (totalPages > 0)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2.0),
                                  child: Text(
                                    subtitleText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: isEInk
                                          ? const Color(0xFF4A4945)
                                          : theme.colorScheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),

                      if (onMinimizeToBubble != null)
                        IconButton(
                          icon: const Icon(Icons.picture_in_picture_alt_outlined, size: 20),
                          tooltip: 'Minimize to Bubble',
                          constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            onMinimizeToBubble();
                          },
                        ),
                      if (onPromoteToFullApp != null)
                        IconButton(
                          icon: const Icon(Icons.open_in_full, size: 19),
                          tooltip: 'Open full screen',
                          constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            onPromoteToFullApp();
                          },
                        ),

                      // Trailing prominent action: Table of Contents
                      IconButton(
                        icon: const Icon(Icons.format_list_bulleted, size: 22),
                        tooltip: 'Table of Contents',
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          onOpenTableOfContents();
                        },
                      ),

                      // Overflow / Controls Menu
                      PopupMenuButton<String>(
                        icon: Icon(
                          Icons.more_horiz,
                          size: 22,
                          color: isEInk
                              ? const Color(0xFF1A1A18)
                              : ((ttsController.showTtsControls || chromeController.isLocked)
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurface),
                        ),
                        tooltip: 'More options',
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                        position: PopupMenuPosition.under,
                        shape: isEInk
                            ? const KindlePopupShape()
                            : RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                        color: isEInk ? const Color(0xFFEAE6DF) : theme.colorScheme.surfaceContainer,
                        surfaceTintColor: Colors.transparent,
                        elevation: isEInk ? 0 : 4,
                        onSelected: (value) {
                          HapticFeedback.lightImpact();
                          switch (value) {
                            case 'reading_mode':
                              onShowReadingModePicker();
                              break;
                            case 'tts':
                              ttsController.toggleTts();
                              break;
                            case 'lock':
                              final isLocked = chromeController.toggleLockMode();
                              if (isLocked) {
                                ttsController.setTtsControlsVisible(false);
                              }
                              break;
                          }
                        },
                        itemBuilder: (BuildContext context) => isEInk
                            ? <PopupMenuEntry<String>>[
                                const PopupMenuItem<String>(
                                  value: 'reading_mode',
                                  padding: EdgeInsets.zero,
                                  height: 42,
                                  child: KindlePopupItem(
                                    icon: Icons.view_carousel,
                                    label: 'Reading Mode',
                                  ),
                                ),
                                const KindlePopupDivider(),
                                PopupMenuItem<String>(
                                  value: 'tts',
                                  padding: EdgeInsets.zero,
                                  height: 42,
                                  child: KindlePopupItem(
                                    icon: ttsController.showTtsControls ? Icons.volume_off : Icons.volume_up,
                                    label: ttsController.showTtsControls ? 'Stop Listening' : 'Listen (Text-to-Speech)',
                                    isHighlighted: ttsController.showTtsControls,
                                  ),
                                ),
                                PopupMenuItem<String>(
                                  value: 'lock',
                                  padding: EdgeInsets.zero,
                                  height: 42,
                                  child: KindlePopupItem(
                                    icon: chromeController.isLocked ? Icons.lock_open : Icons.lock_outline,
                                    label: chromeController.isLocked ? 'Unlock Controls' : 'Lock Reader',
                                    isHighlighted: chromeController.isLocked,
                                  ),
                                ),
                              ]
                            : <PopupMenuEntry<String>>[
                                PopupMenuItem<String>(
                                  value: 'reading_mode',
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.view_carousel, size: 20, color: theme.colorScheme.onSurface),
                                      const SizedBox(width: 12),
                                      Text(
                                        'Reading Mode',
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: theme.colorScheme.onSurface,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const PopupMenuDivider(height: 1),
                                PopupMenuItem<String>(
                                  value: 'tts',
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        ttsController.showTtsControls ? Icons.volume_off : Icons.volume_up,
                                        size: 20,
                                        color: ttsController.showTtsControls ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                                      ),
                                      const SizedBox(width: 12),
                                      Text(
                                        ttsController.showTtsControls ? 'Stop Listening' : 'Listen (Text-to-Speech)',
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: ttsController.showTtsControls ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                PopupMenuItem<String>(
                                  value: 'lock',
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        chromeController.isLocked ? Icons.lock_open : Icons.lock_outline,
                                        size: 20,
                                        color: chromeController.isLocked ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                                      ),
                                      const SizedBox(width: 12),
                                      Text(
                                        chromeController.isLocked ? 'Unlock Controls' : 'Lock Reader',
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                          color: chromeController.isLocked ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Divider(
              height: isEInk ? 1.5 : 0.5,
              thickness: isEInk ? 1.5 : 0.5,
              color: isEInk
                  ? const Color(0xFF1A1A18)
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
            ),
          ],
        ),
      ),
    );
  }
}
