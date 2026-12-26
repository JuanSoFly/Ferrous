import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Memory-sized circular (or rounded) book cover avatar used across the
/// expanded Floating Reading Bubbles strip, drag overlay, and quick picker.
///
/// Decodes local cover art at `(58 * dpr).round()` pixels so strip heads and
/// dragged heads share a single tiny decoded texture, applies
/// [EInkTokens.coverFilter] in E-Ink mode, and falls back to the deterministic
/// title-hash gradient monogram matching `BookCover` and native `BubbleHeadView`.
class BubbleBookAvatar extends StatefulWidget {
  final String title;
  final String? coverPath;
  final double size;
  final bool? isEInkOverride;
  final BorderRadius? borderRadius;

  const BubbleBookAvatar({
    super.key,
    required this.title,
    this.coverPath,
    this.size = 52.0,
    this.isEInkOverride,
    this.borderRadius,
  });

  /// Exact 6 preset gradients matching `BookCover._presetGradients` and
  /// native `BubbleHeadView.PRESET_GRADIENTS`.
  static const List<List<Color>> presetGradients = <List<Color>>[
    <Color>[Color(0xFFE0623A), Color(0xFF8C1D18)], // Rust/Dark Red
    <Color>[Color(0xFF2B5C8F), Color(0xFF132F50)], // Blue/Navy
    <Color>[Color(0xFF6B4A8F), Color(0xFF381A5C)], // Purple/Indigo
    <Color>[Color(0xFF3B8253), Color(0xFF144D2B)], // Green/Emerald
    <Color>[Color(0xFFD68A3E), Color(0xFF8F4D0E)], // Amber/Warm Orange
    <Color>[Color(0xFFD14D72), Color(0xFF70132B)], // Crimson/Wine
  ];

  static List<Color> gradientForTitle(String title) {
    if (title.isEmpty) return presetGradients[0];
    return presetGradients[title.hashCode.abs() % presetGradients.length];
  }

  static String extractMonogram(String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return 'F';

    final rawWords = trimmed.split(RegExp(r'\s+'));
    final cleanWords = <String>[];
    for (final raw in rawWords) {
      final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      if (cleaned.isNotEmpty) {
        cleanWords.add(cleaned);
        if (cleanWords.length == 2) break;
      }
    }

    if (cleanWords.isEmpty) {
      return trimmed.characters.first.toUpperCase();
    }
    if (cleanWords.length == 1) {
      return cleanWords[0][0].toUpperCase();
    }
    return '${cleanWords[0][0].toUpperCase()}${cleanWords[1][0].toUpperCase()}';
  }

  @override
  State<BubbleBookAvatar> createState() => _BubbleBookAvatarState();
}

class _BubbleBookAvatarState extends State<BubbleBookAvatar> {
  bool _loadFailed = false;
  String? _cachedPath;
  int? _cachedPx;
  ImageProvider? _cachedProvider;

  @override
  void didUpdateWidget(covariant BubbleBookAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverPath != widget.coverPath) {
      _loadFailed = false;
      _cachedPath = null;
      _cachedProvider = null;
    }
  }

  ImageProvider _providerFor(String path, int cachePx) {
    if (_cachedProvider != null &&
        _cachedPath == path &&
        _cachedPx == cachePx) {
      return _cachedProvider!;
    }
    _cachedPath = path;
    _cachedPx = cachePx;
    _cachedProvider = ResizeImage(
      FileImage(File(path)),
      width: cachePx,
      height: cachePx,
    );
    return _cachedProvider!;
  }

  void _handleLoadError(Object exception, StackTrace? stackTrace) {
    if (_loadFailed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_loadFailed) {
        setState(() => _loadFailed = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final ctxAmbiance = context.ambiance;
    final ambiance = widget.isEInkOverride == true
        ? AppAmbianceTheme.eInk
        : (currentTheme != null && ctxAmbiance.appTheme != currentTheme
            ? AppAmbianceTheme.forTheme(currentTheme)
            : ctxAmbiance);
    final bool isEInk = widget.isEInkOverride ?? ambiance.isEInk;
    final ColorFilter? coverFilter =
        isEInk ? EInkTokens.coverFilter : ambiance.cover.coverColorFilter;

    final path = widget.coverPath;
    final hasCover = path != null && path.isNotEmpty && !_loadFailed;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (58.0 * dpr).round();

    Widget content;
    if (hasCover) {
      if (coverFilter != null) {
        // Apply colorFilter directly via DecorationImage (zero GPU saveLayer).
        content = DecoratedBox(
          decoration: BoxDecoration(
            color: isEInk
                ? EInkTokens.paperSecondary
                : ambiance.cover.shimmerBaseColor,
            image: DecorationImage(
              image: _providerFor(path, cachePx),
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              colorFilter: coverFilter,
              onError: _handleLoadError,
            ),
          ),
          child: const SizedBox.expand(),
        );
      } else {
        content = Image.file(
          File(path),
          width: widget.size,
          height: widget.size,
          fit: BoxFit.cover,
          cacheWidth: cachePx,
          cacheHeight: cachePx,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, __, ___) => _MonogramFallback(
            title: widget.title,
            size: widget.size,
            isEInk: isEInk,
            ambiance: ambiance,
          ),
        );
      }
    } else {
      content = _MonogramFallback(
        title: widget.title,
        size: widget.size,
        isEInk: isEInk,
        ambiance: ambiance,
      );
    }

    final clipped = widget.borderRadius != null
        ? ClipRRect(
            borderRadius: widget.borderRadius!,
            child: content,
          )
        : ClipOval(
            child: content,
          );

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: clipped,
    );
  }
}

class _MonogramFallback extends StatelessWidget {
  final String title;
  final double size;
  final bool isEInk;
  final AppAmbianceTheme ambiance;

  const _MonogramFallback({
    required this.title,
    required this.size,
    required this.isEInk,
    required this.ambiance,
  });

  @override
  Widget build(BuildContext context) {
    final monogram = BubbleBookAvatar.extractMonogram(title);
    final fontSize = (size * 0.36).clamp(8.5, 22.0);

    if (isEInk) {
      return ColoredBox(
        color: EInkTokens.paperSecondary,
        child: Center(
          child: Text(
            monogram,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              color: EInkTokens.carbonInk,
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              height: 1.0,
            ),
          ),
        ),
      );
    }

    if (ambiance.appTheme == AppTheme.console ||
        ambiance.appTheme == AppTheme.oledMidnight ||
        ambiance.appTheme == AppTheme.nord) {
      final Color bg = ambiance.appTheme == AppTheme.console ||
              ambiance.appTheme == AppTheme.oledMidnight
          ? Colors.black
          : ambiance.surface.primarySurface;
      final Color fg = ambiance.appTheme == AppTheme.console
          ? const Color(0xFF00FF41)
          : (ambiance.appTheme == AppTheme.oledMidnight
              ? const Color(0xFF4C9AFF)
              : const Color(0xFF88C0D0));
      return ColoredBox(
        color: bg,
        child: Center(
          child: Text(
            monogram,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              color: fg,
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              height: 1.0,
            ),
          ),
        ),
      );
    }

    final colors = BubbleBookAvatar.gradientForTitle(title);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Text(
          monogram,
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: Colors.white,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
            height: 1.0,
            shadows: const <Shadow>[
              Shadow(
                color: Color(0x4D000000),
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
