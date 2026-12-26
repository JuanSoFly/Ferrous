import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// Procedural surface grain & pattern identifiers (0 KB bundled assets).
enum AmbianceSurfacePattern {
  none,
  brushedIron,
  crtScanlines,
  laidLinen,
  blueprintDots,
  constellationSpecks,
  kozoWashi,
  frostStipple,
  cartaNoise,
}

/// Procedural modal scrim pattern identifiers (0 KB bundled assets).
enum AmbianceScrimPattern {
  forgedHatch,
  terminalGrid,
  parchmentVignette,
  blueprintDots,
  constellationEclipse,
  teaMist,
  fjordSlate,
  halftone,
}

/// Unified lazy GPU [ImageShader] tile cache for every theme's procedural
/// surface texture and modal scrim.
///
/// - **0 KB** disk footprint: tiles are generated lazily once on first draw.
/// - **Bounded RAM**: only visited themes allocate their tiny `16x16`..`128x128`
///   RGBA tiles (<= 264 KB worst case across all 8 themes combined).
/// - **O(1) draw cost**: each overlay paints a single `drawRect` using a
///   cached `Paint` + repeating `ImageShader` with zero per-frame allocations.
class AmbianceTextureCache {
  AmbianceTextureCache._();

  static final Float64List _identityMatrix = Float64List.fromList(const <double>[
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
  ]);

  static const int _maxPaintCacheEntries = 48;

  // Cached GPU shaders by pattern key
  static final Map<AmbianceSurfacePattern, ImageShader> _surfaceShaders =
      <AmbianceSurfacePattern, ImageShader>{};
  static final Map<AmbianceSurfacePattern, Future<void>> _pendingSurface =
      <AmbianceSurfacePattern, Future<void>>{};
  static final Map<String, Paint> _surfacePaintCache = <String, Paint>{};

  static final Map<AmbianceScrimPattern, ImageShader> _scrimShaders =
      <AmbianceScrimPattern, ImageShader>{};
  static final Map<AmbianceScrimPattern, Future<void>> _pendingScrim =
      <AmbianceScrimPattern, Future<void>>{};
  static final Map<String, Paint> _scrimPaintCache = <String, Paint>{};
  static final Map<int, Paint> _solidPaintCache = <int, Paint>{};

  static V _putBounded<K, V>(Map<K, V> cache, K key, V Function() create) {
    final existing = cache[key];
    if (existing != null) return existing;
    if (cache.length >= _maxPaintCacheEntries) {
      cache.remove(cache.keys.first);
    }
    final created = create();
    cache[key] = created;
    return created;
  }

  // Keep strong references to ui.Image tiles so GPU handles stay valid for the
  // process lifetime without mid-frame dispose races.
  static final List<ui.Image> _retainedImages = <ui.Image>[];

  /// Returns a cached [Paint] for [pattern] at [opacity] if ready synchronously
  /// or already decoded, otherwise `null` (caller can await [ensureSurfaceReady]).
  static Paint? getSurfacePaint(
    AmbianceSurfacePattern pattern, {
    required double opacity,
    Color? tintColor,
  }) {
    if (pattern == AmbianceSurfacePattern.none || opacity <= 0.0) {
      return null;
    }

    ImageShader? shader = _surfaceShaders[pattern];
    if (shader == null && _isSyncSurfacePattern(pattern)) {
      shader = _buildSyncSurfaceShader(pattern);
      _surfaceShaders[pattern] = shader;
    }
    if (shader == null) return null;

    // Quantize alpha to 0.5% buckets (preserves subtle 2.5%–4.5% surface craft
    // opacities while bounding theme-lerp intermediate frames); Paint.color
    // RGB is ignored when Paint.shader is set (tile RGBs are baked into each
    // procedural shader), so only alpha belongs in the cache key.
    final int alphaBucket = (opacity.clamp(0.0, 1.0) * 200).round();
    final double quantizedAlpha = alphaBucket / 200.0;
    final key = '${pattern.name}_$alphaBucket';

    return _putBounded(_surfacePaintCache, key, () {
      return Paint()
        ..filterQuality =
            pattern == AmbianceSurfacePattern.crtScanlines ||
                    pattern == AmbianceSurfacePattern.blueprintDots
                ? FilterQuality.none
                : FilterQuality.low
        ..color = Color.fromRGBO(0, 0, 0, quantizedAlpha)
        ..shader = shader;
    });
  }

  /// Ensures async pixel-decoded surface shaders are ready.
  static Future<void>? ensureSurfaceReady(AmbianceSurfacePattern pattern) {
    if (pattern == AmbianceSurfacePattern.none) return null;
    if (_surfaceShaders.containsKey(pattern)) return null;
    if (_isSyncSurfacePattern(pattern)) {
      _surfaceShaders[pattern] = _buildSyncSurfaceShader(pattern);
      return null;
    }
    return _pendingSurface[pattern] ??= _decodeAsyncSurfaceShader(pattern);
  }

  /// Returns a cached [Paint] for [pattern] scrim overlay tile if ready.
  static Paint? getScrimPatternPaint(
    AmbianceScrimPattern pattern, {
    required Color patternColor,
    required double patternOpacity,
  }) {
    if (patternOpacity <= 0.0) return null;
    ImageShader? shader = _scrimShaders[pattern];
    if (shader == null && _isSyncScrimPattern(pattern)) {
      shader = _buildSyncScrimShader(pattern);
      _scrimShaders[pattern] = shader;
    }
    if (shader == null) return null;

    final int alphaBucket = (patternOpacity.clamp(0.0, 1.0) * 100).round();
    final double quantizedAlpha = alphaBucket / 100.0;
    final int colorKey = patternColor.toARGB32();
    final key = '${pattern.name}_${alphaBucket}_$colorKey';

    return _putBounded(_scrimPaintCache, key, () {
      return Paint()
        ..filterQuality = FilterQuality.none
        ..colorFilter = ColorFilter.mode(
          patternColor.withValues(alpha: quantizedAlpha),
          BlendMode.srcIn,
        )
        ..shader = shader;
    });
  }

  static Future<void>? ensureScrimReady(AmbianceScrimPattern pattern) {
    if (_scrimShaders.containsKey(pattern)) return null;
    if (_isSyncScrimPattern(pattern)) {
      _scrimShaders[pattern] = _buildSyncScrimShader(pattern);
      return null;
    }
    return _pendingScrim[pattern] ??= _decodeAsyncScrimShader(pattern);
  }

  /// Cached solid fill [Paint] for scrim bases — bounded & zero-allocation.
  static Paint getSolidPaint(Color color) {
    final argb = color.toARGB32();
    return _putBounded(
      _solidPaintCache,
      argb,
      () => Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  /// Convenience helper for painting the halftone E-Ink scrim directly from
  /// legacy `HalftoneScrimPainter`.
  static void paintHalftoneScrim(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      getSolidPaint(const Color(0xFF1A1A18).withValues(alpha: 0.12)),
    );
    final patternPaint = getScrimPatternPaint(
      AmbianceScrimPattern.halftone,
      patternColor: const Color(0xFF1A1A18),
      patternOpacity: 0.18,
    );
    if (patternPaint != null) {
      canvas.drawRect(rect, patternPaint);
    }
  }

  // ---------------------------------------------------------------------------
  // Sync vector-tile generators (< 1 ms, tiny 16px..96px tiles)
  // ---------------------------------------------------------------------------

  static bool _isSyncSurfacePattern(AmbianceSurfacePattern pattern) {
    switch (pattern) {
      case AmbianceSurfacePattern.crtScanlines:
      case AmbianceSurfacePattern.blueprintDots:
      case AmbianceSurfacePattern.frostStipple:
      case AmbianceSurfacePattern.constellationSpecks:
        return true;
      case AmbianceSurfacePattern.none:
      case AmbianceSurfacePattern.brushedIron:
      case AmbianceSurfacePattern.laidLinen:
      case AmbianceSurfacePattern.kozoWashi:
      case AmbianceSurfacePattern.cartaNoise:
        return false;
    }
  }

  static bool _isSyncScrimPattern(AmbianceScrimPattern pattern) {
    switch (pattern) {
      case AmbianceScrimPattern.forgedHatch:
      case AmbianceScrimPattern.terminalGrid:
      case AmbianceScrimPattern.blueprintDots:
      case AmbianceScrimPattern.constellationEclipse:
      case AmbianceScrimPattern.fjordSlate:
      case AmbianceScrimPattern.halftone:
      case AmbianceScrimPattern.parchmentVignette:
      case AmbianceScrimPattern.teaMist:
        return true;
    }
  }

  static ImageShader _shaderFromImage(ui.Image image) {
    _retainedImages.add(image);
    return ImageShader(
      image,
      TileMode.repeated,
      TileMode.repeated,
      _identityMatrix,
    );
  }

  static ImageShader _buildSyncSurfaceShader(AmbianceSurfacePattern pattern) {
    switch (pattern) {
      case AmbianceSurfacePattern.crtScanlines:
        return _recordTile(16, (canvas, size) {
          final linePaint = Paint()
            ..color = const Color(0xFF00FF41)
            ..style = PaintingStyle.fill;
          for (double y = 0; y < size; y += 4.0) {
            canvas.drawRect(Rect.fromLTWH(0, y, size, 1.0), linePaint);
          }
        });

      case AmbianceSurfacePattern.blueprintDots:
        return _recordTile(24, (canvas, size) {
          final dotPaint = Paint()
            ..isAntiAlias = true
            ..color = const Color(0xFF2B5C8F);
          canvas.drawCircle(const Offset(12, 12), 0.9, dotPaint);
        });

      case AmbianceSurfacePattern.frostStipple:
        return _recordTile(96, (canvas, size) {
          final crystalPaint = Paint()
            ..isAntiAlias = false
            ..color = const Color(0xFFECEFF4);
          final facetPaint = Paint()
            ..isAntiAlias = false
            ..color = const Color(0xFF88C0D0);
          int seed = 44219;
          double next() {
            seed = (seed * 1103515245 + 12345) & 0x7fffffff;
            return seed / 0x7fffffff;
          }

          for (int i = 0; i < 64; i++) {
            final x = (next() * size).floorToDouble();
            final y = (next() * size).floorToDouble();
            final r = next() > 0.72 ? 1.5 : 1.0;
            canvas.drawRect(
              Rect.fromLTWH(x, y, r, r),
              i.isEven ? crystalPaint : facetPaint,
            );
          }
        });

      case AmbianceSurfacePattern.constellationSpecks:
        return _recordTile(64, (canvas, size) {
          // Ultra-sparse starlight pinpoint specks (~99.9% transparent/black)
          final starPaint = Paint()
            ..isAntiAlias = false
            ..color = const Color(0xFFD8DCE3);
          final blueStar = Paint()
            ..isAntiAlias = false
            ..color = const Color(0xFF4C9AFF);
          canvas.drawRect(const Rect.fromLTWH(11, 17, 1, 1), starPaint);
          canvas.drawRect(const Rect.fromLTWH(47, 9, 1, 1), blueStar);
          canvas.drawRect(const Rect.fromLTWH(29, 51, 1, 1), starPaint);
          canvas.drawRect(const Rect.fromLTWH(56, 38, 1.2, 1.2), starPaint);
        });

      default:
        return _recordTile(16, (_, __) {});
    }
  }

  static ImageShader _buildSyncScrimShader(AmbianceScrimPattern pattern) {
    switch (pattern) {
      case AmbianceScrimPattern.halftone:
        return _recordTile(16, (canvas, size) {
          const double spacing = 4.0;
          const double dotRadius = 0.75;
          final dotPaint = Paint()
            ..isAntiAlias = true
            ..color = Colors.white;
          for (double y = 0; y < size; y += spacing) {
            for (double x = 0; x < size; x += spacing) {
              canvas.drawCircle(
                Offset(x + spacing / 2, y + spacing / 2),
                dotRadius,
                dotPaint,
              );
            }
          }
        });

      case AmbianceScrimPattern.forgedHatch:
        return _recordTile(24, (canvas, size) {
          final hatchPaint = Paint()
            ..color = Colors.white
            ..strokeWidth = 0.8
            ..style = PaintingStyle.stroke;
          canvas.drawLine(const Offset(0, 24), const Offset(24, 0), hatchPaint);
          canvas.drawLine(const Offset(-12, 12), const Offset(12, -12), hatchPaint);
          canvas.drawLine(const Offset(12, 36), const Offset(36, 12), hatchPaint);
        });

      case AmbianceScrimPattern.terminalGrid:
        return _recordTile(16, (canvas, size) {
          final paint = Paint()
            ..isAntiAlias = false
            ..color = Colors.white;
          canvas.drawRect(const Rect.fromLTWH(0, 0, 1, 1), paint);
          canvas.drawRect(const Rect.fromLTWH(8, 8, 1, 1), paint);
          canvas.drawRect(Rect.fromLTWH(0, 4, size, 0.75), paint);
        });

      case AmbianceScrimPattern.blueprintDots:
        return _recordTile(24, (canvas, size) {
          final dotPaint = Paint()
            ..isAntiAlias = true
            ..color = Colors.white;
          canvas.drawCircle(const Offset(12, 12), 1.0, dotPaint);
        });

      case AmbianceScrimPattern.constellationEclipse:
        return _recordTile(64, (canvas, size) {
          // 99.9% untouched pure #000000 base; only 4 single-pixel pinpoints.
          final paint = Paint()
            ..isAntiAlias = false
            ..color = Colors.white;
          canvas.drawRect(const Rect.fromLTWH(9, 13, 1, 1), paint);
          canvas.drawRect(const Rect.fromLTWH(43, 21, 1, 1), paint);
          canvas.drawRect(const Rect.fromLTWH(23, 49, 1, 1), paint);
          canvas.drawRect(const Rect.fromLTWH(55, 57, 1, 1), paint);
        });

      case AmbianceScrimPattern.parchmentVignette:
        return _recordTile(32, (canvas, size) {
          final fiberPaint = Paint()
            ..color = Colors.white
            ..strokeWidth = 0.6;
          canvas.drawLine(const Offset(2, 7), const Offset(14, 7), fiberPaint);
          canvas.drawLine(const Offset(17, 21), const Offset(30, 21), fiberPaint);
        });

      case AmbianceScrimPattern.teaMist:
        return _recordTile(32, (canvas, size) {
          final wispPaint = Paint()
            ..color = Colors.white
            ..strokeWidth = 0.7;
          canvas.drawLine(const Offset(4, 11), const Offset(16, 13), wispPaint);
          canvas.drawLine(const Offset(18, 25), const Offset(29, 23), wispPaint);
        });

      case AmbianceScrimPattern.fjordSlate:
        return _recordTile(48, (canvas, size) {
          final frostPaint = Paint()
            ..color = Colors.white
            ..isAntiAlias = false;
          canvas.drawRect(const Rect.fromLTWH(7, 9, 1.5, 1.5), frostPaint);
          canvas.drawRect(const Rect.fromLTWH(29, 17, 1, 1), frostPaint);
          canvas.drawRect(const Rect.fromLTWH(15, 37, 1.5, 1.5), frostPaint);
          canvas.drawRect(const Rect.fromLTWH(41, 31, 1, 1), frostPaint);
        });
    }
  }

  static ImageShader _recordTile(
    int tileSize,
    void Function(Canvas canvas, double size) draw,
  ) {
    final double s = tileSize.toDouble();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, s, s));
    draw(canvas, s);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(tileSize, tileSize);
    picture.dispose();
    return _shaderFromImage(image);
  }

  // ---------------------------------------------------------------------------
  // Async pixel-decoded fractal / fiber tiles (64x64 or 128x128 RGBA)
  // ---------------------------------------------------------------------------

  static Future<void> _decodeAsyncSurfaceShader(AmbianceSurfacePattern pattern) {
    final completer = Completer<void>();
    late final int size;
    late final Uint8List pixels;

    switch (pattern) {
      case AmbianceSurfacePattern.brushedIron:
        size = 64;
        pixels = _generateBrushedIronPixels(size);
        break;
      case AmbianceSurfacePattern.laidLinen:
        size = 128;
        pixels = _generateLaidLinenPixels(size);
        break;
      case AmbianceSurfacePattern.kozoWashi:
        size = 128;
        pixels = _generateKozoWashiPixels(size);
        break;
      case AmbianceSurfacePattern.cartaNoise:
        size = 128;
        pixels = _generateCartaNoisePixels(size);
        break;
      default:
        completer.complete();
        return completer.future;
    }

    ui.decodeImageFromPixels(
      pixels,
      size,
      size,
      ui.PixelFormat.rgba8888,
      (image) {
        _surfaceShaders[pattern] = _shaderFromImage(image);
        _pendingSurface.remove(pattern);
        completer.complete();
      },
    );
    return completer.future;
  }

  static Future<void> _decodeAsyncScrimShader(AmbianceScrimPattern pattern) async {
    _scrimShaders[pattern] = _buildSyncScrimShader(pattern);
    _pendingScrim.remove(pattern);
  }

  /// 64x64 horizontal brushed cast-iron micro-grain for Ferrous.
  static Uint8List _generateBrushedIronPixels(int size) {
    final pixels = Uint8List(size * size * 4);
    int seed = 510931;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    int idx = 0;
    for (int y = 0; y < size; y++) {
      final rowStreak = next() * 0.65;
      for (int x = 0; x < size; x++) {
        final grain = (rowStreak + next() * 0.35).clamp(0.0, 1.0);
        final v = (180 + grain * 75).round().clamp(0, 255);
        pixels[idx] = v;
        pixels[idx + 1] = (v * 0.96).round();
        pixels[idx + 2] = (v * 0.92).round();
        pixels[idx + 3] = 255;
        idx += 4;
      }
    }
    return pixels;
  }

  /// 128x128 laid-linen archival paper fiber tile for Sepia.
  static Uint8List _generateLaidLinenPixels(int size) {
    final pixels = Uint8List(size * size * 4);
    int seed = 731942;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    int idx = 0;
    for (int y = 0; y < size; y++) {
      final bool isLaidRib = (y % 6 == 0);
      for (int x = 0; x < size; x++) {
        final bool isChainLine = (x % 32 == 0);
        double val = next() * 0.65 + (isLaidRib ? 0.22 : 0.0) + (isChainLine ? 0.13 : 0.0);
        val = val.clamp(0.0, 1.0);
        final r = (val * 135).round().clamp(0, 255);
        final g = (val * 102).round().clamp(0, 255);
        final b = (val * 74).round().clamp(0, 255);
        pixels[idx] = r;
        pixels[idx + 1] = g;
        pixels[idx + 2] = b;
        pixels[idx + 3] = 255;
        idx += 4;
      }
    }
    return pixels;
  }

  /// 128x128 handmade kozo mulberry fiber tile for Matcha.
  static Uint8List _generateKozoWashiPixels(int size) {
    final pixels = Uint8List(size * size * 4);
    int seed = 319877;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    final field = List<double>.filled(size * size, 0.5);
    for (int i = 0; i < field.length; i++) {
      field[i] = 0.35 + next() * 0.3;
    }

    // Stamp gentle diagonal mulberry fibers wrapping seamlessly across tile
    for (int f = 0; f < 42; f++) {
      double fx = next() * size;
      double fy = next() * size;
      final angle = next() * math.pi;
      final len = 10 + (next() * 20).round();
      final dx = math.cos(angle);
      final dy = math.sin(angle);
      final weight = next() > 0.5 ? 0.30 : -0.22;
      for (int s = 0; s < len; s++) {
        final px = ((fx + dx * s).round() % size + size) % size;
        final py = ((fy + dy * s).round() % size + size) % size;
        final offset = py * size + px;
        field[offset] = (field[offset] + weight).clamp(0.0, 1.0);
      }
    }

    int idx = 0;
    for (int i = 0; i < field.length; i++) {
      final v = field[i];
      pixels[idx] = (v * 82).round().clamp(0, 255);
      pixels[idx + 1] = (v * 124).round().clamp(0, 255);
      pixels[idx + 2] = (v * 92).round().clamp(0, 255);
      pixels[idx + 3] = 255;
      idx += 4;
    }
    return pixels;
  }

  /// 128x128 4-octave fractal Carta noise matching `EInkPaperNoiseOverlay`.
  static Uint8List _generateCartaNoisePixels(int size) {
    final pixels = Uint8List(size * size * 4);
    int seed = 918273;
    double nextDouble() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    final grid = List.generate(
      size,
      (_) => List.generate(size, (_) => nextDouble()),
    );

    int idx = 0;
    for (int y = 0; y < size; y++) {
      for (int x = 0; x < size; x++) {
        double val = 0.0;
        double amp = 0.55;
        double totalAmp = 0.0;
        for (int oct = 0; oct < 4; oct++) {
          final int step = (1 << oct);
          final int nx = (x * step) % size;
          final int ny = (y * step) % size;
          val += grid[ny][nx] * amp;
          totalAmp += amp;
          amp *= 0.5;
        }
        val /= totalAmp;
        final int byteVal = (val * 255).clamp(0, 255).toInt();
        pixels[idx] = byteVal;
        pixels[idx + 1] = byteVal;
        pixels[idx + 2] = byteVal;
        pixels[idx + 3] = 255;
        idx += 4;
      }
    }
    return pixels;
  }
}

/// Zero-bloat, O(1) GPU-tiled ambient surface overlay widget.
/// Wrapped in [IgnorePointer] + [RepaintBoundary]; returns `SizedBox.shrink()`
/// when [pattern] is [AmbianceSurfacePattern.none] or [opacity] <= 0.
class AmbianceSurfaceOverlay extends StatefulWidget {
  final AmbianceSurfacePattern pattern;
  final double opacity;
  final Color? tintColor;

  const AmbianceSurfaceOverlay({
    super.key,
    required this.pattern,
    required this.opacity,
    this.tintColor,
  });

  @override
  State<AmbianceSurfaceOverlay> createState() => _AmbianceSurfaceOverlayState();
}

class _AmbianceSurfaceOverlayState extends State<AmbianceSurfaceOverlay> {
  @override
  void initState() {
    super.initState();
    _ensureReady();
  }

  @override
  void didUpdateWidget(covariant AmbianceSurfaceOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pattern != widget.pattern) {
      _ensureReady();
    }
  }

  void _ensureReady() {
    final future = AmbianceTextureCache.ensureSurfaceReady(widget.pattern);
    if (future != null) {
      future.then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pattern == AmbianceSurfacePattern.none || widget.opacity <= 0.0) {
      return const SizedBox.shrink();
    }
    final paint = AmbianceTextureCache.getSurfacePaint(
      widget.pattern,
      opacity: widget.opacity,
      tintColor: widget.tintColor,
    );
    if (paint == null) {
      return const SizedBox.shrink();
    }

    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _TiledPaintPainter(paint: paint),
          size: Size.infinite,
        ),
      ),
    );
  }
}

/// Zero-bloat, O(1) GPU-tiled modal backdrop scrim overlay for sheets,
/// dialogs, and the expanded Floating Bubble canvas.
class AmbianceScrimOverlay extends StatefulWidget {
  final AmbianceScrimPattern pattern;
  final Color baseColor;
  final double baseOpacity;
  final Color? patternColor;
  final double patternOpacity;

  const AmbianceScrimOverlay({
    super.key,
    required this.pattern,
    required this.baseColor,
    required this.baseOpacity,
    this.patternColor,
    this.patternOpacity = 0.0,
  });

  @override
  State<AmbianceScrimOverlay> createState() => _AmbianceScrimOverlayState();
}

class _AmbianceScrimOverlayState extends State<AmbianceScrimOverlay> {
  @override
  void initState() {
    super.initState();
    _ensureReady();
  }

  @override
  void didUpdateWidget(covariant AmbianceScrimOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pattern != widget.pattern) {
      _ensureReady();
    }
  }

  void _ensureReady() {
    final future = AmbianceTextureCache.ensureScrimReady(widget.pattern);
    if (future != null) {
      future.then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final basePaint = AmbianceTextureCache.getSolidPaint(
      widget.baseColor.withValues(alpha: widget.baseOpacity.clamp(0.0, 1.0)),
    );
    final patternPaint = (widget.patternColor != null && widget.patternOpacity > 0.0)
        ? AmbianceTextureCache.getScrimPatternPaint(
            widget.pattern,
            patternColor: widget.patternColor!,
            patternOpacity: widget.patternOpacity,
          )
        : null;

    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _ScrimOverlayPainter(
            basePaint: basePaint,
            patternPaint: patternPaint,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _TiledPaintPainter extends CustomPainter {
  final Paint paintObj;

  const _TiledPaintPainter({required Paint paint}) : paintObj = paint;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, paintObj);
  }

  @override
  bool shouldRepaint(covariant _TiledPaintPainter oldDelegate) =>
      oldDelegate.paintObj != paintObj;
}

class _ScrimOverlayPainter extends CustomPainter {
  final Paint basePaint;
  final Paint? patternPaint;

  const _ScrimOverlayPainter({
    required this.basePaint,
    required this.patternPaint,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, basePaint);
    if (patternPaint != null) {
      canvas.drawRect(rect, patternPaint!);
    }
  }

  @override
  bool shouldRepaint(covariant _ScrimOverlayPainter oldDelegate) =>
      oldDelegate.basePaint != basePaint ||
      oldDelegate.patternPaint != patternPaint;
}
