import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/utils/annotation_color_palette.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/settings/app_themes.dart';

class AnnotationDialog extends StatefulWidget {
  final String selectedText;
  final String? initialNote;
  final int? initialColor;

  const AnnotationDialog({
    super.key,
    required this.selectedText,
    this.initialNote,
    this.initialColor,
  });

  @override
  State<AnnotationDialog> createState() => _AnnotationDialogState();
}

class _AnnotationDialogState extends State<AnnotationDialog> {
  late final TextEditingController _noteController;
  late int _selectedColor;

  @override
  void initState() {
    super.initState();
    _noteController = TextEditingController(text: widget.initialNote ?? '');
    _selectedColor =
        widget.initialColor ?? AnnotationColorPalette.standardColors.first;
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  bool get _isEditing =>
      widget.initialNote != null || widget.initialColor != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final bool sharp = isEInk || ambiance.appTheme == AppTheme.console;

    final colorOptions =
        AnnotationColorPalette.swatchesForTheme(ambiance.appTheme);
    final activeColor = AnnotationColorPalette.resolveColorForTheme(
      ambiance.appTheme,
      _selectedColor,
    );
    final leftBar = AnnotationColorPalette.leftBarFor(
      ambiance.appTheme,
      activeColor,
    );
    final quoteFg = isEInk
        ? AnnotationColorPalette.eInkForegroundFor(activeColor)
        : theme.colorScheme.onSurface;

    return AmbianceDialogFrame(
      title: Text(_isEditing ? 'Edit Annotation' : 'Add Annotation'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isEInk
                    ? Color(activeColor)
                    : Color(activeColor).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(ambiance.radius.control),
                border: isEInk
                    ? Border(
                        left: BorderSide(color: leftBar, width: 3.5),
                        top: const BorderSide(
                          color: AnnotationColorPalette.eInkBorderMuted,
                          width: 1,
                        ),
                        right: const BorderSide(
                          color: AnnotationColorPalette.eInkBorderMuted,
                          width: 1,
                        ),
                        bottom: const BorderSide(
                          color: AnnotationColorPalette.eInkBorderMuted,
                          width: 1,
                        ),
                      )
                    : Border(
                        left: BorderSide(color: leftBar, width: 4),
                      ),
              ),
              child: Text(
                widget.selectedText,
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                  fontStyle: FontStyle.italic,
                  color: quoteFg,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Note (Optional)',
              style: (theme.textTheme.labelLarge ?? const TextStyle()).copyWith(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _noteController,
              style: isEInk ? const TextStyle(color: EInkTokens.carbonInk) : null,
              decoration: InputDecoration(
                hintText: 'Enter your thoughts...',
                filled: true,
                fillColor: ambiance.surface.secondarySurface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(ambiance.radius.control),
                  borderSide: BorderSide(
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : ambiance.surface.borderColor,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(ambiance.radius.control),
                  borderSide: BorderSide(
                    color: isEInk
                        ? EInkTokens.carbonInk
                        : ambiance.surface.borderColor,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(ambiance.radius.control),
                  borderSide: BorderSide(
                    color: ambiance.surface.activeBorderColor,
                    width: 1.5,
                  ),
                ),
              ),
              maxLines: 3,
            ),
            const SizedBox(height: 16),
            Text(
              'Color',
              style: (theme.textTheme.labelLarge ?? const TextStyle()).copyWith(
                color: isEInk
                    ? EInkTokens.carbonInk
                    : theme.colorScheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: colorOptions.map((color) {
                final isSelected = activeColor == color;
                final checkColor = AnnotationColorPalette.foregroundFor(
                  ambiance.appTheme,
                  color,
                );
                return GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _selectedColor = color);
                  },
                  child: AnimatedContainer(
                    duration: ambiance.motion.effectiveDuration(
                      context,
                      ambiance.motion.microDuration,
                    ),
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: Color(color),
                      borderRadius: BorderRadius.circular(sharp ? 2.0 : 17.0),
                      border: Border.all(
                        color: isSelected
                            ? (isEInk
                                ? EInkTokens.carbonInk
                                : theme.colorScheme.onSurface)
                            : ambiance.surface.borderColor,
                        width: isSelected ? 2.5 : 1.0,
                      ),
                    ),
                    child: isSelected
                        ? Icon(Icons.check, size: 16, color: checkColor)
                        : null,
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
      actions: [
        AmbianceActionButton(
          label: 'Cancel',
          compact: true,
          onPressed: () => Navigator.pop(context),
        ),
        AmbianceActionButton(
          label: _isEditing ? 'Update' : 'Save',
          isPrimary: true,
          compact: true,
          onPressed: () {
            Navigator.pop(context, <String, dynamic>{
              'note': _noteController.text.trim(),
              'color': activeColor,
            });
          },
        ),
      ],
    );
  }
}
