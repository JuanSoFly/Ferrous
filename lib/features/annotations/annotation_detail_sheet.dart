import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/annotation.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/data/repositories/annotation_repository.dart';
import 'package:ferrous/features/annotations/annotation_dialog.dart';
import 'package:ferrous/features/settings/app_themes.dart';

Future<void> showAnnotationDetailSheet(
  BuildContext context,
  Annotation annotation, {
  Book? book,
  VoidCallback? onPeekInBook,
}) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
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
    final result = await showDialog<Map<String, dynamic>>(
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
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;
    final baseColor = _annotation.color != 0
        ? Color(AnnotationColorPalette.resolveStandardColor(_annotation.color))
        : theme.colorScheme.primary;
    final eInkColorVal = AnnotationColorPalette.resolveEInkColor(_annotation.color);
    final color = isEInk ? Color(eInkColorVal) : baseColor;
    final mediaQuery = MediaQuery.of(context);
    final maxHeight = mediaQuery.size.height * 0.82;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        decoration: BoxDecoration(
          color: isEInk ? const Color(0xFFEAE6DF) : theme.colorScheme.surface,
          borderRadius: isEInk
              ? const BorderRadius.vertical(top: Radius.circular(2))
              : const BorderRadius.vertical(top: Radius.circular(20)),
          border: isEInk ? const Border(top: BorderSide(color: Color(0xFF1A1A18), width: 1.5)) : null,
        ),
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 12,
          bottom: mediaQuery.viewInsets.bottom + mediaQuery.padding.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Drag handle
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Header
            Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.outline,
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
                    style: isEInk
                        ? GoogleFonts.robotoSlab(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: const Color(0xFF1A1A18),
                          )
                        : theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                  ),
                ),
                if (_annotation.chapterIndex >= 0) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: isEInk
                          ? const Color(0xFFE0DCD3)
                          : theme.colorScheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(isEInk ? 2 : 6),
                      border: isEInk ? Border.all(color: const Color(0xFF1A1A18), width: 1.0) : null,
                    ),
                    child: Text(
                      'Chapter ${_annotation.chapterIndex + 1}',
                      style: TextStyle(
                        color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Text(
                  _formatDate(_annotation.createdAt),
                  style: isEInk
                      ? const TextStyle(
                          color: Color(0xFF3D3C38),
                          fontSize: 12,
                        )
                      : theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                ),
                IconButton(
                  tooltip: 'Copy quote',
                  icon: Icon(_justCopied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
                  color: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.onSurfaceVariant,
                  constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                  padding: const EdgeInsets.all(6),
                  onPressed: _handleCopy,
                ),
              ],
            ),
            if (_inlineFeedback != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: isEInk
                      ? const Color(0xFFE0DCD3)
                      : theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(isEInk ? 2 : 8),
                  border: isEInk
                      ? Border.all(color: const Color(0xFF1A1A18), width: 1)
                      : null,
                ),
                child: Text(
                  _inlineFeedback!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isEInk
                        ? const Color(0xFF1A1A18)
                        : theme.colorScheme.onSecondaryContainer,
                  ),
                ),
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
                        color: isEInk ? Color(eInkColorVal) : color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(isEInk ? 2 : 8),
                        border: isEInk
                            ? Border(
                                left: BorderSide(
                                  color: AnnotationColorPalette.eInkLeftBarFor(eInkColorVal),
                                  width: 3.0,
                                ),
                                top: const BorderSide(color: Color(0xFF9E9A90), width: 1.0),
                                right: const BorderSide(color: Color(0xFF9E9A90), width: 1.0),
                                bottom: const BorderSide(color: Color(0xFF9E9A90), width: 1.0),
                              )
                            : Border(
                                left: BorderSide(color: color, width: 4),
                              ),
                      ),
                      child: SelectableText(
                        _annotation.selectedText,
                        style: isEInk
                            ? GoogleFonts.robotoSlab(
                                fontStyle: FontStyle.italic,
                                height: 1.5,
                                color: AnnotationColorPalette.eInkForegroundFor(eInkColorVal),
                              )
                            : theme.textTheme.bodyMedium?.copyWith(
                                fontStyle: FontStyle.italic,
                                height: 1.5,
                              ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Note section
                    if (_annotation.note != null && _annotation.note!.isNotEmpty) ...[
                      Text(
                        'Note',
                        style: isEInk
                            ? GoogleFonts.robotoSlab(
                                color: const Color(0xFF1A1A18),
                                fontWeight: FontWeight.w600,
                              )
                            : theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isEInk ? const Color(0xFFE0DCD3) : theme.colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(isEInk ? 2 : 8),
                          border: isEInk ? Border.all(color: const Color(0xFF9E9A90), width: 1.0) : null,
                        ),
                        child: SelectableText(
                          _annotation.note!,
                          style: isEInk
                              ? GoogleFonts.robotoSlab(color: const Color(0xFF1A1A18))
                              : theme.textTheme.bodyMedium,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ] else ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          'No note attached.',
                          style: isEInk
                              ? const TextStyle(
                                  color: Color(0xFF3D3C38),
                                  fontStyle: FontStyle.italic,
                                )
                              : theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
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
                  TextButton.icon(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Delete'),
                    style: TextButton.styleFrom(
                      foregroundColor: isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.error,
                      shape: isEInk ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)) : null,
                    ),
                    onPressed: _handleDelete,
                  ),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                    style: isEInk
                        ? FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFE0DCD3),
                            foregroundColor: const Color(0xFF1A1A18),
                            side: const BorderSide(color: Color(0xFF1A1A18), width: 1),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
                          )
                        : null,
                    onPressed: _handleEdit,
                  ),
                  if (widget.onPeekInBook != null)
                    FilledButton.icon(
                      icon: const Icon(Icons.menu_book_rounded, size: 18),
                      label: const Text('Peek in Book'),
                      style: isEInk
                          ? FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1A1A18),
                              foregroundColor: const Color(0xFFEAE6DF),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
                            )
                          : null,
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
