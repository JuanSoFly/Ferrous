import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/book_format.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_action_helper.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/pdf_reader.dart';
import 'package:ferrous/features/reader/epub_reader.dart';
import 'package:ferrous/features/reader/cbz_reader.dart';
import 'package:ferrous/features/reader/docx_reader.dart';
import 'package:ferrous/features/reader/mobi_reader.dart';
import 'package:ferrous/features/reader/txt_reader.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Reader builder function type.
typedef ReaderBuilder = Widget Function(
  Book book,
  BookRepository repository,
  AnnotationPreviewJump? previewJump,
);

/// Registry of reader widgets by format.
final Map<BookFormat, ReaderBuilder> _readerBuilders = {
  BookFormat.pdf: (book, repo, _) => PdfReaderScreen(book: book, repository: repo),
  BookFormat.epub: (book, repo, jump) =>
      EpubReaderScreen(book: book, repository: repo, previewJump: jump),
  BookFormat.cbz: (book, repo, _) => CbzReaderScreen(book: book, repository: repo),
  BookFormat.cbr: (book, repo, _) => CbzReaderScreen(book: book, repository: repo),
  BookFormat.docx: (book, repo, _) => DocxReaderScreen(book: book, repository: repo),
  BookFormat.mobi: (book, repo, jump) =>
      MobiReaderScreen(book: book, repository: repo, previewJump: jump),
  BookFormat.azw: (book, repo, jump) =>
      MobiReaderScreen(book: book, repository: repo, previewJump: jump),
  BookFormat.azw3: (book, repo, jump) =>
      MobiReaderScreen(book: book, repository: repo, previewJump: jump),
  BookFormat.txt: (book, repo, jump) =>
      TxtReaderScreen(book: book, repository: repo, previewJump: jump),
};

class ReaderScreen extends StatefulWidget {
  final Book book;
  final AnnotationPreviewJump? previewJump;

  const ReaderScreen({
    super.key,
    required this.book,
    this.previewJump,
  });

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final Object _fullScreenRegistrationToken = Object();
  ProgressLockedBookRepository? _lockedRepo;
  BubbleSessionController? _bubbleSession;
  late bool _isPeeking;
  bool _markedOpened = false;

  @override
  void initState() {
    super.initState();
    _isPeeking = widget.previewJump != null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_markedOpened && widget.previewJump == null) {
      _markedOpened = true;
      try {
        unawaited(context.read<BookRepository>().markBookOpened(widget.book.id));
      } catch (_) {}
    }
    if (widget.previewJump != null && _lockedRepo == null) {
      _lockedRepo = ProgressLockedBookRepository(context.read<BookRepository>());
    }

    final existingHost = ReaderHostContext.maybeOf(context);
    final isFullScreenHost = existingHost == null || existingHost.data.isFullScreen;
    if (isFullScreenHost && widget.previewJump == null) {
      try {
        _bubbleSession = context.read<BubbleSessionController>();
        _bubbleSession?.registerFullScreenReader(
          token: _fullScreenRegistrationToken,
          bookId: widget.book.id,
          popReader: _popForAutoMinimize,
        );
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _bubbleSession?.unregisterFullScreenReader(_fullScreenRegistrationToken);
    super.dispose();
  }

  void _popForAutoMinimize() {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
  }

  Future<void> _unlockAndMoveProgressHere() async {
    final lockedRepo = _lockedRepo;
    if (lockedRepo != null) {
      await lockedRepo.unlockAndFlush(fallbackBook: widget.book);
    }
    if (mounted) {
      setState(() {
        _isPeeking = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reading progress moved here'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  void _handleMinimizeToBubble() {
    if (!mounted) return;
    BubbleActionHelper.minimizeFullScreenReader(
      context,
      widget.book,
    );
  }

  @override
  Widget build(BuildContext context) {
    final BookRepository bookRepository =
        _lockedRepo ?? context.read<BookRepository>();
    final format = BookFormat.fromString(widget.book.format);

    final builder = _readerBuilders[format];
    if (builder == null) {
      return _buildUnsupportedScreen(context, widget.book.format);
    }

    final readerWidget = builder(widget.book, bookRepository, widget.previewJump);
    final existingHost = ReaderHostContext.maybeOf(context);
    Widget hostedReader = readerWidget;

    if (existingHost == null) {
      bool bubbleModeEnabled = false;
      try {
        bubbleModeEnabled =
            context.watch<BubbleSettingsController>().bubbleModeEnabled;
      } catch (_) {}

      hostedReader = ReaderHostContext(
        data: ReaderHostData.fullScreen(
          onMinimizeToBubble: (bubbleModeEnabled && widget.previewJump == null)
              ? _handleMinimizeToBubble
              : null,
        ),
        child: readerWidget,
      );
    }

    final jump = widget.previewJump;
    if (!_isPeeking || jump == null) {
      return hostedReader;
    }

    return Stack(
      children: [
        hostedReader,
        Positioned.fill(
          child: _DraggablePeekingOverlay(
            jump: jump,
            onBack: () => Navigator.of(context).maybePop(),
            onReadHere: _unlockAndMoveProgressHere,
          ),
        ),
      ],
    );
  }

  Widget _buildUnsupportedScreen(BuildContext context, String format) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.book.title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.info_outline, size: 64, color: Colors.orange),
              const SizedBox(height: 16),
              Text(
                '$format format not yet supported',
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'Location: ${widget.book.sourceType == BookSourceType.imported ? widget.book.filePath : (widget.book.sourceUri ?? 'Unknown')}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DraggablePeekingOverlay extends StatefulWidget {
  final AnnotationPreviewJump jump;
  final VoidCallback onBack;
  final VoidCallback onReadHere;

  const _DraggablePeekingOverlay({
    required this.jump,
    required this.onBack,
    required this.onReadHere,
  });

  @override
  State<_DraggablePeekingOverlay> createState() =>
      _DraggablePeekingOverlayState();
}

class _DraggablePeekingOverlayState extends State<_DraggablePeekingOverlay> {
  final GlobalKey _widgetKey = GlobalKey();
  Offset? _position;
  bool _isCollapsed = false;

  Offset _clampPosition(
    Offset raw,
    BoxConstraints constraints,
    EdgeInsets padding,
  ) {
    final size = _widgetKey.currentContext?.size ??
        (_isCollapsed ? const Size(40, 40) : const Size(220, 38));
    final minX = padding.left + 8.0;
    final maxX =
        (constraints.maxWidth - padding.right - size.width - 8.0).clamp(minX, double.infinity);
    final minY = padding.top + 8.0;
    final maxY =
        (constraints.maxHeight - padding.bottom - size.height - 8.0).clamp(minY, double.infinity);
    return Offset(
      raw.dx.clamp(minX, maxX),
      raw.dy.clamp(minY, maxY),
    );
  }

  void _toggleCollapsed(BoxConstraints constraints, EdgeInsets padding) {
    setState(() {
      _isCollapsed = !_isCollapsed;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _position == null) return;
      final clamped = _clampPosition(_position!, constraints, padding);
      if (clamped != _position) {
        setState(() {
          _position = clamped;
        });
      }
    });
  }

  Offset _currentTopLeft(BoxConstraints constraints, EdgeInsets padding) {
    final size = _widgetKey.currentContext?.size ??
        (_isCollapsed ? const Size(40, 40) : const Size(220, 38));
    return Offset(
      constraints.maxWidth - padding.right - size.width - 8.0,
      constraints.maxHeight - padding.bottom - size.height - 8.0,
    );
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
    final isEInk = ambiance.isEInk;
    final isSharp = isEInk || ambiance.appTheme == AppTheme.console;
    final padding = MediaQuery.paddingOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final clampedPos = _position != null
            ? _clampPosition(_position!, constraints, padding)
            : null;

        final bgColor = isEInk
            ? EInkTokens.paperSurface
            : ambiance.surface.primarySurface.withValues(alpha: 0.96);
        final fgColor = isEInk
            ? EInkTokens.carbonInk
            : theme.colorScheme.onSurface;
        final actionColor = isEInk
            ? EInkTokens.carbonInk
            : theme.colorScheme.primary;
        final borderColor = isEInk
            ? EInkTokens.carbonInk
            : ambiance.surface.activeBorderColor;

        final label = widget.jump.savedSectionIndex == widget.jump.targetChapterIndex
            ? 'Peeking'
            : 'Ch.${widget.jump.targetChapterIndex + 1} · Saved ${widget.jump.savedSectionIndex + 1}';

        final child = GestureDetector(
          key: _widgetKey,
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) {
            _position ??= _clampPosition(
              _currentTopLeft(constraints, padding),
              constraints,
              padding,
            );
          },
          onPanUpdate: (details) {
            setState(() {
              final base = _position ?? _currentTopLeft(constraints, padding);
              _position = _clampPosition(
                base + details.delta,
                constraints,
                padding,
              );
            });
          },
          child: _isCollapsed
              ? Material(
                  elevation: isEInk || ambiance.shadows.popupShadow == null ? 0 : 4,
                  color: bgColor,
                  shape: isSharp
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(ambiance.radius.control),
                          side: BorderSide(
                            color: borderColor,
                            width: ambiance.surface.structuralBorderWidth,
                          ),
                        )
                      : CircleBorder(
                          side: BorderSide(
                            color: borderColor,
                            width: ambiance.surface.structuralBorderWidth,
                          ),
                        ),
                  child: InkWell(
                    customBorder: isSharp
                        ? RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(ambiance.radius.control),
                          )
                        : const CircleBorder(),
                    onTap: () => _toggleCollapsed(constraints, padding),
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Tooltip(
                        message: 'Show peeking controls',
                        child: Icon(
                          Icons.visibility_outlined,
                          size: 20,
                          color: fgColor,
                        ),
                      ),
                    ),
                  ),
                )
              : Material(
                  elevation: isEInk || ambiance.shadows.popupShadow == null ? 0 : 4,
                  color: bgColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(ambiance.radius.pill),
                    side: BorderSide(
                      color: borderColor,
                      width: ambiance.surface.structuralBorderWidth,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _toggleCollapsed(constraints, padding),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Tooltip(
                              message: 'Hide to eye icon',
                              child: Icon(
                                Icons.visibility_off_outlined,
                                size: 16,
                                color: fgColor,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: fgColor,
                          ),
                        ),
                        const SizedBox(width: 4),
                        TextButton(
                          onPressed: widget.onBack,
                          style: TextButton.styleFrom(
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            foregroundColor: actionColor,
                          ),
                          child: const Text(
                            'Back',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: widget.onReadHere,
                          style: TextButton.styleFrom(
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            foregroundColor: actionColor,
                          ),
                          child: const Text(
                            'Read here',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        );

        return Stack(
          children: [
            if (clampedPos != null)
              Positioned(
                left: clampedPos.dx,
                top: clampedPos.dy,
                child: child,
              )
            else
              Positioned(
                right: padding.right + 8.0,
                bottom: padding.bottom + 8.0,
                child: child,
              ),
          ],
        );
      },
    );
  }
}
