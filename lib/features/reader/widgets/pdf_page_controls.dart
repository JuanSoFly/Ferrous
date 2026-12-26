import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import '../controllers/pdf_page_controller.dart';

class PdfPageControls extends StatelessWidget {
  final PdfPageController pageController;

  const PdfPageControls({
    super.key,
    required this.pageController,
  });

  @override
  Widget build(BuildContext context) {
    if (pageController.pageCount <= 1) return const SizedBox.shrink();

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
                color: isEInk ? EInkTokens.carbonInk : ambiance.surface.dividerColor,
                width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
              ),
            ),
          ),
          padding: const EdgeInsets.symmetric(vertical: 6.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                icon: const Icon(Icons.first_page),
                onPressed: pageController.pageIndex > 0
                    ? () => pageController.renderPage(0, userInitiated: true)
                    : null,
              ),
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: pageController.pageIndex > 0
                    ? () => pageController.renderPage(pageController.pageIndex - 1, userInitiated: true)
                    : null,
              ),
              Text(
                "${pageController.pageIndex + 1} / ${pageController.pageCount}",
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: pageController.pageIndex < pageController.pageCount - 1
                    ? () => pageController.renderPage(pageController.pageIndex + 1, userInitiated: true)
                    : null,
              ),
              IconButton(
                icon: const Icon(Icons.last_page),
                onPressed: pageController.pageIndex < pageController.pageCount - 1
                    ? () => pageController.renderPage(pageController.pageCount - 1, userInitiated: true)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
