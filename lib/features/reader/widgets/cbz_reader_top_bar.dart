import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import '../controllers/cbz_page_controller.dart';
import '../controllers/reader_chrome_controller.dart';

class CbzReaderTopBar extends StatelessWidget {
  final Book book;
  final CbzPageController pageController;
  final ReaderChromeController chromeController;
  final VoidCallback onShowReadingModePicker;
  final VoidCallback onToggleLock;

  const CbzReaderTopBar({
    super.key,
    required this.book,
    required this.pageController,
    required this.chromeController,
    required this.onShowReadingModePicker,
    required this.onToggleLock,
  });

  @override
  Widget build(BuildContext context) {
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final hostData = ReaderHostContext.of(context);
    final isBubble = hostData.isBubble;
    final onMinimizeToBubble = hostData.isFullScreen ? hostData.onMinimizeToBubble : null;
    final onPromoteToFullApp = isBubble ? hostData.onPromoteToFullApp : null;
    final Color barBg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.preserveTrueBlackOled
            ? Colors.black.withValues(alpha: 0.96)
            : ambiance.surface.primarySurface.withValues(alpha: 0.95);

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        color: barBg,
        elevation: 0,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SafeArea(
              bottom: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: isBubble ? 44 : 48),
                child: ListenableBuilder(
                  listenable: pageController,
                  builder: (context, _) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6.0),
                      child: Row(
                        children: [
                          IconButton(
                            icon: Icon(
                              isBubble
                                  ? Icons.keyboard_arrow_down
                                  : Icons.arrow_back,
                              size: isBubble ? 24 : 22,
                            ),
                            tooltip: isBubble ? 'Hide to bubble' : 'Back',
                            constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              if (isBubble && hostData.onCollapseToBubble != null) {
                                hostData.onCollapseToBubble!();
                              } else {
                                Navigator.of(context).maybePop();
                              }
                            },
                          ),
                          Expanded(
                            child: Text(
                              book.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                color: isEInk ? const Color(0xFF1A1A18) : null,
                              ),
                            ),
                          ),
                          if (pageController.pageCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 4.0),
                              child: Text(
                                "${pageController.pageIndex + 1} / ${pageController.pageCount}",
                                style: TextStyle(
                                  color: isEInk ? const Color(0xFF4A4945) : null,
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
                          IconButton(
                            icon: Icon(chromeController.isLocked ? Icons.lock : Icons.lock_open),
                            tooltip: chromeController.isLocked ? 'Unlock' : 'Lock',
                            constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                            onPressed: onToggleLock,
                          ),
                          IconButton(
                            icon: const Icon(Icons.view_carousel),
                            tooltip: 'Reading mode',
                            constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                            onPressed: onShowReadingModePicker,
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            Divider(
              height: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
              thickness: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
              color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
            ),
          ],
        ),
      ),
    );
  }
}
