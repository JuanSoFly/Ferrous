import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/settings/app_themes.dart';

enum ReaderFormatType {
  pdf,
  text,
  image,
}

Future<ReadingMode?> showReadingModeSheet(
  BuildContext context, {
  required ReadingMode current,
  ReaderFormatType formatType = ReaderFormatType.image,
}) {
  AppTheme? currentTheme;
  try {
    currentTheme = context.read<AppTheme?>();
  } catch (_) {}
  final contextAmbiance = context.ambiance;
  final ambiance = (currentTheme != null && contextAmbiance.appTheme != currentTheme)
      ? AppAmbianceTheme.forTheme(currentTheme)
      : contextAmbiance;
  final isEInk = ambiance.isEInk;

  return showAmbianceModalBottomSheet<ReadingMode>(
    context: context,
    useSafeArea: true,
    showDragHandle: !isEInk,
    builder: (context) {
      final theme = Theme.of(context);
      final isConsole = ambiance.appTheme == AppTheme.console;
      final modes = <Widget>[
        Text(
          isConsole ? '// READING MODE' : 'Reading mode',
          style: isEInk
              ? GoogleFonts.robotoSlab(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: EInkTokens.carbonInk,
                )
              : (theme.textTheme.titleLarge ?? const TextStyle()).copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: isConsole ? 16 : 19,
                  letterSpacing: isConsole ? 0.6 : -0.2,
                ),
        ),
        const SizedBox(height: 10),
        Divider(
          height: isEInk ? 1.5 : 1,
          thickness: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
        ),
        const SizedBox(height: 6),
      ];

      final List<(ReadingMode, String, String)> rawTiles;
      switch (formatType) {
        case ReaderFormatType.pdf:
          rawTiles = const [
            (ReadingMode.vertical, 'Vertical paged', 'Swipe up/down to change pages'),
            (ReadingMode.leftToRight, 'Left to right paged', 'Swipe left/right to change pages'),
            (ReadingMode.verticalContinuous, 'Vertical continuous', 'Scroll through all pages vertically'),
            (ReadingMode.webtoon, 'Webtoon', 'Continuous with extra spacing'),
            (ReadingMode.horizontalContinuous, 'Horizontal continuous', 'Scroll through all pages horizontally'),
          ];
          break;
        case ReaderFormatType.text:
          rawTiles = const [
            (ReadingMode.vertical, 'Vertical paged', 'Swipe up/down to change chapters'),
            (ReadingMode.leftToRight, 'Left to right paged', 'Swipe left/right to change chapters'),
            (ReadingMode.verticalContinuous, 'Vertical scroll', 'Scroll through content'),
          ];
          break;
        case ReaderFormatType.image:
          rawTiles = const [
            (ReadingMode.vertical, 'Vertical paged', 'Swipe up/down to change pages'),
            (ReadingMode.leftToRight, 'Left to right paged', 'Swipe left/right to change pages'),
            (ReadingMode.verticalContinuous, 'Vertical continuous', 'Scroll through all pages vertically'),
            (ReadingMode.webtoon, 'Webtoon', 'Continuous with extra spacing'),
            (ReadingMode.horizontalContinuous, 'Horizontal continuous', 'Scroll through all pages horizontally'),
          ];
          break;
      }

      for (var i = 0; i < rawTiles.length; i++) {
        final item = rawTiles[i];
        modes.add(
          _ModeTile(
            mode: item.$1,
            current: current,
            title: item.$2,
            description: item.$3,
            isEInk: isEInk,
            isLast: i == rawTiles.length - 1,
          ),
        );
      }

      return ListView(
        padding: const EdgeInsets.all(16),
        shrinkWrap: true,
        children: modes,
      );
    },
  );
}

class _ModeTile extends StatelessWidget {
  final ReadingMode mode;
  final ReadingMode current;
  final String title;
  final String description;
  final bool isEInk;
  final bool isLast;

  const _ModeTile({
    required this.mode,
    required this.current,
    required this.title,
    required this.description,
    this.isEInk = false,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    final selected = mode == current;

    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool effectiveEInk = isEInk || ambiance.isEInk;

    if (effectiveEInk) {
      return InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.of(context).pop(mode);
        },
        child: Container(
          decoration: BoxDecoration(
            color: selected ? EInkTokens.paperSecondary : Colors.transparent,
            border: Border(
              left: BorderSide(
                color: selected ? EInkTokens.carbonInk : Colors.transparent,
                width: 3.5,
              ),
              bottom: isLast
                  ? BorderSide.none
                  : const BorderSide(color: EInkTokens.hairlineInk, width: 1.0),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.robotoSlab(
                        fontSize: 15,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                        color: EInkTokens.carbonInk,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: GoogleFonts.robotoSlab(
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                        color: EInkTokens.secondaryInk,
                      ),
                    ),
                  ],
                ),
              ),
              AmbianceSelectionCheckbox(
                isSelected: selected,
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 8),
      child: AmbianceSurfaceCard(
        isSelected: selected,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.of(context).pop(mode);
        },
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: (theme.textTheme.titleSmall ?? const TextStyle())
                        .copyWith(
                      fontSize: 14.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: (theme.textTheme.bodySmall ?? const TextStyle())
                        .copyWith(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant
                          .withValues(alpha: 0.78),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            AmbianceSelectionCheckbox(
              isSelected: selected,
            ),
          ],
        ),
      ),
    );
  }
}
