import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/features/bubbles/models/bubble_book_slot.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_book_avatar.dart';
import 'package:ferrous/features/settings/app_themes.dart';

typedef BubbleHeadDragStartCallback = void Function(
  BubbleBookSlot slot,
  Offset headCenterGlobal,
  Offset pointerGlobal,
);

typedef BubbleHeadDragUpdateCallback = void Function(Offset pointerGlobal);

typedef BubbleHeadDragEndCallback = void Function({required bool cancelled});

/// Horizontal Messenger-style strip of `52dp` book cover heads + trailing `+`
/// quick-picker button rendered under `SafeArea` at the top of
/// `BubbleCanvasRoot`.
///
/// - Active head: `2.5dp` primary ring, `1.06x` scale, tap collapses to head.
/// - Inactive heads: `0.85` opacity, tap switches cleanly to that book.
/// - Background TTS owner: static mini speaker badge (zero continuous animation).
/// - Individual head drag: vertical downward drag or long-press drag notifies
///   `BubbleCanvasRoot` to move a floating `Transform.translate` copy toward the
///   bottom magnetic `X` dismiss target.
class BubbleHeadStrip extends StatefulWidget {
  static const double headDiameter = 52.0;
  static const double slotWidth = 58.0;
  static const double slotSpacing = 8.0;
  static const double slotPitch = slotWidth + slotSpacing;
  static const double horizontalPadding = 12.0;
  static const double stripHeight = 64.0;

  final List<BubbleBookSlot> slots;
  final String? activeBookId;
  final String? ttsOwnerBookId;
  final bool isEInk;
  final String? draggingBookId;
  final ValueNotifier<double?> activeHeadCenterXNotifier;
  final VoidCallback onCollapseRequested;
  final ValueChanged<String> onSelectBook;
  final VoidCallback onAddBookRequested;
  final BubbleHeadDragStartCallback onHeadDragStart;
  final BubbleHeadDragUpdateCallback onHeadDragUpdate;
  final BubbleHeadDragEndCallback onHeadDragEnd;

  const BubbleHeadStrip({
    super.key,
    required this.slots,
    required this.activeBookId,
    required this.ttsOwnerBookId,
    required this.isEInk,
    required this.draggingBookId,
    required this.activeHeadCenterXNotifier,
    required this.onCollapseRequested,
    required this.onSelectBook,
    required this.onAddBookRequested,
    required this.onHeadDragStart,
    required this.onHeadDragUpdate,
    required this.onHeadDragEnd,
  });

  @override
  State<BubbleHeadStrip> createState() => _BubbleHeadStripState();
}

class _BubbleHeadStripState extends State<BubbleHeadStrip> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_publishActiveHeadCenterX);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ensureActiveHeadVisible(animate: false);
      _publishActiveHeadCenterX();
    });
  }

  @override
  void didUpdateWidget(covariant BubbleHeadStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final activeChanged = oldWidget.activeBookId != widget.activeBookId;
    final slotsChanged = oldWidget.slots.length != widget.slots.length ||
        !_sameSlotOrder(oldWidget.slots, widget.slots);
    final dragChanged = oldWidget.draggingBookId != widget.draggingBookId;

    if (activeChanged || slotsChanged || dragChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (activeChanged || slotsChanged) {
          _ensureActiveHeadVisible(animate: !widget.isEInk);
        }
        _publishActiveHeadCenterX();
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_publishActiveHeadCenterX);
    _scrollController.dispose();
    super.dispose();
  }

  bool _sameSlotOrder(List<BubbleBookSlot> a, List<BubbleBookSlot> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].bookId != b[i].bookId) return false;
    }
    return true;
  }

  void _ensureActiveHeadVisible({required bool animate}) {
    if (!_scrollController.hasClients) return;
    final activeId = widget.activeBookId;
    if (activeId == null) return;
    final idx = widget.slots.indexWhere((s) => s.bookId == activeId);
    if (idx == -1) return;

    final position = _scrollController.position;
    final itemLeft =
        BubbleHeadStrip.horizontalPadding + (idx * BubbleHeadStrip.slotPitch);
    final itemRight = itemLeft + BubbleHeadStrip.slotWidth;
    final visibleLeft = position.pixels;
    final visibleRight = visibleLeft + position.viewportDimension;

    double? targetOffset;
    if (itemLeft < visibleLeft + BubbleHeadStrip.horizontalPadding) {
      targetOffset =
          (itemLeft - BubbleHeadStrip.horizontalPadding).clamp(0.0, position.maxScrollExtent);
    } else if (itemRight > visibleRight - BubbleHeadStrip.horizontalPadding) {
      targetOffset =
          (itemRight - position.viewportDimension + BubbleHeadStrip.horizontalPadding)
              .clamp(0.0, position.maxScrollExtent);
    }

    if (targetOffset == null || (targetOffset - position.pixels).abs() < 1.0) {
      return;
    }

    final ambiance = context.ambiance;
    if (animate && !ambiance.motion.shouldDisableMotion(context)) {
      _scrollController.animateTo(
        targetOffset,
        duration: ambiance.motion.microDuration,
        curve: ambiance.motion.enterCurve,
      );
    } else {
      _scrollController.jumpTo(targetOffset);
    }
  }

  void _publishActiveHeadCenterX() {
    final activeId = widget.activeBookId;
    if (activeId == null || widget.draggingBookId == activeId) {
      if (widget.activeHeadCenterXNotifier.value != null) {
        widget.activeHeadCenterXNotifier.value = null;
      }
      return;
    }

    final idx = widget.slots.indexWhere((s) => s.bookId == activeId);
    if (idx == -1) {
      if (widget.activeHeadCenterXNotifier.value != null) {
        widget.activeHeadCenterXNotifier.value = null;
      }
      return;
    }

    final scrollOffset =
        _scrollController.hasClients ? _scrollController.offset : 0.0;
    final centerX = BubbleHeadStrip.horizontalPadding +
        (idx * BubbleHeadStrip.slotPitch) +
        (BubbleHeadStrip.slotWidth / 2.0) -
        scrollOffset;

    final prev = widget.activeHeadCenterXNotifier.value;
    if (prev == null || (prev - centerX).abs() > 0.25) {
      widget.activeHeadCenterXNotifier.value = centerX;
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalItems = widget.slots.length + 1; // Cover heads + trailing "+"

    return SizedBox(
      height: BubbleHeadStrip.stripHeight,
      child: ListView.builder(
        controller: _scrollController,
        scrollDirection: Axis.horizontal,
        physics: widget.draggingBookId != null
            ? const NeverScrollableScrollPhysics()
            : (widget.isEInk
                ? const ClampingScrollPhysics()
                : const BouncingScrollPhysics()),
        padding: const EdgeInsets.symmetric(
          horizontal: BubbleHeadStrip.horizontalPadding,
        ),
        itemCount: totalItems,
        itemBuilder: (context, index) {
          if (index == widget.slots.length) {
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: _AddBubbleHeadButton(
                isEInk: widget.isEInk,
                onTap: widget.onAddBookRequested,
              ),
            );
          }

          final slot = widget.slots[index];
          final isActive = slot.bookId == widget.activeBookId;
          final isTtsOwner = slot.bookId == widget.ttsOwnerBookId;
          final isBeingDragged = slot.bookId == widget.draggingBookId;

          return Padding(
            padding: const EdgeInsets.only(right: BubbleHeadStrip.slotSpacing),
            child: _BubbleHeadItem(
              key: ValueKey<String>(slot.bookId),
              slot: slot,
              isActive: isActive,
              isTtsOwner: isTtsOwner,
              isEInk: widget.isEInk,
              isBeingDragged: isBeingDragged,
              onTap: () {
                if (isActive) {
                  HapticFeedback.lightImpact();
                  widget.onCollapseRequested();
                } else {
                  HapticFeedback.selectionClick();
                  widget.onSelectBook(slot.bookId);
                }
              },
              onDragStart: widget.onHeadDragStart,
              onDragUpdate: widget.onHeadDragUpdate,
              onDragEnd: widget.onHeadDragEnd,
            ),
          );
        },
      ),
    );
  }
}

class _BubbleHeadItem extends StatefulWidget {
  final BubbleBookSlot slot;
  final bool isActive;
  final bool isTtsOwner;
  final bool isEInk;
  final bool isBeingDragged;
  final VoidCallback onTap;
  final BubbleHeadDragStartCallback onDragStart;
  final BubbleHeadDragUpdateCallback onDragUpdate;
  final BubbleHeadDragEndCallback onDragEnd;

  const _BubbleHeadItem({
    super.key,
    required this.slot,
    required this.isActive,
    required this.isTtsOwner,
    required this.isEInk,
    required this.isBeingDragged,
    required this.onTap,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  @override
  State<_BubbleHeadItem> createState() => _BubbleHeadItemState();
}

class _BubbleHeadItemState extends State<_BubbleHeadItem> {
  bool _verticalDragActive = false;
  bool _longPressDragActive = false;

  Offset _currentHeadCenterGlobal() {
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      return box.localToGlobal(box.size.center(Offset.zero));
    }
    return Offset.zero;
  }

  void _startVerticalDrag(DragStartDetails details) {
    if (_longPressDragActive) return;
    _verticalDragActive = true;
    widget.onDragStart(
      widget.slot,
      _currentHeadCenterGlobal(),
      details.globalPosition,
    );
  }

  void _updateVerticalDrag(DragUpdateDetails details) {
    if (!_verticalDragActive) return;
    widget.onDragUpdate(details.globalPosition);
  }

  void _endVerticalDrag(DragEndDetails details) {
    if (!_verticalDragActive) return;
    _verticalDragActive = false;
    widget.onDragEnd(cancelled: false);
  }

  void _cancelVerticalDrag() {
    if (!_verticalDragActive) return;
    _verticalDragActive = false;
    widget.onDragEnd(cancelled: true);
  }

  void _startLongPress(LongPressStartDetails details) {
    if (_verticalDragActive) return;
    _longPressDragActive = true;
    HapticFeedback.selectionClick();
    widget.onDragStart(
      widget.slot,
      _currentHeadCenterGlobal(),
      details.globalPosition,
    );
  }

  void _moveLongPress(LongPressMoveUpdateDetails details) {
    if (!_longPressDragActive) return;
    widget.onDragUpdate(details.globalPosition);
  }

  void _endLongPress(LongPressEndDetails details) {
    if (!_longPressDragActive) return;
    _longPressDragActive = false;
    widget.onDragEnd(cancelled: false);
  }

  void _cancelLongPress() {
    if (!_longPressDragActive) return;
    _longPressDragActive = false;
    widget.onDragEnd(cancelled: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final isEInk = widget.isEInk || ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;
    final isActive = widget.isActive;
    final duration = ambiance.motion.effectiveDuration(
      context,
      ambiance.motion.microDuration,
    );

    final Color ringColor = isEInk
        ? (isActive ? EInkTokens.carbonInk : EInkTokens.hairlineInk)
        : (isActive
            ? theme.colorScheme.primary
            : ambiance.surface.borderColor.withValues(alpha: 0.85));

    final double ringWidth = isActive ? 2.5 : 1.5;
    final BorderRadius? avatarRadius = isConsole ? BorderRadius.circular(4) : null;

    final Widget avatarWithRing = Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: <Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            shape: isConsole ? BoxShape.rectangle : BoxShape.circle,
            borderRadius: avatarRadius,
            border: Border.all(
              color: ringColor,
              width: ringWidth,
            ),
            boxShadow: (isEInk || isConsole)
                ? null
                : <BoxShadow>[
                    BoxShadow(
                      color: isActive
                          ? const Color(0x59000000)
                          : const Color(0x38000000),
                      blurRadius: isActive ? 8 : 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: Padding(
            padding: EdgeInsets.all(ringWidth),
            child: BubbleBookAvatar(
              title: widget.slot.title,
              coverPath: widget.slot.coverPath,
              size: BubbleHeadStrip.headDiameter - (ringWidth * 2),
              isEInkOverride: isEInk,
              borderRadius: isConsole ? BorderRadius.circular(2) : null,
            ),
          ),
        ),
        if (widget.isTtsOwner)
          Positioned(
            right: -1,
            bottom: -1,
            child: BubbleStaticSpeakerBadge(isEInk: isEInk),
          ),
      ],
    );

    return Semantics(
      button: true,
      selected: isActive,
      label: isActive
          ? '${widget.slot.title}, active bubble. Tap to collapse or drag down to remove.'
          : '${widget.slot.title}. Tap to switch book or drag down to remove.',
      child: Tooltip(
        message: isActive ? '${widget.slot.title} (tap to hide)' : widget.slot.title,
        waitDuration: const Duration(milliseconds: 600),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onVerticalDragStart: _startVerticalDrag,
          onVerticalDragUpdate: _updateVerticalDrag,
          onVerticalDragEnd: _endVerticalDrag,
          onVerticalDragCancel: _cancelVerticalDrag,
          onLongPressStart: _startLongPress,
          onLongPressMoveUpdate: _moveLongPress,
          onLongPressEnd: _endLongPress,
          onLongPressCancel: _cancelLongPress,
          child: SizedBox(
            width: BubbleHeadStrip.slotWidth,
            height: BubbleHeadStrip.stripHeight,
            child: Center(
              child: AnimatedOpacity(
                opacity: widget.isBeingDragged ? 0.0 : (isActive ? 1.0 : 0.85),
                duration: duration,
                child: AnimatedScale(
                  scale: isActive ? 1.06 : 1.0,
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  child: avatarWithRing,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Static mini speaker badge indicating which book currently owns background
/// TTS playback. Uses zero animations or shaders so compositor cost stays 0.
class BubbleStaticSpeakerBadge extends StatelessWidget {
  final bool isEInk;

  const BubbleStaticSpeakerBadge({
    super.key,
    required this.isEInk,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool effectiveEInk = isEInk || ambiance.isEInk;
    final bool isConsole = ambiance.appTheme == AppTheme.console;
    final Color fillColor = effectiveEInk
        ? EInkTokens.paperSurface
        : ambiance.surface.primarySurface;
    final Color borderColor = effectiveEInk
        ? EInkTokens.carbonInk
        : ambiance.surface.activeBorderColor;
    final Color iconColor =
        effectiveEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: fillColor,
        shape: isConsole ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: isConsole ? BorderRadius.circular(2) : null,
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: SizedBox(
        width: 19,
        height: 19,
        child: Center(
          child: Icon(
            Icons.volume_up_rounded,
            size: 11.5,
            color: iconColor,
          ),
        ),
      ),
    );
  }
}

class _AddBubbleHeadButton extends StatelessWidget {
  final bool isEInk;
  final VoidCallback onTap;

  const _AddBubbleHeadButton({
    required this.isEInk,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final bool effectiveEInk = isEInk || ambiance.isEInk;
    final bool isConsole = ambiance.appTheme == AppTheme.console;
    final Color fillColor = effectiveEInk
        ? EInkTokens.paperSurface
        : ambiance.surface.primarySurface.withValues(alpha: 0.96);
    final Color borderColor = effectiveEInk
        ? EInkTokens.carbonInk
        : (isConsole
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);
    final Color iconColor =
        effectiveEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;

    final ShapeBorder buttonShape = isConsole
        ? RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(4),
            side: BorderSide(color: borderColor, width: 1.5),
          )
        : CircleBorder(
            side: BorderSide(color: borderColor, width: 1.5),
          );

    return Semantics(
      button: true,
      label: 'Add book to bubbles',
      child: Tooltip(
        message: 'Add book to bubbles',
        child: SizedBox(
          width: BubbleHeadStrip.slotWidth,
          height: BubbleHeadStrip.stripHeight,
          child: Center(
            child: Material(
              color: fillColor,
              shape: buttonShape,
              elevation: (effectiveEInk || isConsole) ? 0 : 2,
              child: InkWell(
                customBorder: buttonShape,
                onTap: () {
                  HapticFeedback.lightImpact();
                  onTap();
                },
                child: SizedBox(
                  width: BubbleHeadStrip.headDiameter,
                  height: BubbleHeadStrip.headDiameter,
                  child: Center(
                    child: Icon(
                      Icons.add_rounded,
                      size: 26,
                      color: iconColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
