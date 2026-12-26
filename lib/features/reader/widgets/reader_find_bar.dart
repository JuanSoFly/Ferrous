import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/features/reader/controllers/chapter_search_controller.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Floating, non-blocking Find in Chapter / Document bar for EPUB, MOBI, TXT,
/// and DOCX (`HtmlReaderScreen`) readers.
class ReaderFindBar extends StatefulWidget {
  final ChapterSearchController searchController;
  final String hintText;
  final void Function(String query, {bool immediate}) onQueryChanged;
  final VoidCallback onClose;

  const ReaderFindBar({
    super.key,
    required this.searchController,
    this.hintText = 'Find in chapter...',
    required this.onQueryChanged,
    required this.onClose,
  });

  @override
  State<ReaderFindBar> createState() => _ReaderFindBarState();
}

class _ReaderFindBarState extends State<ReaderFindBar> {
  late final TextEditingController _textController;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.searchController.query);
    _focusNode = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final contextAmbiance = context.ambiance;
    final ambiance = (currentTheme != null && contextAmbiance.appTheme != currentTheme)
        ? AppAmbianceTheme.forTheme(currentTheme)
        : contextAmbiance;
    final bool isEInk = ambiance.isEInk;

    final bgColor = isEInk
        ? EInkTokens.paperSurface
        : ambiance.preserveTrueBlackOled
            ? Colors.black
            : ambiance.surface.primarySurface.withValues(alpha: 0.97);
    final fgColor = isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final mutedColor = isEInk
        ? EInkTokens.secondaryInk
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72);
    final borderColor = isEInk
        ? EInkTokens.carbonInk
        : (ambiance.appTheme == AppTheme.console
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);
    final double barRadius = ambiance.radius.control;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: AmbianceSurfaceCard(
            ambianceOverride: ambiance,
            backgroundColor: bgColor,
            borderColor: borderColor,
            borderWidth: isEInk ? 2.0 : ambiance.surface.structuralBorderWidth,
            dimensionRadius: barRadius,
            showShadow: !isEInk,
            child: Material(
              type: MaterialType.transparency,
              child: ListenableBuilder(
              listenable: widget.searchController,
              builder: (context, _) {
                final sc = widget.searchController;
                final hasText = _textController.text.isNotEmpty;
                final hasMatches = sc.matchCount > 0;
                final canNavigate = hasMatches && !sc.isSearching;
                final countLabel = !hasText
                    ? ''
                    : sc.isSearching
                        ? '...'
                        : hasMatches
                            ? '${sc.activeIndex + 1} / ${sc.isCapped ? '2000+' : sc.matchCount}'
                            : '0 / 0';

                return SizedBox(
                  height: 48,
                  child: Row(
                    children: [
                      const SizedBox(width: 12),
                      if (sc.isSearching)
                        isEInk
                            ? Icon(Icons.hourglass_empty, size: 17, color: fgColor)
                            : SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: fgColor,
                                ),
                              )
                      else
                        Icon(Icons.search, size: 19, color: mutedColor),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('reader_find_input'),
                          controller: _textController,
                          focusNode: _focusNode,
                          textInputAction: TextInputAction.search,
                          style: (theme.textTheme.bodyMedium ?? const TextStyle())
                              .copyWith(color: fgColor, fontSize: 14),
                          decoration: InputDecoration(
                            hintText: widget.hintText,
                            hintStyle: TextStyle(color: mutedColor, fontSize: 14),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                          onChanged: (value) {
                            widget.onQueryChanged(value, immediate: false);
                          },
                          onSubmitted: (value) {
                            if (value.trim().isEmpty) return;
                            if (sc.isSearching ||
                                sc.query != value ||
                                sc.matches.isEmpty) {
                              widget.onQueryChanged(value, immediate: true);
                            } else {
                              sc.nextMatch();
                            }
                            _focusNode.requestFocus();
                          },
                        ),
                      ),
                      if (countLabel.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            countLabel,
                            key: const ValueKey('reader_find_counter'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: hasMatches || sc.isSearching || !hasText
                                  ? mutedColor
                                  : (isEInk
                                      ? EInkTokens.carbonInk
                                      : theme.colorScheme.error),
                            ),
                          ),
                        ),
                      if (hasText)
                        IconButton(
                          icon: Icon(Icons.backspace_outlined, size: 17, color: mutedColor),
                          tooltip: 'Clear search',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            _textController.clear();
                            widget.onQueryChanged('', immediate: true);
                            _focusNode.requestFocus();
                          },
                        ),
                      IconButton(
                        key: const ValueKey('reader_find_prev'),
                        icon: const Icon(Icons.keyboard_arrow_up, size: 22),
                        color: canNavigate ? fgColor : mutedColor.withValues(alpha: 0.4),
                        tooltip: 'Previous match',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                        padding: EdgeInsets.zero,
                        onPressed: canNavigate
                            ? () {
                                HapticFeedback.selectionClick();
                                sc.previousMatch();
                              }
                            : null,
                      ),
                      IconButton(
                        key: const ValueKey('reader_find_next'),
                        icon: const Icon(Icons.keyboard_arrow_down, size: 22),
                        color: canNavigate ? fgColor : mutedColor.withValues(alpha: 0.4),
                        tooltip: 'Next match',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                        padding: EdgeInsets.zero,
                        onPressed: canNavigate
                            ? () {
                                HapticFeedback.selectionClick();
                                sc.nextMatch();
                              }
                            : null,
                      ),
                      IconButton(
                        key: const ValueKey('reader_find_close'),
                        icon: const Icon(Icons.close, size: 20),
                        color: fgColor,
                        tooltip: 'Close search',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                        padding: EdgeInsets.zero,
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          widget.onClose();
                        },
                      ),
                      const SizedBox(width: 2),
                    ],
                  ),
                );
              },
            ),
            ),
          ),
        ),
      ),
    );
  }
}
