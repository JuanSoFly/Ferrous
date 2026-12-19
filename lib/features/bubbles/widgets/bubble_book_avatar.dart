import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Memory-sized circular (or rounded) book cover avatar used across the
/// expanded Floating Reading Bubbles strip, drag overlay, and quick picker.
///
/// Decodes local cover art at `(58 * dpr).round()` pixels so strip heads and
/// dragged heads share a single tiny decoded texture, applies
/// [EInkTokens.coverFilter] in E-Ink mode, and falls back to the deterministic
/// title-hash gradient monogram matching `BookCover` and native `BubbleHeadView`.
class BubbleBookAvatar extends StatelessWidget {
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
  Widget build(BuildContext context) {
    bool isEInk = isEInkOverride ?? false;
    if (isEInkOverride == null) {
      try {
        isEInk = context.watch<AppTheme?>() == AppTheme.eInk;
      } catch (_) {}
    }

    final path = coverPath;
    final hasCover = path != null && path.isNotEmpty;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (58.0 * dpr).round();

    Widget content;
    if (hasCover) {
      final image = Image.file(
        File(path),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cachePx,
        cacheHeight: cachePx,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, __, ___) => _MonogramFallback(
          title: title,
          size: size,
          isEInk: isEInk,
        ),
      );

      content = isEInk
          ? ColorFiltered(
              colorFilter: EInkTokens.coverFilter,
              child: image,
            )
          : image;
    } else {
      content = _MonogramFallback(
        title: title,
        size: size,
        isEInk: isEInk,
      );
    }

    final clipped = borderRadius != null
        ? ClipRRect(
            borderRadius: borderRadius!,
            child: content,
          )
        : ClipOval(
            child: content,
          );

    return SizedBox(
      width: size,
      height: size,
      child: clipped,
    );
  }
}

class _MonogramFallback extends StatelessWidget {
  final String title;
  final double size;
  final bool isEInk;

  const _MonogramFallback({
    required this.title,
    required this.size,
    required this.isEInk,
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
