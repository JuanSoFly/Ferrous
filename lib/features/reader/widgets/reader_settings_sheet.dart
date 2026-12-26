import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/features/settings/app_themes.dart';

AppAmbianceTheme _resolveSheetAmbiance(BuildContext context) {
  AppTheme? currentTheme;
  try {
    currentTheme = context.watch<AppTheme?>();
  } catch (_) {}
  final ctxAmbiance = context.ambiance;
  if (currentTheme != null && ctxAmbiance.appTheme != currentTheme) {
    return AppAmbianceTheme.forTheme(currentTheme);
  }
  return ctxAmbiance;
}

// ==========================================
// E-INK MECHANICAL SWITCH (Preserved Export)
// ==========================================

class KindleSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const KindleSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onChanged != null ? () => onChanged!(!value) : null,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        width: 44,
        height: 24,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: value ? const Color(0xFF1A1A18) : const Color(0xFFEAE6DF),
          borderRadius: BorderRadius.circular(2),
          border: Border.all(
            color: const Color(0xFF1A1A18),
            width: 1.5,
          ),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 100),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: value ? const Color(0xFFEAE6DF) : const Color(0xFF1A1A18),
              borderRadius: BorderRadius.circular(1),
              border: Border.all(
                color: value ? const Color(0xFF1A1A18) : const Color(0xFFEAE6DF),
                width: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ==========================================
// MAIN READER SETTINGS SHEET
// ==========================================

class ReaderSettingsSheet extends StatelessWidget {
  const ReaderSettingsSheet({super.key});

  static TextStyle? _eInkTabLabelStyle;
  static TextStyle? _eInkTabUnselectedLabelStyle;

  static TextStyle _getEInkTabLabelStyle() {
    return _eInkTabLabelStyle ??=
        GoogleFonts.robotoSlab(fontWeight: FontWeight.w700, fontSize: 14);
  }

  static TextStyle _getEInkTabUnselectedLabelStyle() {
    return _eInkTabUnselectedLabelStyle ??=
        GoogleFonts.robotoSlab(fontWeight: FontWeight.w500, fontSize: 14);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;

    return SafeArea(
      top: false,
      child: RepaintBoundary(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: AmbianceSheetFrame(
            showDragHandle: !isEInk,
            child: DefaultTabController(
              length: 3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isEInk) const SizedBox(height: 4),
                  Container(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : ambiance.surface.dividerColor,
                          width: isEInk
                              ? 1.5
                              : ambiance.surface.hairlineBorderWidth,
                        ),
                      ),
                    ),
                    child: TabBar(
                      indicatorSize: TabBarIndicatorSize.tab,
                      indicatorPadding:
                          const EdgeInsets.symmetric(horizontal: 16),
                      indicator: UnderlineTabIndicator(
                        borderSide: BorderSide(
                          color: isEInk
                              ? EInkTokens.carbonInk
                              : theme.colorScheme.primary,
                          width: isConsole ? 2.5 : 3.0,
                        ),
                        borderRadius: (isEInk || isConsole)
                            ? BorderRadius.zero
                            : const BorderRadius.vertical(
                                top: Radius.circular(3),
                              ),
                      ),
                      labelColor: isEInk
                          ? EInkTokens.carbonInk
                          : theme.colorScheme.primary,
                      unselectedLabelColor: isEInk
                          ? EInkTokens.secondaryInk
                          : theme.colorScheme.onSurfaceVariant,
                      labelStyle: isEInk
                          ? _getEInkTabLabelStyle()
                          : (theme.textTheme.labelLarge ?? const TextStyle())
                              .copyWith(fontWeight: FontWeight.w700),
                      unselectedLabelStyle: isEInk
                          ? _getEInkTabUnselectedLabelStyle()
                          : (theme.textTheme.labelLarge ?? const TextStyle())
                              .copyWith(fontWeight: FontWeight.w500),
                      tabs: const [
                        Tab(text: 'Text Options'),
                        Tab(text: 'Page Layout'),
                        Tab(text: 'Book Feel'),
                      ],
                    ),
                  ),
                  const Expanded(
                    child: TabBarView(
                      children: [
                        _TextSettingsTab(),
                        _LayoutSettingsTab(),
                        _BookFeelTab(),
                      ],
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
}

// ==========================================
// 1. TEXT SETTINGS TAB
// ==========================================

class _TextSettingsTab extends StatefulWidget {
  const _TextSettingsTab();

  @override
  State<_TextSettingsTab> createState() => _TextSettingsTabState();
}

class _TextSettingsTabState extends State<_TextSettingsTab>
    with AutomaticKeepAliveClientMixin {
  static const List<String> _previewFonts = [
    'Roboto',
    'Roboto Slab',
    'Merriweather',
    'Lora',
    'Open Sans',
    'Source Sans 3',
    'Literata',
  ];

  static final Map<String, TextStyle> _fontStyleCache = {};
  bool _fontStylesLoaded = _fontStyleCache.length >= _previewFonts.length;
  bool _warmingScheduled = false;
  Timer? _warmFallbackTimer;
  Animation<double>? _routeAnimation;
  double? _draggingFontSize;
  double? _draggingFontWeight;
  String? _pendingFontFamily;
  Timer? _fontSizeDebounceTimer;
  Timer? _fontWeightDebounceTimer;
  Timer? _fontFamilyCoalesceTimer;
  ReaderThemeRepository? _repo;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repo = context.read<ReaderThemeRepository>();
    if (!_fontStylesLoaded && !_warmingScheduled) {
      _warmingScheduled = true;
      final routeAnim = ModalRoute.of(context)?.animation;
      if (routeAnim == null || routeAnim.status == AnimationStatus.completed) {
        _warmFallbackTimer =
            Timer(const Duration(milliseconds: 320), _startIncrementalWarm);
      } else {
        _routeAnimation = routeAnim;
        routeAnim.addStatusListener(_onRouteAnimationStatus);
        _warmFallbackTimer =
            Timer(const Duration(milliseconds: 450), _startIncrementalWarm);
      }
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _startIncrementalWarm();
    }
  }

  Future<void> _startIncrementalWarm() async {
    _warmFallbackTimer?.cancel();
    _warmFallbackTimer = null;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = null;
    if (!mounted || _fontStylesLoaded) return;

    for (final font in _previewFonts) {
      if (!mounted) return;
      if (!_fontStyleCache.containsKey(font)) {
        try {
          _fontStyleCache[font] = GoogleFonts.getFont(font);
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    }
    if (!mounted) return;
    setState(() {
      _fontStylesLoaded = true;
    });
  }

  @override
  void dispose() {
    _warmFallbackTimer?.cancel();
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = null;
    _fontSizeDebounceTimer?.cancel();
    _fontWeightDebounceTimer?.cancel();
    if (_fontFamilyCoalesceTimer?.isActive ?? false) {
      _fontFamilyCoalesceTimer?.cancel();
      final pending = _pendingFontFamily;
      _pendingFontFamily = null;
      if (pending != null) {
        _repo?.setFontFamily(pending);
      }
    } else {
      _fontFamilyCoalesceTimer?.cancel();
    }
    super.dispose();
  }

  void _onFontFamilyTapped(ReaderThemeRepository repo, String font, String currentFont) {
    if (font == currentFont) return;
    _fontFamilyCoalesceTimer?.cancel();
    setState(() => _pendingFontFamily = font);
    _fontFamilyCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingFontFamily;
      _pendingFontFamily = null;
      if (pending != null) {
        repo.setFontFamily(pending);
      }
    });
  }

  TextStyle? _getFontStyle(String font) {
    if (!_fontStylesLoaded) return null;
    return _fontStyleCache[font];
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final textConfig = context.select<
        ReaderThemeRepository,
        ({
          double fontSize,
          String fontFamily,
          int fontWeight,
          double wordSpacing,
        })>(
      (r) => (
        fontSize: r.config.fontSize,
        fontFamily: r.config.fontFamily,
        fontWeight: r.config.fontWeight,
        wordSpacing: r.config.wordSpacing,
      ),
    );
    final repo = _repo ?? context.read<ReaderThemeRepository>();
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;

    final displayFontSize = _draggingFontSize ?? textConfig.fontSize;
    final displayFontFamily = _pendingFontFamily ?? textConfig.fontFamily;
    final displayFontWeight = (_draggingFontWeight ?? textConfig.fontWeight.toDouble()).round();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      children: [
        _buildSectionTitle(theme, 'Font Size', '${displayFontSize.toStringAsFixed(0)} px', isEInk: isEInk),
        const SizedBox(height: 8),
        Row(
          children: [
            AmbianceStepButton(
              icon: Icons.remove,
              tooltip: 'Decrease font size',
              onPressed: () {
                _fontSizeDebounceTimer?.cancel();
                final next = (displayFontSize - 2).clamp(12.0, 100.0);
                repo.setFontSize(next);
                setState(() => _draggingFontSize = null);
              },
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildSlider(
                context: context,
                theme: theme,
                isEInk: isEInk,
                value: displayFontSize.clamp(12.0, 100.0),
                min: 12.0,
                max: 100.0,
                divisions: ((100 - 12) / 2).round(),
                onChanged: (val) {
                  _fontSizeDebounceTimer?.cancel();
                  setState(() => _draggingFontSize = val);
                  _fontSizeDebounceTimer = Timer(const Duration(milliseconds: 300), () {
                    repo.setFontSize(val);
                  });
                },
                onChangeEnd: (val) {
                  _fontSizeDebounceTimer?.cancel();
                  repo.setFontSize(val);
                  setState(() => _draggingFontSize = null);
                },
              ),
            ),
            const SizedBox(width: 6),
            AmbianceStepButton(
              icon: Icons.add,
              tooltip: 'Increase font size',
              onPressed: () {
                _fontSizeDebounceTimer?.cancel();
                final next = (displayFontSize + 2).clamp(12.0, 100.0);
                repo.setFontSize(next);
                setState(() => _draggingFontSize = null);
              },
            ),
          ],
        ),

        const SizedBox(height: 24),
        _buildSectionTitle(theme, 'Font Family', displayFontFamily, isEInk: isEInk),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _previewFonts.map((font) {
            final isSelected = displayFontFamily == font;
            if (isEInk) {
              return Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _onFontFamilyTapped(repo, font, displayFontFamily),
                  borderRadius: BorderRadius.circular(2),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface,
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(
                        color: EInkTokens.carbonInk,
                        width: isSelected ? 1.5 : 1,
                      ),
                    ),
                    child: Text(
                      font,
                      style: (_getFontStyle(font) ?? const TextStyle()).copyWith(
                        fontSize: 13,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                        color: isSelected ? EInkTokens.paperSurface : EInkTokens.carbonInk,
                      ),
                    ),
                  ),
                ),
              );
            }
            final chipRadius = BorderRadius.circular(ambiance.radius.pill);
            return Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _onFontFamilyTapped(repo, font, displayFontFamily),
                borderRadius: chipRadius,
                child: AnimatedContainer(
                  duration: ambiance.motion.effectiveDuration(
                    context,
                    ambiance.motion.microDuration,
                  ),
                  curve: ambiance.motion.enterCurve,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? theme.colorScheme.primary.withValues(alpha: 0.16)
                        : ambiance.surface.secondarySurface,
                    borderRadius: chipRadius,
                    border: Border.all(
                      color: isSelected
                          ? ambiance.surface.activeBorderColor
                          : ambiance.surface.borderColor,
                      width: isSelected
                          ? ambiance.surface.structuralBorderWidth
                          : ambiance.surface.hairlineBorderWidth,
                    ),
                  ),
                  child: Text(
                    font,
                    style: (_getFontStyle(font) ?? const TextStyle()).copyWith(
                      fontSize: 13,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                      color: isSelected
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),

        const SizedBox(height: 24),
        _buildSectionTitle(theme, 'Font Weight / Thickness', _fontWeightLabel(displayFontWeight), isEInk: isEInk),
        _buildSlider(
          context: context,
          theme: theme,
          isEInk: isEInk,
          value: displayFontWeight.toDouble().clamp(100.0, 900.0),
          min: 100,
          max: 900,
          divisions: 8,
          onChanged: (val) {
            _fontWeightDebounceTimer?.cancel();
            setState(() => _draggingFontWeight = val);
            _fontWeightDebounceTimer = Timer(const Duration(milliseconds: 300), () {
              repo.setFontWeight(val.round());
            });
          },
          onChangeEnd: (val) {
            _fontWeightDebounceTimer?.cancel();
            repo.setFontWeight(val.round());
            setState(() => _draggingFontWeight = null);
          },
        ),
      ],
    );
  }

  String _fontWeightLabel(int weight) {
    switch (weight) {
      case 100: return 'Thin';
      case 200: return 'Extra Light';
      case 300: return 'Light';
      case 400: return 'Normal';
      case 500: return 'Medium';
      case 600: return 'Semi Bold';
      case 700: return 'Bold';
      case 800: return 'Extra Bold';
      case 900: return 'Black';
      default: return weight.toString();
    }
  }
}

// ==========================================
// 2. LAYOUT SETTINGS TAB
// ==========================================

class _LayoutSettingsTab extends StatefulWidget {
  const _LayoutSettingsTab();

  @override
  State<_LayoutSettingsTab> createState() => _LayoutSettingsTabState();
}

class _LayoutSettingsTabState extends State<_LayoutSettingsTab>
    with AutomaticKeepAliveClientMixin {
  double? _draggingLineHeight;
  double? _draggingParagraphSpacing;
  String? _pendingTextAlign;
  bool? _pendingParagraphIndent;
  bool? _pendingHyphenation;
  bool? _pendingPageMargins;
  bool? _pendingPublisherStyles;
  Timer? _lineHeightDebounceTimer;
  Timer? _paragraphSpacingDebounceTimer;
  Timer? _textAlignCoalesceTimer;
  Timer? _paragraphIndentCoalesceTimer;
  Timer? _hyphenationCoalesceTimer;
  Timer? _pageMarginsCoalesceTimer;
  Timer? _publisherStylesCoalesceTimer;
  ReaderThemeRepository? _repo;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repo = context.read<ReaderThemeRepository>();
  }

  @override
  void dispose() {
    _lineHeightDebounceTimer?.cancel();
    _paragraphSpacingDebounceTimer?.cancel();
    if (_textAlignCoalesceTimer?.isActive ?? false) {
      _textAlignCoalesceTimer?.cancel();
      final pending = _pendingTextAlign;
      _pendingTextAlign = null;
      if (pending != null) _repo?.setTextAlign(pending);
    } else {
      _textAlignCoalesceTimer?.cancel();
    }
    if (_paragraphIndentCoalesceTimer?.isActive ?? false) {
      _paragraphIndentCoalesceTimer?.cancel();
      final pending = _pendingParagraphIndent;
      _pendingParagraphIndent = null;
      if (pending != null && _repo != null && _repo!.config.paragraphIndent != pending) {
        _repo!.toggleParagraphIndent();
      }
    } else {
      _paragraphIndentCoalesceTimer?.cancel();
    }
    if (_hyphenationCoalesceTimer?.isActive ?? false) {
      _hyphenationCoalesceTimer?.cancel();
      final pending = _pendingHyphenation;
      _pendingHyphenation = null;
      if (pending != null && _repo != null && _repo!.config.hyphenation != pending) {
        _repo!.toggleHyphenation();
      }
    } else {
      _hyphenationCoalesceTimer?.cancel();
    }
    if (_pageMarginsCoalesceTimer?.isActive ?? false) {
      _pageMarginsCoalesceTimer?.cancel();
      final pending = _pendingPageMargins;
      _pendingPageMargins = null;
      if (pending != null && _repo != null && _repo!.config.pageMargins != pending) {
        _repo!.togglePageMargins();
      }
    } else {
      _pageMarginsCoalesceTimer?.cancel();
    }
    if (_publisherStylesCoalesceTimer?.isActive ?? false) {
      _publisherStylesCoalesceTimer?.cancel();
      final pending = _pendingPublisherStyles;
      _pendingPublisherStyles = null;
      if (pending != null) _repo?.setPublisherStyles(pending);
    } else {
      _publisherStylesCoalesceTimer?.cancel();
    }
    super.dispose();
  }

  void _onTextAlignTapped(ReaderThemeRepository repo, String align, String currentAlign) {
    if (align == currentAlign) return;
    _textAlignCoalesceTimer?.cancel();
    setState(() => _pendingTextAlign = align);
    _textAlignCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingTextAlign;
      _pendingTextAlign = null;
      if (pending != null) {
        repo.setTextAlign(pending);
      }
    });
  }

  void _onParagraphIndentChanged(ReaderThemeRepository repo, bool next) {
    _paragraphIndentCoalesceTimer?.cancel();
    setState(() => _pendingParagraphIndent = next);
    _paragraphIndentCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingParagraphIndent;
      _pendingParagraphIndent = null;
      if (pending != null && repo.config.paragraphIndent != pending) {
        repo.toggleParagraphIndent();
      }
    });
  }

  void _onHyphenationChanged(ReaderThemeRepository repo, bool next) {
    _hyphenationCoalesceTimer?.cancel();
    setState(() => _pendingHyphenation = next);
    _hyphenationCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingHyphenation;
      _pendingHyphenation = null;
      if (pending != null && repo.config.hyphenation != pending) {
        repo.toggleHyphenation();
      }
    });
  }

  void _onPageMarginsChanged(ReaderThemeRepository repo, bool next) {
    _pageMarginsCoalesceTimer?.cancel();
    setState(() => _pendingPageMargins = next);
    _pageMarginsCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingPageMargins;
      _pendingPageMargins = null;
      if (pending != null && repo.config.pageMargins != pending) {
        repo.togglePageMargins();
      }
    });
  }

  void _onPublisherStylesChanged(ReaderThemeRepository repo, bool next) {
    _publisherStylesCoalesceTimer?.cancel();
    setState(() => _pendingPublisherStyles = next);
    _publisherStylesCoalesceTimer = Timer(const Duration(milliseconds: 60), () {
      final pending = _pendingPublisherStyles;
      _pendingPublisherStyles = null;
      if (pending != null) {
        repo.setPublisherStyles(pending);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final layoutConfig = context.select<
        ReaderThemeRepository,
        ({
          double lineHeight,
          double paragraphSpacing,
          bool paragraphIndent,
          String textAlign,
          bool hyphenation,
          bool pageMargins,
          bool usePublisherStyles,
        })>(
      (r) => (
        lineHeight: r.config.lineHeight,
        paragraphSpacing: r.config.paragraphSpacing,
        paragraphIndent: r.config.paragraphIndent,
        textAlign: r.config.textAlign,
        hyphenation: r.config.hyphenation,
        pageMargins: r.config.pageMargins,
        usePublisherStyles: r.config.usePublisherStyles,
      ),
    );
    final repo = _repo ?? context.read<ReaderThemeRepository>();
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;

    final safeLineHeight = ReaderThemeConfig.sanitizeLineHeight(layoutConfig.lineHeight);
    final displayLineHeight = _draggingLineHeight ?? safeLineHeight;
    final displayParagraphSpacing = _draggingParagraphSpacing ?? layoutConfig.paragraphSpacing;
    final displayTextAlign = _pendingTextAlign ?? layoutConfig.textAlign;
    final displayParagraphIndent = _pendingParagraphIndent ?? layoutConfig.paragraphIndent;
    final displayHyphenation = _pendingHyphenation ?? layoutConfig.hyphenation;
    final displayPageMargins = _pendingPageMargins ?? layoutConfig.pageMargins;
    final displayPublisherStyles = _pendingPublisherStyles ?? layoutConfig.usePublisherStyles;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      children: [
        _buildSectionTitle(theme, 'Line Spacing', '${displayLineHeight.toStringAsFixed(2)}x', isEInk: isEInk),
        _buildSlider(
          context: context,
          theme: theme,
          isEInk: isEInk,
          value: displayLineHeight.clamp(1.0, 2.2),
          min: 1.0,
          max: 2.2,
          divisions: 24,
          onChanged: (val) {
            _lineHeightDebounceTimer?.cancel();
            setState(() => _draggingLineHeight = val);
            _lineHeightDebounceTimer = Timer(const Duration(milliseconds: 300), () {
              repo.setLineHeight(val);
            });
          },
          onChangeEnd: (val) {
            _lineHeightDebounceTimer?.cancel();
            repo.setLineHeight(val);
            setState(() => _draggingLineHeight = null);
          },
        ),

        const SizedBox(height: 12),
        _buildSectionTitle(theme, 'Paragraph Spacing', '${displayParagraphSpacing.round()} px', isEInk: isEInk),
        _buildSlider(
          context: context,
          theme: theme,
          isEInk: isEInk,
          value: displayParagraphSpacing.clamp(0.0, 50.0),
          min: 0.0,
          max: 50.0,
          divisions: 20,
          onChanged: (val) {
            _paragraphSpacingDebounceTimer?.cancel();
            setState(() => _draggingParagraphSpacing = val);
            _paragraphSpacingDebounceTimer = Timer(const Duration(milliseconds: 300), () {
              repo.setParagraphSpacing(val);
            });
          },
          onChangeEnd: (val) {
            _paragraphSpacingDebounceTimer?.cancel();
            repo.setParagraphSpacing(val);
            setState(() => _draggingParagraphSpacing = null);
          },
        ),

        _buildSwitchTile(
          context: context,
          theme: theme,
          isEInk: isEInk,
          title: 'Paragraph Indentation',
          value: displayParagraphIndent,
          onChanged: (val) => _onParagraphIndentChanged(repo, val),
        ),

        Divider(
          height: 24,
          thickness: isEInk ? 1 : 0.5,
          color: isEInk ? const Color(0xFF9E9A90) : null,
        ),

        _buildSectionTitle(theme, 'Text Alignment', displayTextAlign.toUpperCase(), isEInk: isEInk),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _AlignButton(icon: Icons.format_align_left, value: 'left', groupValue: displayTextAlign, onChanged: (val) => _onTextAlignTapped(repo, val, displayTextAlign)),
              _AlignButton(icon: Icons.format_align_center, value: 'center', groupValue: displayTextAlign, onChanged: (val) => _onTextAlignTapped(repo, val, displayTextAlign)),
              _AlignButton(icon: Icons.format_align_right, value: 'right', groupValue: displayTextAlign, onChanged: (val) => _onTextAlignTapped(repo, val, displayTextAlign)),
              _AlignButton(icon: Icons.format_align_justify, value: 'justify', groupValue: displayTextAlign, onChanged: (val) => _onTextAlignTapped(repo, val, displayTextAlign)),
            ],
          ),
        ),

        Divider(
          height: 32,
          thickness: isEInk ? 1 : 0.5,
          color: isEInk ? const Color(0xFF9E9A90) : null,
        ),

        _buildSwitchTile(
          context: context,
          theme: theme,
          isEInk: isEInk,
          title: 'Hyphenation',
          subtitle: 'Break long words across lines with hyphens',
          value: displayHyphenation,
          onChanged: (val) => _onHyphenationChanged(repo, val),
        ),

        _buildSwitchTile(
          context: context,
          theme: theme,
          isEInk: isEInk,
          title: 'Page Margins',
          subtitle: 'Show standard margins around text',
          value: displayPageMargins,
          onChanged: (val) => _onPageMarginsChanged(repo, val),
        ),

        _buildSwitchTile(
          context: context,
          theme: theme,
          isEInk: isEInk,
          title: 'Publisher Styles',
          subtitle: 'Preserve original book formatting, epigraphs, and headings',
          value: displayPublisherStyles,
          onChanged: (val) => _onPublisherStylesChanged(repo, val),
        ),
      ],
    );
  }
}

// ==========================================
// 3. BOOK FEEL TAB
// ==========================================

class _BookFeelTab extends StatefulWidget {
  const _BookFeelTab();

  @override
  State<_BookFeelTab> createState() => _BookFeelTabState();
}

class _BookFeelTabState extends State<_BookFeelTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final feelConfig = context.select<
        ReaderThemeRepository,
        ({
          bool pageFlip,
          String paperTexture,
          bool showBookSpine,
        })>(
      (r) => (
        pageFlip: r.config.pageFlip,
        paperTexture: r.config.paperTexture,
        showBookSpine: r.config.showBookSpine,
      ),
    );
    final repo = context.read<ReaderThemeRepository>();
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      children: [
        // 1. Realistic Books Page Turn animation toggle
        _buildSectionHeader(theme, 'PAGE TURN ANIMATION', Icons.auto_stories, isEInk: isEInk),
        const SizedBox(height: 8),
        AmbianceSurfaceCard(
          ambianceOverride: ambiance,
          backgroundColor: isEInk
              ? EInkTokens.paperSecondary
              : ambiance.surface.secondarySurface,
          borderColor:
              isEInk ? EInkTokens.carbonInk : ambiance.surface.borderColor,
          borderWidth: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          child: _buildSwitchTile(
            context: context,
            theme: theme,
            isEInk: isEInk,
            title: 'Realistic Books Page Turn',
            subtitle: 'Realistic 3D curl animation with dynamic paper lighting and shadows when swiping pages',
            value: feelConfig.pageFlip,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ambiance.radius.card),
            ),
            onChanged: (val) => repo.setPageFlip(val),
          ),
        ),

        const SizedBox(height: 24),

        // 2. Background Paper Texture Options
        _buildSectionHeader(theme, 'REAL BOOK BACKGROUND TEXTURE', Icons.wallpaper, isEInk: isEInk),
        const SizedBox(height: 6),
        Text(
          'Choose an authentic book paper texture to make the entire screen look and feel like a real book.',
          style: TextStyle(
            fontSize: 12,
            color: isEInk ? EInkTokens.secondaryInk : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 12),

        ...BookTextures.all.map((texture) {
          final isSelected = feelConfig.paperTexture == texture.id;
          return _TextureCard(
            texture: texture,
            isSelected: isSelected,
            onTap: () => repo.setPaperTexture(texture.id),
          );
        }),

        const SizedBox(height: 20),

        // 3. Physical Book Details & Depth
        _buildSectionHeader(theme, 'PHYSICAL BOOK DETAILS', Icons.menu_book, isEInk: isEInk),
        const SizedBox(height: 8),
        AmbianceSurfaceCard(
          ambianceOverride: ambiance,
          backgroundColor: isEInk
              ? EInkTokens.paperSecondary
              : ambiance.surface.secondarySurface,
          borderColor:
              isEInk ? EInkTokens.carbonInk : ambiance.surface.borderColor,
          borderWidth: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          child: _buildSwitchTile(
            context: context,
            theme: theme,
            isEInk: isEInk,
            title: 'Book Spine & Page Edges',
            subtitle: 'Show realistic book binding gutter shadow and stacked paper leaf edges along the margins',
            value: feelConfig.showBookSpine,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ambiance.radius.card),
            ),
            onChanged: (_) => repo.toggleBookSpine(),
          ),
        ),
      ],
    );
  }

  Widget _buildSectionHeader(ThemeData theme, String title, IconData icon, {bool isEInk = false}) {
    final color = isEInk ? const Color(0xFF1A1A18) : theme.colorScheme.primary;
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

// ==========================================
// TEXTURE CARD WIDGET
// ==========================================

class _TextureCard extends StatelessWidget {
  final BookTextureInfo texture;
  final bool isSelected;
  final VoidCallback onTap;

  const _TextureCard({
    required this.texture,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;
    final bool sharpSwatch = isEInk || ambiance.appTheme == AppTheme.console;

    final Color swatchColor = texture.id == BookTextures.none
        ? (isEInk ? EInkTokens.paperSurface : theme.scaffoldBackgroundColor)
        : texture.baseColor;

    return Padding(
      padding: EdgeInsets.only(bottom: isEInk ? 8 : 10),
      child: AmbianceSurfaceCard(
        ambianceOverride: ambiance,
        isSelected: isSelected,
        onTap: onTap,
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: isEInk ? 10 : 12),
        backgroundColor: isEInk
            ? (isSelected ? const Color(0xFFD5D0C5) : EInkTokens.paperSecondary)
            : null,
        borderColor: isEInk
            ? (isSelected ? EInkTokens.carbonInk : EInkTokens.hairlineInk)
            : null,
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: swatchColor,
                shape: sharpSwatch ? BoxShape.rectangle : BoxShape.circle,
                borderRadius: sharpSwatch ? BorderRadius.circular(2) : null,
                border: Border.all(
                  color: isEInk
                      ? EInkTokens.carbonInk
                      : (isSelected
                          ? theme.colorScheme.primary.withValues(alpha: 0.7)
                          : ambiance.surface.borderColor),
                  width: isEInk ? 1.0 : 1.5,
                ),
              ),
              child: Center(
                child: Icon(
                  Icons.menu_book,
                  size: 18,
                  color: texture.id == BookTextures.none
                      ? (isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface)
                      : (isEInk
                          ? (texture.isDark ? Colors.white70 : EInkTokens.carbonInk)
                          : texture.textColor.withValues(alpha: 0.7)),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    texture.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                      color: isEInk ? EInkTokens.carbonInk : null,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    texture.subtitle,
                    style: TextStyle(
                      fontSize: 11,
                      color: isEInk
                          ? EInkTokens.secondaryInk
                          : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
                    ),
                  ),
                ],
              ),
            ),
            if (isSelected)
              AmbianceSelectionCheckbox(
                isSelected: true,
                ambianceOverride: ambiance,
              ),
          ],
        ),
      ),
    );
  }
}

// ==========================================
// ALIGN BUTTON WIDGET
// ==========================================

class _AlignButton extends StatelessWidget {
  final IconData icon;
  final String value;
  final String groupValue;
  final Function(String) onChanged;

  const _AlignButton({
    required this.icon,
    required this.value,
    required this.groupValue,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isSelected = value == groupValue;
    final theme = Theme.of(context);
    final ambiance = _resolveSheetAmbiance(context);
    final isEInk = ambiance.isEInk;
    final radius = BorderRadius.circular(ambiance.radius.control);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onChanged(value),
        borderRadius: radius,
        child: AnimatedContainer(
          duration: ambiance.motion.effectiveDuration(
            context,
            ambiance.motion.microDuration,
          ),
          curve: ambiance.motion.enterCurve,
          width: 64,
          height: 42,
          decoration: BoxDecoration(
            color: isEInk
                ? (isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface)
                : (isSelected
                    ? theme.colorScheme.primary
                    : ambiance.surface.secondarySurface),
            borderRadius: radius,
            border: Border.all(
              color: isEInk
                  ? EInkTokens.carbonInk
                  : (isSelected
                      ? ambiance.surface.activeBorderColor
                      : ambiance.surface.borderColor),
              width: isSelected
                  ? ambiance.surface.structuralBorderWidth
                  : ambiance.surface.hairlineBorderWidth,
            ),
          ),
          child: Icon(
            icon,
            color: isEInk
                ? (isSelected ? EInkTokens.paperSurface : EInkTokens.carbonInk)
                : (isSelected
                    ? theme.colorScheme.onPrimary
                    : theme.colorScheme.onSurface),
            size: 20,
          ),
        ),
      ),
    );
  }
}

// ==========================================
// SHARED HELPER BUILDERS
// ==========================================

Widget _buildSectionTitle(ThemeData theme, String title, String value, {bool isEInk = false}) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4.0),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
              color: isEInk ? EInkTokens.carbonInk : null,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: TextStyle(
            color: isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ],
    ),
  );
}

Widget _buildSlider({
  required BuildContext context,
  required ThemeData theme,
  required bool isEInk,
  required double value,
  required double min,
  required double max,
  required int divisions,
  required ValueChanged<double> onChanged,
  ValueChanged<double>? onChangeEnd,
}) {
  return AmbianceSlider(
    value: value,
    min: min,
    max: max,
    divisions: divisions,
    onChanged: onChanged,
    onChangeEnd: onChangeEnd,
  );
}

Widget _buildSwitchTile({
  required BuildContext context,
  required ThemeData theme,
  required bool isEInk,
  required String title,
  String? subtitle,
  required bool value,
  required ValueChanged<bool>? onChanged,
  ShapeBorder? shape,
}) {
  final ambiance = _resolveSheetAmbiance(context);
  return Material(
    type: MaterialType.transparency,
    child: ListTile(
      shape: shape ??
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ambiance.radius.control),
          ),
      contentPadding: EdgeInsets.symmetric(
        horizontal: isEInk ? 4 : 12,
        vertical: 2,
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: isEInk ? FontWeight.w600 : FontWeight.w500,
          color: isEInk ? EInkTokens.carbonInk : null,
        ),
      ),
      subtitle: subtitle != null
          ? Text(
              subtitle,
              style: TextStyle(
                fontSize: 11,
                color: isEInk ? EInkTokens.secondaryInk : null,
              ),
            )
          : null,
      trailing: AmbianceSwitch(
        value: value,
        onChanged: onChanged,
        ambianceOverride: ambiance,
        semanticsLabel: title,
      ),
      onTap: onChanged != null ? () => onChanged(!value) : null,
    ),
  );
}
