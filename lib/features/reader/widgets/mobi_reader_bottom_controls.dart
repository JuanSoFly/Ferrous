import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';

class MobiReaderBottomControls extends StatelessWidget {
  final int currentChapterIndex;
  final int totalChapters;
  final Function(int) onLoadChapter;
  final VoidCallback? onShowChapters;

  const MobiReaderBottomControls({
    super.key,
    required this.currentChapterIndex,
    required this.totalChapters,
    required this.onLoadChapter,
    this.onShowChapters,
  });

  @override
  Widget build(BuildContext context) {
    if (totalChapters <= 1) return const SizedBox.shrink();

    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final Color barBg = isEInk
        ? EInkTokens.paperSurface
        : ambiance.preserveTrueBlackOled
            ? Colors.black.withValues(alpha: 0.96)
            : ambiance.surface.primarySurface.withValues(alpha: 0.96);

    return SafeArea(
      top: false,
      child: Material(
        color: barBg,
        elevation: 0,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: isEInk ? EInkTokens.hairlineInk : ambiance.surface.dividerColor,
                width: isEInk ? 1.0 : ambiance.surface.hairlineBorderWidth,
              ),
            ),
          ),
          padding: const EdgeInsets.symmetric(vertical: 6.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                icon: Icon(
                  Icons.chevron_left,
                  color: isEInk ? EInkTokens.carbonInk : null,
                ),
                onPressed: currentChapterIndex > 0
                    ? () => onLoadChapter(currentChapterIndex - 1)
                    : null,
              ),
              InkWell(
                onTap: onShowChapters,
                borderRadius: BorderRadius.circular(ambiance.radius.control),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                  child: Text(
                    "Section ${currentChapterIndex + 1} / $totalChapters",
                    style: isEInk
                        ? GoogleFonts.robotoSlab(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            color: EInkTokens.carbonInk,
                          )
                        : Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                  ),
                ),
              ),
              IconButton(
                icon: Icon(
                  Icons.chevron_right,
                  color: isEInk ? EInkTokens.carbonInk : null,
                ),
                onPressed: currentChapterIndex < totalChapters - 1
                    ? () => onLoadChapter(currentChapterIndex + 1)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
