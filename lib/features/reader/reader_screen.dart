import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/models/book_format.dart';
import 'package:ferrous/data/repositories/book_repository.dart';
import 'package:ferrous/features/reader/models/annotation_preview_jump.dart';
import 'package:ferrous/features/reader/pdf_reader.dart';
import 'package:ferrous/features/reader/epub_reader.dart';
import 'package:ferrous/features/reader/cbz_reader.dart';
import 'package:ferrous/features/reader/docx_reader.dart';
import 'package:ferrous/features/reader/mobi_reader.dart';
import 'package:ferrous/features/reader/txt_reader.dart';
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
  ProgressLockedBookRepository? _lockedRepo;
  late bool _isPeeking;

  @override
  void initState() {
    super.initState();
    _isPeeking = widget.previewJump != null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.previewJump != null && _lockedRepo == null) {
      _lockedRepo = ProgressLockedBookRepository(context.read<BookRepository>());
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
    final jump = widget.previewJump;
    if (!_isPeeking || jump == null) {
      return readerWidget;
    }

    return Stack(
      children: [
        readerWidget,
        Positioned(
          left: 16,
          right: 16,
          top: kToolbarHeight + 8,
          child: SafeArea(
            bottom: false,
            child: Center(
              child: _PeekingBanner(
                jump: jump,
                onBack: () => Navigator.of(context).maybePop(),
                onReadHere: _unlockAndMoveProgressHere,
              ),
            ),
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

class _PeekingBanner extends StatelessWidget {
  final AnnotationPreviewJump jump;
  final VoidCallback onBack;
  final VoidCallback onReadHere;

  const _PeekingBanner({
    required this.jump,
    required this.onBack,
    required this.onReadHere,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    AppTheme? currentTheme;
    try {
      currentTheme = context.watch<AppTheme?>();
    } catch (_) {}
    final isEInk = currentTheme == AppTheme.eInk;

    final label = jump.savedSectionIndex == jump.targetChapterIndex
        ? 'Peeking annotation • Progress locked'
        : 'Peeking Ch. ${jump.targetChapterIndex + 1} • Saved: Ch. ${jump.savedSectionIndex + 1}';

    return Material(
      elevation: isEInk ? 0 : 4,
      color: isEInk
          ? const Color(0xFFEAE6DF)
          : theme.colorScheme.inverseSurface.withValues(alpha: 0.94),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(isEInk ? 4 : 24),
        side: isEInk
            ? const BorderSide(color: Color(0xFF1A1A18), width: 1.5)
            : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.visibility_outlined,
              size: 16,
              color: isEInk
                  ? const Color(0xFF1A1A18)
                  : theme.colorScheme.onInverseSurface,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isEInk
                      ? const Color(0xFF1A1A18)
                      : theme.colorScheme.onInverseSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: onBack,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                foregroundColor: isEInk
                    ? const Color(0xFF1A1A18)
                    : theme.colorScheme.inversePrimary,
              ),
              child: const Text('Back', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            ),
            TextButton(
              onPressed: onReadHere,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                foregroundColor: isEInk
                    ? const Color(0xFF1A1A18)
                    : theme.colorScheme.inversePrimary,
              ),
              child: const Text('Read here', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }
}
