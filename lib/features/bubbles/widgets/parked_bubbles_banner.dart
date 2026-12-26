import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/models/bubble_book_slot.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_book_avatar.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Compact in-app indicator displayed in `AppShell` while floating bubble slots
/// are suspended behind `MainActivity`.
///
/// Subscribes only to minimal state slices so unrelated controller ticks do not
/// rebuild the surrounding shell or tabs.
class ParkedBubblesBanner extends StatelessWidget {
  final DimensionNavStyle navStyle;

  const ParkedBubblesBanner({
    super.key,
    this.navStyle = DimensionNavStyle.bottomStandard,
  });

  @override
  Widget build(BuildContext context) {
    final sessionSlice = context.select<
        BubbleSessionController,
        ({bool hasSuspended, int slotCount, BubbleBookSlot? activeSlot})>(
      (s) => s.hasSuspendedBubbles
          ? (
              hasSuspended: true,
              slotCount: s.slotCount,
              activeSlot: s.activeSlot,
            )
          : (
              hasSuspended: false,
              slotCount: 0,
              activeSlot: null,
            ),
    );

    if (!sessionSlice.hasSuspended) {
      return const SizedBox.shrink();
    }

    return _ParkedBubblesBannerContent(
      navStyle: navStyle,
      slotCount: sessionSlice.slotCount,
      activeSlot: sessionSlice.activeSlot,
    );
  }
}

class _ParkedBubblesBannerContent extends StatelessWidget {
  final DimensionNavStyle navStyle;
  final int slotCount;
  final BubbleBookSlot? activeSlot;

  const _ParkedBubblesBannerContent({
    required this.navStyle,
    required this.slotCount,
    required this.activeSlot,
  });

  @override
  Widget build(BuildContext context) {
    final isTtsPlaying = context.select<TtsCoordinator, bool>((t) => t.isPlaying);
    final isEInk = context.select<AppTheme, bool>((t) => t == AppTheme.eInk);
    final ambiance = isEInk ? AppAmbianceTheme.eInk : context.ambiance;
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final onSurface = theme.colorScheme.onSurface;
    final bool isConsole = ambiance.appTheme == AppTheme.console;

    final isTopHud = navStyle == DimensionNavStyle.topTerminalHud;
    final isFloating = navStyle == DimensionNavStyle.floatingIslandDock;
    final isRibbon = navStyle == DimensionNavStyle.compactRibbon;

    final EdgeInsets outerPadding;
    final EdgeInsets innerPadding;
    final BoxDecoration decoration;

    if (isEInk) {
      final borderRadius =
          (isFloating || isTopHud) ? BorderRadius.circular(2) : null;
      outerPadding = isFloating
          ? const EdgeInsets.fromLTRB(24, 0, 24, 8)
          : isTopHud
              ? const EdgeInsets.fromLTRB(14, 8, 14, 4)
              : EdgeInsets.zero;
      innerPadding = const EdgeInsets.symmetric(horizontal: 12, vertical: 4);
      decoration = BoxDecoration(
        color: EInkTokens.paperSecondary,
        borderRadius: borderRadius,
        border: (isFloating || isTopHud)
            ? Border.all(color: EInkTokens.carbonInk, width: 1.5)
            : const Border(
                top: BorderSide(color: EInkTokens.carbonInk, width: 1.5),
              ),
      );
    } else if (isFloating) {
      outerPadding = const EdgeInsets.fromLTRB(24, 0, 24, 8);
      innerPadding = const EdgeInsets.fromLTRB(12, 4, 6, 4);
      decoration = BoxDecoration(
        color: ambiance.preserveTrueBlackOled
            ? Colors.black
            : ambiance.surface.primarySurface.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(ambiance.radius.pill),
        border: Border.all(
          color: isConsole
              ? ambiance.surface.activeBorderColor
              : ambiance.surface.borderColor,
          width: ambiance.surface.structuralBorderWidth,
        ),
        boxShadow: ambiance.shadows.cardShadow,
      );
    } else if (isTopHud) {
      outerPadding = const EdgeInsets.fromLTRB(14, 8, 14, 4);
      innerPadding = const EdgeInsets.fromLTRB(10, 4, 4, 4);
      decoration = BoxDecoration(
        color: ambiance.preserveTrueBlackOled
            ? Colors.black
            : ambiance.surface.primarySurface,
        borderRadius: BorderRadius.circular(ambiance.radius.badge),
        border: Border.all(
          color: ambiance.surface.activeBorderColor.withValues(alpha: 0.65),
          width: ambiance.surface.hairlineBorderWidth,
        ),
      );
    } else {
      outerPadding = EdgeInsets.zero;
      innerPadding = const EdgeInsets.fromLTRB(14, 4, 6, 4);
      decoration = BoxDecoration(
        color: ambiance.preserveTrueBlackOled
            ? Colors.black
            : ambiance.surface.primarySurface,
        border: Border(
          top: BorderSide(
            color: isConsole
                ? ambiance.surface.activeBorderColor
                : ambiance.surface.dividerColor,
            width: isRibbon
                ? ambiance.surface.structuralBorderWidth
                : ambiance.surface.hairlineBorderWidth,
          ),
        ),
      );
    }

    final foregroundColor = isEInk
        ? EInkTokens.carbonInk
        : isTopHud
            ? primary
            : onSurface;
    final secondaryColor = isEInk
        ? EInkTokens.secondaryInk
        : onSurface.withValues(alpha: 0.65);

    final countLabel = isTopHud && !isEInk
        ? '[BUBBLES: $slotCount PARKED]'
        : slotCount == 1
            ? '1 book in bubbles'
            : '$slotCount books in bubbles';

    final titleStyle = isTopHud && !isEInk
        ? GoogleFonts.firaCode(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
            color: foregroundColor,
          )
        : isRibbon && !isEInk
            ? TextStyle(
                fontFamily: 'serif',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: foregroundColor,
              )
            : TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: foregroundColor,
              );

    final subtitleStyle = isTopHud && !isEInk
        ? GoogleFonts.firaCode(
            fontSize: 9.5,
            color: secondaryColor,
          )
        : TextStyle(
            fontSize: 11,
            color: secondaryColor,
          );

    final actionTextStyle = isTopHud && !isEInk
        ? GoogleFonts.firaCode(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: primary,
          )
        : TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: isEInk ? EInkTokens.carbonInk : primary,
          );

    final slot = activeSlot;

    return Semantics(
      container: true,
      label: slotCount == 1
          ? '1 book parked in floating bubbles'
          : '$slotCount books parked in floating bubbles',
      child: Padding(
        padding: outerPadding,
        child: Material(
          type: MaterialType.transparency,
          child: DecoratedBox(
            decoration: decoration,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: innerPadding,
                child: Row(
                  children: [
                    _LeadingBubbleBadge(
                      slot: slot,
                      isTtsPlaying: isTtsPlaying,
                      isEInk: isEInk,
                      accentColor: isEInk ? EInkTokens.carbonInk : primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            countLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: titleStyle,
                          ),
                          if (slot != null && slot.title.isNotEmpty)
                            Text(
                              slot.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: subtitleStyle,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: () async {
                        HapticFeedback.lightImpact();
                        final session = context.read<BubbleSessionController>();
                        final resumed = await session.resumeSuspendedBubbles();
                        if (!resumed &&
                            context.mounted &&
                            session.isSuspendedInApp) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Could not resume bubbles. Check "Display over other apps" permission in Settings.',
                              ),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: isEInk ? EInkTokens.carbonInk : primary,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            isEInk ? 2 : (isTopHud ? 0 : 12),
                          ),
                          side: isEInk
                              ? const BorderSide(
                                  color: EInkTokens.carbonInk,
                                  width: 1.0,
                                )
                              : isTopHud
                                  ? BorderSide(
                                      color: primary.withValues(alpha: 0.4),
                                      width: 1.0,
                                    )
                                  : BorderSide.none,
                        ),
                      ),
                      child: Text(
                        isTopHud && !isEInk ? 'RESUME' : 'Resume',
                        maxLines: 1,
                        style: actionTextStyle,
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(
                          context
                              .read<BubbleSessionController>()
                              .closeAllBubbles(closeMainApp: false),
                        );
                      },
                      tooltip: 'Close bubbles',
                      icon: const Icon(Icons.close, size: 18),
                      color: isEInk ? EInkTokens.carbonInk : secondaryColor,
                      constraints: const BoxConstraints(
                        minWidth: 40,
                        minHeight: 40,
                      ),
                      padding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LeadingBubbleBadge extends StatelessWidget {
  final BubbleBookSlot? slot;
  final bool isTtsPlaying;
  final bool isEInk;
  final Color accentColor;

  const _LeadingBubbleBadge({
    required this.slot,
    required this.isTtsPlaying,
    required this.isEInk,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final currentSlot = slot;
    final Widget avatar = currentSlot != null
        ? BubbleBookAvatar(
            title: currentSlot.title,
            coverPath: currentSlot.coverPath,
            size: 28,
            isEInkOverride: isEInk,
            borderRadius: isEInk ? BorderRadius.circular(2) : null,
          )
        : Icon(
            Icons.bubble_chart_outlined,
            size: 22,
            color: accentColor,
          );

    if (!isTtsPlaying) {
      return SizedBox(
        width: 30,
        height: 30,
        child: Center(child: avatar),
      );
    }

    return SizedBox(
      width: 32,
      height: 32,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          avatar,
          Positioned(
            right: -1,
            bottom: -1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: isEInk ? EInkTokens.carbonInk : accentColor,
                shape: isEInk ? BoxShape.rectangle : BoxShape.circle,
                border: Border.all(
                  color: isEInk
                      ? EInkTokens.paperSecondary
                      : Theme.of(context).colorScheme.surface,
                  width: 1.0,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: Icon(
                  Icons.volume_up,
                  size: 8.5,
                  color: isEInk
                      ? EInkTokens.paperSurface
                      : Theme.of(context).colorScheme.onPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
