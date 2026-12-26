import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';

class MobiReaderTopBar extends StatelessWidget {
  final Book book;
  final bool lockMode;
  final bool showTtsControls;
  final VoidCallback onBack;
  final VoidCallback onToggleLock;
  final VoidCallback onShowSettings;
  final VoidCallback onShowReadingMode;
  final VoidCallback onToggleTts;
  final VoidCallback onShowSearch;
  final VoidCallback onShowChapters;

  const MobiReaderTopBar({
    super.key,
    required this.book,
    required this.lockMode,
    required this.showTtsControls,
    required this.onBack,
    required this.onToggleLock,
    required this.onShowSettings,
    required this.onShowReadingMode,
    required this.onToggleTts,
    required this.onShowSearch,
    required this.onShowChapters,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
            : ambiance.surface.primarySurface.withValues(alpha: 0.96);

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
                            onBack();
                          }
                        },
                      ),

                      // Center: Expanded title (maxLines 1, ellipsis, clean typography)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6.0),
                          child: Text(
                            book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.2,
                              color: isEInk ? const Color(0xFF1A1A18) : null,
                            ),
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

                      // Trailing prominent actions: Search and Chapters
                      IconButton(
                        icon: const Icon(Icons.search, size: 22),
                        tooltip: 'Find in chapter',
                        constraints: BoxConstraints(
                          minWidth: isBubble ? 40 : 44,
                          minHeight: 44,
                        ),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          onShowSearch();
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.format_list_bulleted, size: 22),
                        tooltip: 'Chapters',
                        constraints: BoxConstraints(
                          minWidth: isBubble ? 40 : 44,
                          minHeight: 44,
                        ),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          onShowChapters();
                        },
                      ),

                      // Overflow / Controls Menu
                      PopupMenuButton<String>(
                        icon: Icon(
                          Icons.more_horiz,
                          size: 22,
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : ((showTtsControls || lockMode)
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurface),
                        ),
                        tooltip: 'More options',
                        constraints: const BoxConstraints(minWidth: 220, minHeight: 44),
                        position: PopupMenuPosition.under,
                        shape: AmbiancePopupShape.fromAmbiance(ambiance),
                        color: isEInk
                            ? EInkTokens.paperSurface
                            : ambiance.surface.primarySurface,
                        surfaceTintColor: Colors.transparent,
                        elevation: isEInk || ambiance.shadows.popupShadow == null ? 0 : 4,
                        onSelected: (value) {
                          HapticFeedback.lightImpact();
                          switch (value) {
                            case 'settings':
                              onShowSettings();
                              break;
                            case 'reading_mode':
                              onShowReadingMode();
                              break;
                            case 'tts':
                              onToggleTts();
                              break;
                            case 'lock':
                              onToggleLock();
                              break;
                          }
                        },
                        itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                          const PopupMenuItem<String>(
                            value: 'settings',
                            padding: EdgeInsets.zero,
                            height: 42,
                            child: AmbiancePopupItem(
                              icon: Icons.text_format,
                              label: 'Appearance & Settings',
                            ),
                          ),
                          const PopupMenuItem<String>(
                            value: 'reading_mode',
                            padding: EdgeInsets.zero,
                            height: 42,
                            child: AmbiancePopupItem(
                              icon: Icons.view_carousel,
                              label: 'Reading Mode',
                            ),
                          ),
                          const AmbiancePopupDivider(),
                          PopupMenuItem<String>(
                            value: 'tts',
                            padding: EdgeInsets.zero,
                            height: 42,
                            child: AmbiancePopupItem(
                              icon: showTtsControls ? Icons.volume_off : Icons.volume_up,
                              label: showTtsControls ? 'Stop Listening' : 'Listen (Text-to-Speech)',
                              isHighlighted: showTtsControls,
                            ),
                          ),
                          PopupMenuItem<String>(
                            value: 'lock',
                            padding: EdgeInsets.zero,
                            height: 42,
                            child: AmbiancePopupItem(
                              icon: lockMode ? Icons.lock_open : Icons.lock_outline,
                              label: lockMode ? 'Unlock Controls' : 'Lock Reader',
                              isHighlighted: lockMode,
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
