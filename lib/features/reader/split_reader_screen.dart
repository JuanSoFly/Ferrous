import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_settings_controller.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_action_helper.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/reader_screen.dart';

class SplitReaderScreen extends StatefulWidget {
  final Book leftBook;
  final Book rightBook;

  const SplitReaderScreen({
    super.key,
    required this.leftBook,
    required this.rightBook,
  });

  @override
  State<SplitReaderScreen> createState() => _SplitReaderScreenState();
}

class _SplitReaderScreenState extends State<SplitReaderScreen> {
  double _dividerPosition = 0.5;
  bool _detachedSuspendedBooks = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_detachedSuspendedBooks) {
      _detachedSuspendedBooks = true;
      try {
        final session = context.read<BubbleSessionController>();
        session.detachBookIfSuspended(widget.leftBook.id);
        session.detachBookIfSuspended(widget.rightBook.id);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    bool bubbleModeEnabled = false;
    try {
      bubbleModeEnabled =
          context.watch<BubbleSettingsController>().bubbleModeEnabled;
    } catch (_) {}

    return Scaffold(
      appBar: AppBar(
        title: const Text('Split View'),
        actions: [
          if (bubbleModeEnabled)
            IconButton(
              icon: const Icon(Icons.picture_in_picture_alt_outlined),
              tooltip: 'Bubble both books',
              onPressed: () {
                HapticFeedback.lightImpact();
                BubbleActionHelper.bubbleSplitViewBooks(
                  context,
                  leftBook: widget.leftBook,
                  rightBook: widget.rightBook,
                );
              },
            ),
          IconButton(
            icon: const Icon(Icons.swap_horiz),
            onPressed: () {
              // Swap books
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  builder: (context) => SplitReaderScreen(
                    leftBook: widget.rightBook,
                    rightBook: widget.leftBook,
                  ),
                ),
              );
            },
            tooltip: 'Swap Positions',
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final leftWidth = constraints.maxWidth * _dividerPosition;
          final rightWidth = constraints.maxWidth * (1 - _dividerPosition);

          return Row(
            children: [
              SizedBox(
                width: leftWidth - 4,
                child: ReaderHostContext(
                  data: const ReaderHostData.split(),
                  child: ReaderScreen(book: widget.leftBook),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    _dividerPosition += details.delta.dx / constraints.maxWidth;
                    _dividerPosition = _dividerPosition.clamp(0.2, 0.8);
                  });
                },
                child: Container(
                  width: 8,
                  color: Theme.of(context).dividerColor,
                  child: const Center(
                    child: Icon(Icons.drag_indicator, size: 16),
                  ),
                ),
              ),
              SizedBox(
                width: rightWidth - 4,
                child: ReaderHostContext(
                  data: const ReaderHostData.split(),
                  child: ReaderScreen(book: widget.rightBook),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
