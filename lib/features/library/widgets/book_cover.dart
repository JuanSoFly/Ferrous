import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/features/library/library_state.dart';
import 'package:ferrous/features/library/widgets/book_cover_shimmer.dart';

/// Shared widget for displaying book covers consistently across all 8 themes.
///
/// Renders with zero GPU `saveLayer` passes by applying each theme's
/// [AmbianceCoverSpec.coverColorFilter] directly via [DecorationImage.colorFilter],
/// decodes thumbnails capped at the Rust thumbnail ceiling (360px), and paints
/// theme-native cover frames and bespoke no-cover placeholders.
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
    [const Color(0xFFE0623A), const Color(0xFF8C1D18)],
    [const Color(0xFF2B5C8F), const Color(0xFF132F50)],
    [const Color(0xFF6B4A8F), const Color(0xFF381A5C)],
    [const Color(0xFF3B8253), const Color(0xFF144D2B)],
    [const Color(0xFFD68A3E), const Color(0xFF8F4D0E)],
    [const Color(0xFFD14D72), const Color(0xFF70132B)],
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
    final effectiveWidth =
        (widget.width != null && widget.width!.isFinite && widget.width! > 0)
            ? widget.width
            : (constraintWidth != null &&
                    constraintWidth.isFinite &&
                    constraintWidth > 0
                ? constraintWidth
                : null);
    final effectiveHeight =
        (widget.height != null && widget.height!.isFinite && widget.height! > 0)
            ? widget.height
            : (constraintHeight != null &&
                    constraintHeight.isFinite &&
                    constraintHeight > 0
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

  AppAmbianceTheme _resolveAmbiance(BuildContext context) {
    if (widget.isEInk == true) return AppAmbianceTheme.eInk;
    final ctxAmbiance = context.ambiance;
    if (widget.isEInk == false && ctxAmbiance.isEInk) {
      return AppAmbianceTheme.fallbackForBrightness(
        Theme.of(context).brightness,
      );
    }
    return ctxAmbiance;
  }

  @override
  Widget build(BuildContext context) {
    final ambiance = _resolveAmbiance(context);
    final isEInk = widget.isEInk ?? ambiance.isEInk;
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
            ambiance: ambiance,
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
                ambiance: ambiance,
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
        content = _buildPlaceholder(
          context,
          ambiance: ambiance,
          isEInk: isEInk,
        );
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
                ambiance: ambiance,
                isEInk: isEInk,
                displayHeightOverride: resolvedHeight,
              );
            },
          ),
        );
      }
    }

    // Apply theme-native foreground cover framing (border, Sepia spine crease, Nord top frost line)
    content = _applyCoverFrame(content, ambiance, isEInk: isEInk);

    if (!widget.showSelectionBadge) {
      return content;
    }

    bool isSelectionMode = false;
    bool isSelected = false;
    try {
      final selection = context.select<LibraryState?, (bool, bool)>(
        (s) => (
          s?.isSelectionMode ?? false,
          s?.isBookSelected(widget.book.id) ?? false,
        ),
      );
      isSelectionMode = selection.$1;
      isSelected = selection.$2;
    } catch (_) {}

    if (isSelectionMode) {
      final baseContent = content;
      final hasExplicitHeight =
          widget.height != null && widget.height!.isFinite && widget.height! > 0;
      Widget buildSelectionOverlay(bool isMini) => Stack(
            fit: StackFit.passthrough,
            children: [
              baseContent,
              if (isSelected)
                Positioned.fill(
                  child: ColoredBox(
                    color: isEInk
                        ? EInkTokens.carbonInk.withValues(alpha: 0.15)
                        : Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.24),
                  ),
                ),
              Positioned(
                top: isMini ? 2 : 6,
                right: isMini ? 2 : 6,
                child: AmbianceSelectionCheckbox(
                  isSelected: isSelected,
                  isMini: isMini,
                  ambianceOverride: ambiance,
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

  Widget _applyCoverFrame(
    Widget child,
    AppAmbianceTheme ambiance, {
    required bool isEInk,
  }) {
    final coverSpec = ambiance.cover;
    final Widget framed = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border.all(
          color: isEInk ? EInkTokens.carbonInk : coverSpec.frameBorderColor,
          width: isEInk ? 1.0 : coverSpec.frameBorderWidth,
        ),
      ),
      child: child,
    );

    if (!coverSpec.showBookSpineCrease && !coverSpec.showTopFrostEdge) {
      return framed;
    }

    return Stack(
      fit: StackFit.passthrough,
      children: [
        framed,
        if (coverSpec.showBookSpineCrease)
          const Positioned(
            top: 0,
            bottom: 0,
            left: 5,
            width: 1.5,
            child: IgnorePointer(
              child: ColoredBox(color: Color(0x333E2723)),
            ),
          ),
        if (coverSpec.showTopFrostEdge)
          const Positioned(
            top: 1,
            left: 2,
            right: 2,
            height: 1,
            child: IgnorePointer(
              child: ColoredBox(color: Color(0x28ECEFF4)),
            ),
          ),
      ],
    );
  }

  Widget _buildCoverImage(
    BuildContext context, {
    required ImageProvider provider,
    required AppAmbianceTheme ambiance,
    required bool isEInk,
    required double displayHeight,
  }) {
    final colorFilter = isEInk
        ? EInkTokens.coverFilter
        : ambiance.cover.coverColorFilter;

    if (colorFilter != null) {
      // Paint.colorFilter via DecorationImage draws directly in canvas.drawImageRect
      // with ZERO GPU saveLayer overhead!
      return DecoratedBox(
        decoration: BoxDecoration(
          color: isEInk
              ? EInkTokens.paperSecondary
              : ambiance.cover.shimmerBaseColor,
          image: DecorationImage(
            image: provider,
            fit: widget.fit,
            colorFilter: colorFilter,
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
    final fadeDuration = ambiance.motion.effectiveDuration(
      context,
      const Duration(milliseconds: 150),
    );

    return Image(
      image: provider,
      fit: widget.fit,
      gaplessPlayback: false,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || fadeDuration == Duration.zero) {
          return child;
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            if (!_coverFadeComplete) loadingBackdrop,
            AnimatedOpacity(
              opacity: frame == null ? 0.0 : 1.0,
              duration: fadeDuration,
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
        return _buildPlaceholder(
          context,
          ambiance: ambiance,
          isEInk: false,
          displayHeightOverride: displayHeight,
        );
      },
    );
  }

  Widget _buildPlaceholder(
    BuildContext context, {
    required AppAmbianceTheme ambiance,
    bool isEInk = false,
    double? displayHeightOverride,
  }) {
    final theme = Theme.of(context);
    final displayHeight = displayHeightOverride ?? widget.height ?? 200;
    final titleFontSize = (displayHeight * 0.08).clamp(11.0, 16.0);
    final authorFontSize = (displayHeight * 0.06).clamp(9.0, 12.0);
    final isCompact = displayHeight < 120;
    final maxTitleLines = displayHeight < 160 ? 2 : 3;
    final contentPadding = displayHeight < 160 ? 8.0 : 12.0;

    final style = isEInk
        ? AmbiancePlaceholderStyle.eInkCarta
        : ambiance.cover.placeholderStyle;

    switch (style) {
      case AmbiancePlaceholderStyle.eInkCarta:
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: EInkTokens.carbonInk,
                            width: 1.0,
                          ),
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
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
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
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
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

      case AmbiancePlaceholderStyle.crtDossier:
        final hexId = widget.book.id.hashCode
            .abs()
            .toRadixString(16)
            .toUpperCase()
            .padLeft(4, '0')
            .substring(0, 4);
        return Container(
          height: widget.height,
          width: widget.width,
          color: const Color(0xFF040905),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF00FF41),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '0x$hexId',
                          style: const TextStyle(
                            color: Color(0xFF008F11),
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.6,
                          ),
                        ),
                        Text(
                          '[${widget.book.format.toUpperCase()}]',
                          style: const TextStyle(
                            color: Color(0xFF00FF41),
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 5),
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: Color(0xFF008F11),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      widget.book.title,
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFF00FF41),
                        fontSize: titleFontSize,
                        fontWeight: FontWeight.bold,
                        height: 1.2,
                      ),
                      maxLines: maxTitleLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.book.author.isNotEmpty
                          ? '> ${widget.book.author}'
                          : '> UNKNOWN',
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFF00C833),
                        fontSize: authorFontSize,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.sepiaClothbound:
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: <Color>[Color(0xFFEDE2C7), Color(0xFFE0D1AE)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF5D4037),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(height: 1.5, color: const Color(0xFF5D4037)),
                    const SizedBox(height: 2),
                    Container(height: 0.75, color: const Color(0xFF8D6E63)),
                    const SizedBox(height: 5),
                    Align(
                      alignment: Alignment.topRight,
                      child: Text(
                        widget.book.format.toUpperCase(),
                        style: const TextStyle(
                          color: Color(0xFF5D4037),
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      widget.book.title,
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFF3E2723),
                        fontSize: titleFontSize,
                        fontWeight: FontWeight.bold,
                        height: 1.25,
                      ),
                      maxLines: maxTitleLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.book.author,
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFF6D4C41),
                        fontSize: authorFontSize,
                        fontStyle: FontStyle.italic,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Container(height: 0.75, color: const Color(0xFF8D6E63)),
                    const SizedBox(height: 2),
                    Container(height: 1.5, color: const Color(0xFF5D4037)),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.swissPoster:
        return Container(
          height: widget.height,
          width: widget.width,
          color: const Color(0xFFF6F8FA),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF2B5C8F),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(height: 6, color: const Color(0xFF2B5C8F)),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.all(contentPadding),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.book.format.toUpperCase(),
                              style: const TextStyle(
                                color: Color(0xFF2B5C8F),
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.1,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              widget.book.title,
                              style: (theme.textTheme.titleMedium ??
                                      const TextStyle())
                                  .copyWith(
                                color: const Color(0xFF1B2A3B),
                                fontSize: titleFontSize,
                                fontWeight: FontWeight.w700,
                                height: 1.18,
                                letterSpacing: -0.25,
                              ),
                              maxLines: maxTitleLines,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              widget.book.author,
                              style: (theme.textTheme.bodySmall ??
                                      const TextStyle())
                                  .copyWith(
                                color: const Color(0xFF5A6B7C),
                                fontSize: authorFontSize,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.oledObsidian:
        return Container(
          height: widget.height,
          width: widget.width,
          color: const Color(0xFF040406),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF4C9AFF),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFF4C9AFF),
                              width: 1.2,
                            ),
                          ),
                        ),
                        Text(
                          widget.book.format.toUpperCase(),
                          style: const TextStyle(
                            color: Color(0xFF8E95A0),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Container(
                      width: 24,
                      height: 1,
                      color: const Color(0xFF4C9AFF),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.book.title,
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFFF0F3F8),
                        fontSize: titleFontSize,
                        fontWeight: FontWeight.w600,
                        height: 1.22,
                      ),
                      maxLines: maxTitleLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.book.author,
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFF8E95A0),
                        fontSize: authorFontSize,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.matchaWashi:
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: <Color>[Color(0xFFE7EFE2), Color(0xFFD9E5D2)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF2D5A43),
                  ),
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Vertical botanical stem accent line
                    Container(
                      width: 2.5,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2D5A43).withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Align(
                            alignment: Alignment.topRight,
                            child: Text(
                              widget.book.format.toUpperCase(),
                              style: const TextStyle(
                                color: Color(0xFF2D5A43),
                                fontSize: 8.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            widget.book.title,
                            style: (theme.textTheme.titleMedium ??
                                    const TextStyle())
                                .copyWith(
                              color: const Color(0xFF1A2E22),
                              fontSize: titleFontSize,
                              fontWeight: FontWeight.w700,
                              height: 1.24,
                            ),
                            maxLines: maxTitleLines,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            widget.book.author,
                            style: (theme.textTheme.bodySmall ??
                                    const TextStyle())
                                .copyWith(
                              color: const Color(0xFF43574A),
                              fontSize: authorFontSize,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.nordHorizon:
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: <Color>[Color(0xFF353C4A), Color(0xFF242933)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFF88C0D0),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Align(
                      alignment: Alignment.topRight,
                      child: Text(
                        widget.book.format.toUpperCase(),
                        style: const TextStyle(
                          color: Color(0xFF88C0D0),
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.9,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      height: 1.5,
                      width: 28,
                      color: const Color(0xFF88C0D0),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.book.title,
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFFECEFF4),
                        fontSize: titleFontSize,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                      maxLines: maxTitleLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.book.author,
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFFD8DEE9).withValues(alpha: 0.78),
                        fontSize: authorFontSize,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
        );

      case AmbiancePlaceholderStyle.foundryIron:
        final colors = _getColorGradient(widget.book.title);
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: <Color>[
                Color.lerp(const Color(0xFF282420), colors[0], 0.35)!,
                Color.lerp(const Color(0xFF171513), colors[1], 0.35)!,
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          padding: EdgeInsets.all(isCompact ? 4 : contentPadding),
          child: isCompact
              ? Center(
                  child: Icon(
                    _getFormatIcon(widget.book.format),
                    size: (displayHeight * 0.4).clamp(12.0, 26.0),
                    color: const Color(0xFFE0623A),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          width: 18,
                          height: 3,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE0623A),
                            borderRadius: BorderRadius.circular(1.5),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x28E0623A),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: const Color(0x66E0623A),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            widget.book.format.toUpperCase(),
                            style: const TextStyle(
                              color: Color(0xFFECE6E2),
                              fontSize: 8.5,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Text(
                      widget.book.title,
                      style: (theme.textTheme.titleMedium ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFFECE6E2),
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
                      style: (theme.textTheme.bodySmall ?? const TextStyle())
                          .copyWith(
                        color: const Color(0xFFB8AEA6),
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
      isGenerating = context.select<LibraryState?, bool>(
        (s) => s?.isGeneratingCovers ?? false,
      );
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
      isGenerating = context.select<LibraryState?, bool>(
        (s) => s?.isGeneratingCovers ?? false,
      );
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
