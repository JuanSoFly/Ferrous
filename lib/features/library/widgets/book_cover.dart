import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/features/library/library_state.dart';
import 'package:ferrous/features/library/widgets/book_cover_shimmer.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Shared widget for displaying book covers consistently across the app.
///
/// Renders with zero `saveLayer` passes in E-Ink mode by applying
/// [EInkTokens.coverFilter] directly on [DecorationImage] paint, decodes
/// thumbnails capped at the Rust thumbnail ceiling (360px), and avoids
/// per-cover shimmer animation tickers during scroll.
class BookCover extends StatefulWidget {
  final Book book;
  final double? height;
  final double? width;
  final BoxFit fit;
  final bool isGenerating;
  final bool? isEInk;
  final bool showSelectionBadge;

  const BookCover({
    super.key,
    required this.book,
    this.height,
    this.width,
    this.fit = BoxFit.cover,
    this.isGenerating = false,
    this.isEInk,
    this.showSelectionBadge = true,
  });

  @override
  State<BookCover> createState() => _BookCoverState();
}

class _BookCoverState extends State<BookCover> {
  static const int _maxThumbnailPx = 360;

  bool _loadFailed = false;
  bool _coverFadeComplete = false;
  String? _cachedCoverPath;
  int? _cachedTargetWidth;
  int? _cachedTargetHeight;
  ImageProvider? _cachedProvider;

  @override
  void didUpdateWidget(covariant BookCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.coverPath != widget.book.coverPath) {
      _loadFailed = false;
      _coverFadeComplete = false;
      _cachedProvider = null;
      _cachedCoverPath = null;
    }
  }

  static final List<List<Color>> _presetGradients = [
    [const Color(0xFFE0623A), const Color(0xFF8C1D18)], // Rust/Dark Red
    [const Color(0xFF2B5C8F), const Color(0xFF132F50)], // Blue/Navy
    [const Color(0xFF6B4A8F), const Color(0xFF381A5C)], // Purple/Indigo
    [const Color(0xFF3B8253), const Color(0xFF144D2B)], // Green/Emerald
    [const Color(0xFFD68A3E), const Color(0xFF8F4D0E)], // Amber/Warm Orange
    [const Color(0xFFD14D72), const Color(0xFF70132B)], // Crimson/Wine
  ];

  List<Color> _getColorGradient(String title) {
    if (title.isEmpty) return _presetGradients[0];
    final hash = title.hashCode.abs();
    return _presetGradients[hash % _presetGradients.length];
  }

  ImageProvider _resolveImageProvider(
    String coverPath,
    double dpr, {
    double? constraintWidth,
    double? constraintHeight,
  }) {
    final effectiveWidth = (widget.width != null && widget.width!.isFinite && widget.width! > 0)
        ? widget.width
        : (constraintWidth != null && constraintWidth.isFinite && constraintWidth > 0
            ? constraintWidth
            : null);
    final effectiveHeight = (widget.height != null && widget.height!.isFinite && widget.height! > 0)
        ? widget.height
        : (constraintHeight != null && constraintHeight.isFinite && constraintHeight > 0
            ? constraintHeight
            : null);

    int? targetWidth = effectiveWidth != null
        ? (effectiveWidth * dpr).round().clamp(1, _maxThumbnailPx)
        : null;
    int? targetHeight = effectiveHeight != null
        ? (effectiveHeight * dpr).round().clamp(1, _maxThumbnailPx)
        : null;

    if (targetWidth == null && targetHeight == null) {
      targetWidth = _maxThumbnailPx;
      targetHeight = _maxThumbnailPx;
    }

    if (_cachedProvider != null &&
        _cachedCoverPath == coverPath &&
        _cachedTargetWidth == targetWidth &&
        _cachedTargetHeight == targetHeight) {
      return _cachedProvider!;
    }

    final provider = ResizeImage(
      FileImage(File(coverPath)),
      width: targetWidth,
      height: targetHeight,
      policy: ResizeImagePolicy.fit,
    );
    _cachedCoverPath = coverPath;
    _cachedTargetWidth = targetWidth;
    _cachedTargetHeight = targetHeight;
    _cachedProvider = provider;
    return provider;
  }

  void _handleLoadError(Object exception, StackTrace? stackTrace) {
    if (_loadFailed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_loadFailed) {
        setState(() => _loadFailed = true);
      }
    });
  }

  bool _resolveIsEInk(BuildContext context) {
    if (widget.isEInk != null) return widget.isEInk!;
    try {
      return context.select<AppTheme?, bool>((t) => t == AppTheme.eInk);
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEInk = _resolveIsEInk(context);
    final coverPath = widget.book.coverPath;
    final hasCoverPath = coverPath != null && coverPath.isNotEmpty;

    Widget content;
    if (hasCoverPath && !_loadFailed) {
      final hasExplicitFiniteWidth =
          widget.width != null && widget.width!.isFinite && widget.width! > 0;
      final hasExplicitFiniteHeight =
          widget.height != null && widget.height!.isFinite && widget.height! > 0;

      if (hasExplicitFiniteWidth && hasExplicitFiniteHeight) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final provider = _resolveImageProvider(coverPath, dpr);
        content = SizedBox(
          width: widget.width,
          height: widget.height,
          child: _buildCoverImage(
            context,
            provider: provider,
            isEInk: isEInk,
            displayHeight: widget.height!,
          ),
        );
      } else {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        content = SizedBox(
          width: widget.width,
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final resolvedHeight = hasExplicitFiniteHeight
                  ? widget.height!
                  : (constraints.maxHeight.isFinite && constraints.maxHeight > 0
                      ? constraints.maxHeight
                      : 200.0);
              final provider = _resolveImageProvider(
                coverPath,
                dpr,
                constraintWidth: constraints.maxWidth,
                constraintHeight: constraints.maxHeight,
              );
              return _buildCoverImage(
                context,
                provider: provider,
                isEInk: isEInk,
                displayHeight: resolvedHeight,
              );
            },
          ),
        );
      }
    } else if (widget.isGenerating) {
      content = BookCoverShimmer(
        title: widget.book.title,
        format: widget.book.format,
        height: widget.height,
        width: widget.width,
      );
    } else {
      final hasExplicitFiniteHeight =
          widget.height != null && widget.height!.isFinite && widget.height! > 0;
      if (hasExplicitFiniteHeight) {
        content = _buildPlaceholder(context, isEInk: isEInk);
      } else {
        content = SizedBox(
          width: widget.width,
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final resolvedHeight =
                  constraints.maxHeight.isFinite && constraints.maxHeight > 0
                      ? constraints.maxHeight
                      : 200.0;
              return _buildPlaceholder(
                context,
                isEInk: isEInk,
                displayHeightOverride: resolvedHeight,
              );
            },
          ),
        );
      }
    }

    if (isEInk) {
      content = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: const BoxDecoration(
          border: Border.fromBorderSide(
            BorderSide(color: EInkTokens.carbonInk, width: 1.0),
          ),
        ),
        child: content,
      );
    }

    if (!widget.showSelectionBadge) {
      return content;
    }

    bool isSelectionMode = false;
    bool isSelected = false;
    try {
      final selection = context.select<LibraryState?, (bool, bool)>(
        (s) => (s?.isSelectionMode ?? false, s?.isBookSelected(widget.book.id) ?? false),
      );
      isSelectionMode = selection.$1;
      isSelected = selection.$2;
    } catch (_) {}

    if (isSelectionMode) {
      final hasExplicitHeight =
          widget.height != null && widget.height!.isFinite && widget.height! > 0;
      Widget buildSelectionOverlay(bool isMini) => Stack(
            fit: StackFit.passthrough,
            children: [
              content,
              if (isSelected)
                Positioned.fill(
                  child: ColoredBox(
                    color: isEInk
                        ? EInkTokens.carbonInk.withValues(alpha: 0.15)
                        : Theme.of(context).colorScheme.primary.withValues(alpha: 0.25),
                  ),
                ),
              Positioned(
                top: isMini ? 2 : 6,
                right: isMini ? 2 : 6,
                child: _buildSelectionBadge(
                  context,
                  isSelected: isSelected,
                  isEInk: isEInk,
                  isMini: isMini,
                ),
              ),
            ],
          );

      content = hasExplicitHeight
          ? buildSelectionOverlay(widget.height! < 80)
          : LayoutBuilder(
              builder: (context, constraints) {
                final resolvedHeight =
                    constraints.maxHeight.isFinite && constraints.maxHeight > 0
                        ? constraints.maxHeight
                        : 200.0;
                return buildSelectionOverlay(resolvedHeight < 80);
              },
            );
    }

    return content;
  }

  Widget _buildCoverImage(
    BuildContext context, {
    required ImageProvider provider,
    required bool isEInk,
    required double displayHeight,
  }) {
    if (isEInk) {
      // Paint.colorFilter via DecorationImage draws directly in canvas.drawImageRect
      // with zero GPU saveLayer overhead and zero animation tickers.
      return DecoratedBox(
        decoration: BoxDecoration(
          color: EInkTokens.paperSecondary,
          image: DecorationImage(
            image: provider,
            fit: widget.fit,
            colorFilter: EInkTokens.coverFilter,
            onError: _handleLoadError,
          ),
        ),
        child: const SizedBox.expand(),
      );
    }

    final colors = _getColorGradient(widget.book.title);
    final loadingBackdrop = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );

    return Image(
      image: provider,
      fit: widget.fit,
      gaplessPlayback: false,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) {
          return child;
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            if (!_coverFadeComplete) loadingBackdrop,
            AnimatedOpacity(
              opacity: frame == null ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              onEnd: () {
                if (mounted && frame != null && !_coverFadeComplete) {
                  setState(() => _coverFadeComplete = true);
                }
              },
              child: child,
            ),
          ],
        );
      },
      errorBuilder: (context, error, stackTrace) {
        _handleLoadError(error, stackTrace);
        return _buildPlaceholder(context, isEInk: false, displayHeightOverride: displayHeight);
      },
    );
  }

  Widget _buildSelectionBadge(
    BuildContext context, {
    required bool isSelected,
    required bool isEInk,
    bool isMini = false,
  }) {
    final theme = Theme.of(context);
    final size = isMini ? 16.0 : 22.0;
    final iconSize = isMini ? 11.0 : 15.0;

    if (isEInk) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: EInkTokens.carbonInk, width: 1.5),
        ),
        child: isSelected
            ? Icon(Icons.check, size: iconSize, color: EInkTokens.paperSurface)
            : null,
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isSelected ? theme.colorScheme.primary : Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: Border.all(
          color: isSelected ? theme.colorScheme.onPrimary : Colors.white.withValues(alpha: 0.9),
          width: 1.5,
        ),
      ),
      child: isSelected
          ? Icon(Icons.check, size: iconSize, color: theme.colorScheme.onPrimary)
          : null,
    );
  }

  Widget _buildPlaceholder(
    BuildContext context, {
    bool isEInk = false,
    double? displayHeightOverride,
  }) {
    final theme = Theme.of(context);
    final colors = _getColorGradient(widget.book.title);
    final displayHeight = displayHeightOverride ?? widget.height ?? 200;

    final titleFontSize = (displayHeight * 0.08).clamp(11.0, 16.0);
    final authorFontSize = (displayHeight * 0.06).clamp(9.0, 12.0);
    final isCompact = displayHeight < 120;
    final maxTitleLines = displayHeight < 160 ? 2 : 3;
    final contentPadding = displayHeight < 160 ? 8.0 : 12.0;

    if (isEInk) {
      return Container(
        height: widget.height,
        width: widget.width,
        color: EInkTokens.paperSecondary,
        padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
        child: isCompact
            ? Center(
                child: Icon(
                  _getFormatIcon(widget.book.format),
                  size: (displayHeight * 0.4).clamp(12.0, 28.0),
                  color: EInkTokens.carbonInk,
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Align(
                    alignment: Alignment.topRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      decoration: BoxDecoration(
                        border: Border.all(color: EInkTokens.carbonInk, width: 1.0),
                        borderRadius: BorderRadius.circular(2),
                      ),
                      child: Text(
                        widget.book.format.toUpperCase(),
                        style: const TextStyle(
                          color: EInkTokens.carbonInk,
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    widget.book.title,
                    style: (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
                      color: EInkTokens.carbonInk,
                      fontSize: titleFontSize,
                      fontWeight: FontWeight.bold,
                      height: 1.2,
                      letterSpacing: -0.1,
                    ),
                    maxLines: maxTitleLines,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.book.author,
                    style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                      color: EInkTokens.secondaryInk,
                      fontSize: authorFontSize,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
      );
    }

    if (isCompact) {
      return Container(
        height: widget.height,
        width: widget.width,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: colors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Center(
          child: Icon(
            _getFormatIcon(widget.book.format),
            size: (displayHeight * 0.4).clamp(12.0, 28.0),
            color: Colors.white.withValues(alpha: 0.9),
          ),
        ),
      );
    }

    return Container(
      height: widget.height,
      width: widget.width,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      padding: EdgeInsets.all(contentPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.topRight,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                widget.book.format.toUpperCase(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ),
          const Spacer(),
          Text(
            widget.book.title,
            style: (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
              color: Colors.white,
              fontSize: titleFontSize,
              fontWeight: FontWeight.bold,
              height: 1.2,
              letterSpacing: -0.1,
              shadows: const [
                Shadow(
                  color: Color(0x4D000000),
                  blurRadius: 4,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            maxLines: maxTitleLines,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            widget.book.author,
            style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
              color: const Color(0xD9FFFFFF),
              fontSize: authorFontSize,
              fontWeight: FontWeight.w500,
              shadows: const [
                Shadow(
                  color: Color(0x4D000000),
                  blurRadius: 4,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  static IconData _getFormatIcon(String format) {
    switch (format.toLowerCase()) {
      case 'pdf':
        return Icons.picture_as_pdf;
      case 'epub':
        return Icons.auto_stories;
      case 'cbz':
      case 'cbr':
        return Icons.collections_bookmark;
      case 'docx':
        return Icons.description;
      case 'mobi':
        return Icons.menu_book;
      default:
        return Icons.book;
    }
  }
}

/// Small variant for list items (40x60)
class BookCoverSmall extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookCoverSmall({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    bool isGenerating = false;
    try {
      isGenerating = context.select<LibraryState?, bool>((s) => s?.isGeneratingCovers ?? false);
    } catch (_) {}

    return BookCover(
      book: book,
      height: 60,
      width: 40,
      fit: BoxFit.cover,
      isGenerating: isGenerating,
      isEInk: isEInk,
    );
  }
}

/// Default card variant for library grid (200 height, full width)
class BookCoverCard extends StatelessWidget {
  final Book book;
  final bool? isEInk;

  const BookCoverCard({super.key, required this.book, this.isEInk});

  @override
  Widget build(BuildContext context) {
    bool isGenerating = false;
    try {
      isGenerating = context.select<LibraryState?, bool>((s) => s?.isGeneratingCovers ?? false);
    } catch (_) {}

    return BookCover(
      book: book,
      height: 200,
      width: double.infinity,
      fit: BoxFit.cover,
      isGenerating: isGenerating,
      isEInk: isEInk,
    );
  }
}
