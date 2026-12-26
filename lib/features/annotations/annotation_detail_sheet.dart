import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/features/annotations/annotation_dialog.dart';
import 'package:ferrous/features/settings/app_themes.dart';

Future<void> showAnnotationDetailSheet(
  BuildContext context,
  Annotation annotation, {
  Book? book,
  VoidCallback? onPeekInBook,
}) async {
  await showAmbianceModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _AnnotationDetailSheet(
      annotation: annotation,
      book: book,
      onPeekInBook: onPeekInBook,
    ),
  );
}

class _AnnotationDetailSheet extends StatefulWidget {
  final Annotation annotation;
  final Book? book;
  final VoidCallback? onPeekInBook;

  const _AnnotationDetailSheet({
    required this.annotation,
    this.book,
    this.onPeekInBook,
  });

  @override
  State<_AnnotationDetailSheet> createState() => _AnnotationDetailSheetState();
}

class _AnnotationDetailSheetState extends State<_AnnotationDetailSheet> {
  late Annotation _annotation;
  String? _inlineFeedback;
  bool _justCopied = false;
  Timer? _feedbackTimer;

  @override
  void initState() {
    super.initState();
    _annotation = widget.annotation;
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  void _showInlineFeedback(String message, {bool copied = false}) {
    _feedbackTimer?.cancel();
    setState(() {
      _inlineFeedback = message;
      _justCopied = copied;
    });
    _feedbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() {
          _inlineFeedback = null;
          _justCopied = false;
        });
      }
    });
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  Future<void> _handleEdit() async {
    final result = await showAmbianceDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AnnotationDialog(
        selectedText: _annotation.selectedText,
        initialNote: _annotation.note,
        initialColor: _annotation.color,
      ),
    );

    if (result != null && mounted) {
      final updatedNote = (result['note'] as String?)?.trim();
      final updatedColor = result['color'] as int? ?? _annotation.color;
      final isClearingNote = updatedNote == null || updatedNote.isEmpty;

      final updatedAnnotation = _annotation.copyWith(
        note: isClearingNote ? null : updatedNote,
        clearNote: isClearingNote,
        color: updatedColor,
      );

      final repo = context.read<AnnotationRepository>();
      await repo.updateAnnotation(updatedAnnotation);

      if (mounted) {
        setState(() {
          _annotation = updatedAnnotation;
        });
        _showInlineFeedback('Annotation updated');
      }
    }
  }

  Future<void> _handleDelete() async {
    final repo = context.read<AnnotationRepository>();
    await repo.deleteAnnotation(_annotation.id);
    if (mounted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Annotation deleted'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _handleCopy() async {
    await Clipboard.setData(ClipboardData(text: _annotation.selectedText));
    if (mounted) {
      _showInlineFeedback('Quote copied', copied: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bool sharp = isEInk || ambiance.appTheme == AppTheme.console;

    final resolvedArgb = _annotation.color != 0
        ? AnnotationColorPalette.resolveColorForTheme(
            ambiance.appTheme,
            _annotation.color,
          )
        : AnnotationColorPalette.swatchesForTheme(ambiance.appTheme).first;
    final color = Color(resolvedArgb);
    final leftBar =
        AnnotationColorPalette.leftBarFor(ambiance.appTheme, resolvedArgb);
    final quoteFg = isEInk
        ? AnnotationColorPalette.eInkForegroundFor(resolvedArgb)
        : theme.colorScheme.onSurface;

    final mediaQuery = MediaQuery.of(context);
    final maxHeight = mediaQuery.size.height * 0.82;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: isEInk ? 14 : 6,
          bottom: mediaQuery.viewInsets.bottom + mediaQuery.padding.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: color,
                    shape: sharp ? BoxShape.rectangle : BoxShape.circle,
                    borderRadius: sharp ? BorderRadius.circular(2) : null,
                    border: Border.all(
                      color: isEInk
                          ? EInkTokens.carbonInk
                          : ambiance.surface.borderColor,
                      width: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.book?.title ?? 'Annotation',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (theme.textTheme.titleMedium ?? const TextStyle())
                        .copyWith(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: isEInk ? EInkTokens.carbonInk : null,
                    ),
                  ),
                ),
                if (_annotation.chapterIndex >= 0) ...[
                  const SizedBox(width: 8),
                  AmbianceBadge(
                    label: 'Chapter ${_annotation.chapterIndex + 1}',
                    isHighlighted: true,
                    compact: true,
                  ),
                ],
                const SizedBox(width: 8),
                Text(
                  _formatDate(_annotation.createdAt),
                  style: (theme.textTheme.bodySmall ?? const TextStyle())
                      .copyWith(
                    color: isEInk
                        ? EInkTokens.secondaryInk
                        : theme.colorScheme.onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
                IconButton(
                  tooltip: 'Copy quote',
                  icon: Icon(
                    _justCopied ? Icons.check_rounded : Icons.copy_rounded,
                    size: 18,
                  ),
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : theme.colorScheme.onSurface.withValues(alpha: 0.72),
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  padding: const EdgeInsets.all(6),
                  onPressed: _handleCopy,
                ),
              ],
            ),
            if (_inlineFeedback != null) ...[
              const SizedBox(height: 8),
              AmbianceBadge(
                label: _inlineFeedback!,
                isHighlighted: true,
              ),
            ],
            const SizedBox(height: 12),

            // Scrollable body (uncut quote + full note)
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: isEInk
                            ? color
                            : color.withValues(alpha: 0.14),
                        borderRadius:
                            BorderRadius.circular(ambiance.radius.control),
                        border: isEInk
                            ? Border(
                                left: BorderSide(color: leftBar, width: 3.0),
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
                                left: BorderSide(color: leftBar, width: 4),
                              ),
                      ),
                      child: SelectableText(
                        _annotation.selectedText,
                        style: (theme.textTheme.bodyMedium ?? const TextStyle())
                            .copyWith(
                          fontStyle: FontStyle.italic,
                          height: 1.5,
                          color: quoteFg,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_annotation.note != null &&
                        _annotation.note!.isNotEmpty) ...[
                      Text(
                        'Note',
                        style: (theme.textTheme.labelMedium ?? const TextStyle())
                            .copyWith(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : theme.colorScheme.onSurface
                                  .withValues(alpha: 0.72),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: ambiance.surface.secondarySurface,
                          borderRadius:
                              BorderRadius.circular(ambiance.radius.control),
                          border: Border.all(
                            color: ambiance.surface.borderColor,
                            width: ambiance.surface.hairlineBorderWidth,
                          ),
                        ),
                        child: SelectableText(
                          _annotation.note!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: isEInk ? EInkTokens.carbonInk : null,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ] else ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          'No note attached.',
                          style: (theme.textTheme.bodySmall ?? const TextStyle())
                              .copyWith(
                            color: isEInk
                                ? EInkTokens.secondaryInk
                                : theme.colorScheme.onSurface
                                    .withValues(alpha: 0.65),
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Actions
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  AmbianceActionButton(
                    icon: Icons.delete_outline,
                    label: 'Delete',
                    isDestructive: true,
                    compact: true,
                    onPressed: _handleDelete,
                  ),
                  AmbianceActionButton(
                    icon: Icons.edit_outlined,
                    label: 'Edit',
                    compact: true,
                    onPressed: _handleEdit,
                  ),
                  if (widget.onPeekInBook != null)
                    AmbianceActionButton(
                      icon: Icons.menu_book_rounded,
                      label: 'Peek in Book',
                      isPrimary: true,
                      compact: true,
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onPeekInBook!();
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
