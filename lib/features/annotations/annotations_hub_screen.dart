import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/annotations/annotation_detail_sheet.dart';
import 'package:ferrous/features/annotations/annotation_dialog.dart';
import 'package:ferrous/features/annotations/utils/annotation_navigation_helper.dart';
import 'package:ferrous/features/library/widgets/book_cover.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class AnnotationsHubScreen extends StatefulWidget {
  const AnnotationsHubScreen({super.key});

  @override
  State<AnnotationsHubScreen> createState() => _AnnotationsHubScreenState();
}

class _AnnotationsHubScreenState extends State<AnnotationsHubScreen> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bool sharp = isEInk || ambiance.appTheme == AppTheme.console;
    final annotationRepo = context.watch<AnnotationRepository>();
    final bookRepo = context.read<BookRepository>();

    final allAnnotations = annotationRepo.getAllAnnotations();

    if (allAnnotations.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Annotations'),
        ),
        body: AmbianceViewportBackdrop(
          useAccentPattern: ambiance.appTheme == AppTheme.light,
          child: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: isEInk
                            ? EInkTokens.paperSurface
                            : ambiance.surface.secondarySurface,
                        shape: sharp ? BoxShape.rectangle : BoxShape.circle,
                        borderRadius: sharp ? BorderRadius.circular(2) : null,
                        border: Border.all(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : ambiance.surface.borderColor,
                          width: ambiance.surface.structuralBorderWidth,
                        ),
                      ),
                      child: Icon(
                        Icons.edit_note_rounded,
                        size: 38,
                        color: isEInk
                            ? EInkTokens.carbonInk
                            : theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'No annotations yet',
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Highlight passages and write notes while reading. Simply press and hold any text in an e-book to add an annotation.',
                      textAlign: TextAlign.center,
                      style: (theme.textTheme.bodyMedium ?? const TextStyle())
                          .copyWith(
                        color: isEInk
                            ? EInkTokens.secondaryInk
                            : theme.colorScheme.onSurface
                                .withValues(alpha: 0.72),
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Group by book ID
    final Map<String, List<Annotation>> grouped = <String, List<Annotation>>{};
    for (final a in allAnnotations) {
      (grouped[a.bookId] ??= <Annotation>[]).add(a);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Annotations'),
      ),
      body: AmbianceViewportBackdrop(
        child: SafeArea(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            itemCount: grouped.keys.length,
            itemBuilder: (context, index) {
              final bookId = grouped.keys.elementAt(index);
              final annotations = grouped[bookId]!;
              final book = bookRepo.getBook(bookId);

              if (book == null) return const SizedBox.shrink();

              return AmbianceSurfaceCard(
                margin: const EdgeInsets.only(bottom: 16),
                backgroundColor: isEInk
                    ? EInkTokens.paperSurface
                    : ambiance.surface.primarySurface,
                borderColor: isEInk
                    ? EInkTokens.hairlineInk
                    : ambiance.surface.borderColor,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius:
                                BorderRadius.circular(ambiance.radius.badge),
                            child: SizedBox(
                              width: 38,
                              height: 52,
                              child: BookCoverSmall(book: book),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  book.title,
                                  style: (theme.textTheme.titleMedium ??
                                          const TextStyle())
                                      .copyWith(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                    letterSpacing: -0.2,
                                    color: isEInk ? EInkTokens.carbonInk : null,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  book.author,
                                  style: (theme.textTheme.bodySmall ??
                                          const TextStyle())
                                      .copyWith(
                                    color: isEInk
                                        ? EInkTokens.secondaryInk
                                        : theme.colorScheme.onSurface
                                            .withValues(alpha: 0.72),
                                    fontSize: 13,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          AmbianceBadge(
                            label: '${annotations.length}',
                            isHighlighted: true,
                          ),
                        ],
                      ),
                    ),
                    const AmbianceDivider(),
                    ...annotations.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final a = entry.value;
                      return Column(
                        children: [
                          if (idx > 0)
                            const AmbianceDivider(indent: 16, endIndent: 16),
                          _buildAnnotationItem(context, a, book, ambiance),
                        ],
                      );
                    }),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildAnnotationItem(
    BuildContext context,
    Annotation annotation,
    Book book,
    AppAmbianceTheme ambiance,
  ) {
    final theme = Theme.of(context);
    final isEInk = ambiance.isEInk;
    final resolvedArgb = annotation.color != 0
        ? AnnotationColorPalette.resolveColorForTheme(
            ambiance.appTheme,
            annotation.color,
          )
        : AnnotationColorPalette.swatchesForTheme(ambiance.appTheme).first;
    final resolvedColor = Color(resolvedArgb);
    final leftBarColor =
        AnnotationColorPalette.leftBarFor(ambiance.appTheme, resolvedArgb);
    final quoteTextColor = isEInk
        ? AnnotationColorPalette.eInkForegroundFor(resolvedArgb)
        : theme.colorScheme.onSurface.withValues(alpha: 0.90);

    return InkWell(
      onTap: () {
        showAnnotationDetailSheet(
          context,
          annotation,
          book: book,
          onPeekInBook: AnnotationNavigationHelper.supportsSafeJump(book)
              ? () => AnnotationNavigationHelper.openAnnotationSafeJump(
                    context,
                    book,
                    annotation,
                  )
              : null,
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: isEInk
                    ? resolvedColor
                    : resolvedColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(ambiance.radius.control),
                border: isEInk
                    ? Border(
                        left: BorderSide(color: leftBarColor, width: 3.0),
                        top: const BorderSide(
                          color: EInkTokens.hairlineInk,
                          width: 1.0,
                        ),
                        right: const BorderSide(
                          color: EInkTokens.hairlineInk,
                          width: 1.0,
                        ),
                        bottom: const BorderSide(
                          color: EInkTokens.hairlineInk,
                          width: 1.0,
                        ),
                      )
                    : Border(
                        left: BorderSide(color: leftBarColor, width: 3.5),
                      ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                annotation.selectedText,
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                  fontStyle: FontStyle.italic,
                  height: 1.4,
                  color: quoteTextColor,
                ),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (annotation.note != null && annotation.note!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.sticky_note_2_outlined,
                      size: 16,
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.primary.withValues(alpha: 0.85),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        annotation.note!,
                        style: (theme.textTheme.bodyMedium ?? const TextStyle())
                            .copyWith(
                          fontWeight: FontWeight.w500,
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Row(
              children: [
                if (annotation.chapterIndex >= 0) ...[
                  AmbianceBadge(
                    label: 'Chapter ${annotation.chapterIndex + 1}',
                    isHighlighted: true,
                    compact: true,
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  _formatDate(annotation.createdAt),
                  style: (theme.textTheme.bodySmall ?? const TextStyle())
                      .copyWith(
                    color: isEInk
                        ? EInkTokens.secondaryInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Edit note',
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  padding: const EdgeInsets.all(10),
                  splashRadius: 20,
                  onPressed: () => _handleEdit(annotation),
                ),
                IconButton(
                  tooltip: 'Delete annotation',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.error,
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  padding: const EdgeInsets.all(10),
                  splashRadius: 20,
                  onPressed: () {
                    context
                        .read<AnnotationRepository>()
                        .deleteAnnotation(annotation.id);
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleEdit(Annotation annotation) async {
    final result = await showAmbianceDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AnnotationDialog(
        selectedText: annotation.selectedText,
        initialNote: annotation.note,
        initialColor: annotation.color,
      ),
    );

    if (result != null && mounted) {
      final updatedNote = (result['note'] as String?)?.trim();
      final updatedColor = result['color'] as int? ?? annotation.color;
      final isClearingNote = updatedNote == null || updatedNote.isEmpty;

      final updated = annotation.copyWith(
        note: isClearingNote ? null : updatedNote,
        clearNote: isClearingNote,
        color: updatedColor,
      );

      await context.read<AnnotationRepository>().updateAnnotation(updated);
    }
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }
}
