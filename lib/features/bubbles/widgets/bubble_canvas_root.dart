import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:ferrous/core/constants/book_textures.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/book.dart';
import 'package:ferrous/core/services/reader_memory_governor.dart';
import 'package:ferrous/core/theme/ambiance_texture_cache.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/repositories/reader_theme_repository.dart';
import 'package:ferrous/data/services/tts_coordinator.dart';
import 'package:ferrous/features/bubbles/controllers/bubble_session_controller.dart';
import 'package:ferrous/features/bubbles/models/bubble_book_slot.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_book_avatar.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_dismiss_target.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_head_strip.dart';
import 'package:ferrous/features/bubbles/widgets/bubble_quick_picker_sheet.dart';
import 'package:ferrous/features/reader/controllers/reader_chrome_controller.dart';
import 'package:ferrous/features/reader/models/reader_host_context.dart';
import 'package:ferrous/features/reader/reader_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';

/// Immutable frame snapshot for the floating dragged bubble head overlay.
/// Driven via [ValueNotifier] + `AnimatedBuilder(child:)` so 60/120fps drag
/// motion never calls `setState` on `BubbleCanvasRoot` or re-rasters the card.
@immutable
class _BubbleDragOverlayState {
  final BubbleBookSlot slot;
  final Offset centerLocal;
  final double scale;
  final bool isSnapped;
  final bool isReturning;

  const _BubbleDragOverlayState({
    required this.slot,
    required this.centerLocal,
    required this.scale,
    required this.isSnapped,
    required this.isReturning,
  });
}

/// Expanded Messenger-style Floating Reading Bubbles surface hosted inside
/// translucent `BubbleCanvasActivity`.
///
/// Architectural guarantees:
/// - Flat semi-transparent `ColoredBox(0x7A000000)` scrim (ZERO `BackdropFilter`
///   blur) and `HalftoneScrimPainter` in E-Ink mode.
/// - Top [BubbleHeadStrip] under `SafeArea` with sliding `14x7dp` pointer caret
///   anchored to the active head (auto-hides momentarily if soft keyboard
///   reduces visible height below `280dp`).
/// - Rounded reading card (`6dp` side inset, `20dp` top / `16dp` bottom radius,
///   or sharp `2dp` + `1.5px` `#1A1A18` E-Ink border) with a subtle `14dp`
///   paper-blended top edge and zero double chrome.
/// - Single active [ReaderScreen] hydrated via `KeyedSubtree(ValueKey(bookId))`
///   inside `ClipRRect -> RepaintBoundary -> nested MediaQuery ->
///   nested ScaffoldMessenger -> nested Navigator -> ReaderHostContext(bubble)`.
/// - `PopScope` back priority: nested modals -> reader chrome -> collapse.
/// - Individual head drag-to-X scales the cached card layer to `0.94x` / `0.65`
///   opacity via `FadeTransition` + `ScaleTransition` without re-rastering.
class BubbleCanvasRoot extends StatefulWidget {
  static const double cardHorizontalInset = 6.0;
  static const double cardBottomInset = 8.0;
  static const double topEdgeHeight = 14.0;
  static const double caretWidth = 14.0;
  static const double caretHeight = 7.0;
  static const double keyboardHideStripThreshold = 280.0;

  const BubbleCanvasRoot({super.key});

  @override
  State<BubbleCanvasRoot> createState() => _BubbleCanvasRootState();
}

class _BubbleCanvasRootState extends State<BubbleCanvasRoot>
    with TickerProviderStateMixin {
  final GlobalKey _rootStackKey = GlobalKey();
  final GlobalKey<NavigatorState> _cardNavigatorKey =
      GlobalKey<NavigatorState>();
  final GlobalKey _cardBodyKey = GlobalKey();

  /// Tracks the active head's X center inside [BubbleHeadStrip] without
  /// rebuilding the reading card on horizontal scroll.
  final ValueNotifier<double?> _activeHeadCenterXNotifier =
      ValueNotifier<double?>(null);

  /// Updates ONLY on drag start/end so [BubbleHeadStrip] and the prebuilt
  /// dragged avatar rebuild only twice per drag gesture.
  final ValueNotifier<String?> _draggingBookIdNotifier =
      ValueNotifier<String?>(null);

  /// Updates at pointer frequency (60/120Hz) to move the dragged head via
  /// `Transform.translate` and toggle magnetic snap on [BubbleDismissTarget].
  final ValueNotifier<_BubbleDragOverlayState?> _dragOverlayNotifier =
      ValueNotifier<_BubbleDragOverlayState?>(null);

  late final AnimationController _cardDragAnimController;
  late CurvedAnimation _cardCurve;
  late final Animation<double> _cardScaleAnim;
  late final Animation<double> _cardOpacityAnim;

  late final AnimationController _returnAnimController;
  Curve _returnCurve = Curves.easeOutCubic;
  bool _cachedDisableMotion = false;
  BubbleBookSlot? _draggingSlot;
  Offset _dragOriginCenterLocal = Offset.zero;
  Offset _dragStartPointerLocal = Offset.zero;
  Offset _returnStartCenterLocal = Offset.zero;
  bool _isSnappedToDismiss = false;
  bool _isPickerOpening = false;

  Timer? _orientationDebounceTimer;
  Size? _settledCardSize;

  @override
  void initState() {
    super.initState();
    _cardDragAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _cardCurve = CurvedAnimation(
      parent: _cardDragAnimController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeOutCubic,
    );
    _cardScaleAnim = Tween<double>(begin: 1.0, end: 0.94).animate(_cardCurve);
    _cardOpacityAnim = Tween<double>(begin: 1.0, end: 0.65).animate(_cardCurve);

    _returnAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _returnAnimController.addListener(_onReturnAnimationTick);
    _returnAnimController.addStatusListener(_onReturnAnimationStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppTheme? currentTheme;
    try {
      currentTheme = Provider.of<AppTheme?>(context, listen: true);
    } catch (_) {}
    final ctxAmbiance = context.ambiance;
    final ambiance =
        (currentTheme != null && ctxAmbiance.appTheme != currentTheme)
            ? AppAmbianceTheme.forTheme(currentTheme)
            : ctxAmbiance;
    final disableMotion = ambiance.motion.shouldDisableMotion(context);
    _cachedDisableMotion = disableMotion;
    _cardDragAnimController.duration =
        disableMotion ? Duration.zero : ambiance.motion.microDuration;
    _cardDragAnimController.reverseDuration =
        disableMotion ? Duration.zero : ambiance.motion.exitDuration;
    _cardCurve.curve = ambiance.motion.enterCurve;
    _cardCurve.reverseCurve = ambiance.motion.exitCurve;
    _returnAnimController.duration =
        disableMotion ? Duration.zero : ambiance.motion.enterDuration;
    _returnCurve = ambiance.motion.enterCurve;
  }

  @override
  void dispose() {
    _orientationDebounceTimer?.cancel();
    _returnAnimController.removeListener(_onReturnAnimationTick);
    _returnAnimController.removeStatusListener(_onReturnAnimationStatus);
    _returnAnimController.dispose();
    _cardCurve.dispose();
    _cardDragAnimController.dispose();
    _activeHeadCenterXNotifier.dispose();
    _draggingBookIdNotifier.dispose();
    _dragOverlayNotifier.dispose();
    super.dispose();
  }

  AppAmbianceTheme _resolveAmbiance(BuildContext context, {bool listen = true}) {
    AppTheme? currentTheme;
    try {
      currentTheme = listen
          ? context.watch<AppTheme?>()
          : context.read<AppTheme?>();
    } catch (_) {}
    final ctxAmbiance = context.ambiance;
    if (currentTheme != null && ctxAmbiance.appTheme != currentTheme) {
      return AppAmbianceTheme.forTheme(currentTheme);
    }
    return ctxAmbiance;
  }

  bool get _shouldDisableMotion => _cachedDisableMotion;

  Size _rootCanvasSize() {
    final box = _rootStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      return box.size;
    }
    return MediaQuery.sizeOf(context);
  }

  Offset _globalToRootLocal(Offset globalPosition) {
    final box = _rootStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      return box.globalToLocal(globalPosition);
    }
    return globalPosition;
  }

  void _popNestedModals() {
    final nav = _cardNavigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.popUntil((route) => route.isFirst);
    }
  }

  Future<void> _handleSystemBack() async {
    if (!mounted) return;

    // Cancel any active head drag before processing back navigation.
    if (_draggingSlot != null || _dragOverlayNotifier.value != null) {
      _clearDragStateImmediately();
      return;
    }

    // 1. Nested modals inside the reading card (settings, TOC, picker, dialogs)
    final nestedNav = _cardNavigatorKey.currentState;
    if (nestedNav != null && nestedNav.canPop()) {
      await nestedNav.maybePop();
      return;
    }

    // 2. Reader top/bottom chrome inside the active bubble reader
    if (ReaderChromeController.dismissVisibleNonFullScreenChrome()) {
      return;
    }

    // 3. Collapse expanded canvas back into the native 58dp floating head
    await context.read<BubbleSessionController>().collapseToHead();
  }

  void _handleBackdropTap() {
    if (_draggingSlot != null) return;
    unawaited(context.read<BubbleSessionController>().collapseToHead());
  }

  void _handleCollapseRequested() {
    if (_draggingSlot != null) return;
    _popNestedModals();
    unawaited(context.read<BubbleSessionController>().collapseToHead());
  }

  void _handleSelectBook(String bookId) {
    if (_draggingSlot != null) return;
    _popNestedModals();
    unawaited(context.read<BubbleSessionController>().selectBook(bookId));
  }

  Future<void> _handleAddBookRequested() async {
    if (_draggingSlot != null || _isPickerOpening) return;
    final innerContext = _cardBodyKey.currentContext;
    if (innerContext == null || !innerContext.mounted) return;

    _popNestedModals();
    _isPickerOpening = true;
    try {
      await BubbleQuickPickerSheet.show(innerContext);
    } finally {
      _isPickerOpening = false;
    }
  }

  // --- Individual head drag-to-X dismiss handling ---

  void _handleHeadDragStart(
    BubbleBookSlot slot,
    Offset headCenterGlobal,
    Offset pointerGlobal,
  ) {
    _returnAnimController.stop();

    // Cancel queued PDF/CBZ background prefetches during drag for smooth FPS.
    try {
      context.read<ReaderMemoryGovernor>().cancelActivePrefetches();
    } catch (_) {}

    _draggingSlot = slot;
    _dragOriginCenterLocal = _globalToRootLocal(headCenterGlobal);
    _dragStartPointerLocal = _globalToRootLocal(pointerGlobal);
    _isSnappedToDismiss = false;

    _draggingBookIdNotifier.value = slot.bookId;
    _dragOverlayNotifier.value = _BubbleDragOverlayState(
      slot: slot,
      centerLocal: _dragOriginCenterLocal,
      scale: 1.04,
      isSnapped: false,
      isReturning: false,
    );

    if (_shouldDisableMotion) {
      _cardDragAnimController.value = 1.0;
    } else {
      _cardDragAnimController.forward();
    }
  }

  void _handleHeadDragUpdate(Offset pointerGlobal) {
    final slot = _draggingSlot;
    if (slot == null) return;

    final pointerLocal = _globalToRootLocal(pointerGlobal);
    final rawCenter =
        _dragOriginCenterLocal + (pointerLocal - _dragStartPointerLocal);

    final canvasSize = _rootCanvasSize();
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final dismissCenter = BubbleDismissTarget.targetCenterForCanvas(
      canvasSize,
      bottomSafeInset: bottomSafe,
    );

    final distance = (rawCenter - dismissCenter).distance;
    final snapThreshold = _isSnappedToDismiss
        ? BubbleDismissTarget.magneticRadius + 14.0
        : BubbleDismissTarget.magneticRadius;
    final snapped = distance <= snapThreshold;
    _isSnappedToDismiss = snapped;

    final Offset displayCenter = snapped
        ? Offset.lerp(rawCenter, dismissCenter, 0.72)!
        : rawCenter;

    _dragOverlayNotifier.value = _BubbleDragOverlayState(
      slot: slot,
      centerLocal: displayCenter,
      scale: snapped ? 0.90 : 1.04,
      isSnapped: snapped,
      isReturning: false,
    );
  }

  void _handleHeadDragEnd({required bool cancelled}) {
    final slot = _draggingSlot;
    if (slot == null) return;

    final shouldDismiss = !cancelled && _isSnappedToDismiss;
    final lastCenter =
        _dragOverlayNotifier.value?.centerLocal ?? _dragOriginCenterLocal;
    final disableMotion = _shouldDisableMotion;

    if (shouldDismiss) {
      HapticFeedback.heavyImpact();
      final removedBookId = slot.bookId;
      _clearDragStateImmediately();
      final session = context.read<BubbleSessionController>();
      if (session.activeBookId == removedBookId || session.slotCount <= 1) {
        _popNestedModals();
      }
      // removeBook evicts resources, activates the adjacent head if >= 1
      // remain, or flushes Hive + stops TTS + calls closeAllBubblesAndExit when
      // the last head is removed.
      unawaited(session.removeBook(removedBookId));
      return;
    }

    if (disableMotion) {
      _clearDragStateImmediately();
      return;
    }

    // Spring/ease smoothly back into the top strip.
    _returnStartCenterLocal = lastCenter;
    _isSnappedToDismiss = false;
    _cardDragAnimController.reverse();
    _returnAnimController.forward(from: 0.0);
  }

  void _onReturnAnimationTick() {
    final slot = _draggingSlot;
    if (slot == null) return;
    final t = _returnCurve.transform(_returnAnimController.value);
    final currentCenter =
        Offset.lerp(_returnStartCenterLocal, _dragOriginCenterLocal, t)!;
    _dragOverlayNotifier.value = _BubbleDragOverlayState(
      slot: slot,
      centerLocal: currentCenter,
      scale: 1.04 - (0.04 * t),
      isSnapped: false,
      isReturning: true,
    );
  }

  void _onReturnAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _clearDragStateImmediately();
    }
  }

  void _clearDragStateImmediately() {
    _returnAnimController.stop();
    _draggingSlot = null;
    _isSnappedToDismiss = false;
    _dragOverlayNotifier.value = null;
    _draggingBookIdNotifier.value = null;
    if (_shouldDisableMotion) {
      _cardDragAnimController.value = 0.0;
    } else if (_cardDragAnimController.value > 0.0) {
      _cardDragAnimController.reverse();
    }
  }

  Size _resolveDebouncedCardSize(Size rawSize) {
    final prev = _settledCardSize;
    if (prev == null) {
      _settledCardSize = rawSize;
      return rawSize;
    }
    if ((prev.width - rawSize.width).abs() < 0.5 &&
        (prev.height - rawSize.height).abs() < 0.5) {
      return prev;
    }

    // Debounce orientation swaps by 150ms to prevent redundant re-pagination
    // mid-rotation, while keeping non-rotation minor adjustments responsive.
    final isOrientationFlip =
        (prev.width - rawSize.width).abs() > 40.0 &&
        (prev.height - rawSize.height).abs() > 40.0;
    if (!isOrientationFlip) {
      _orientationDebounceTimer?.cancel();
      _settledCardSize = rawSize;
      return rawSize;
    }

    _orientationDebounceTimer?.cancel();
    _orientationDebounceTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() {
        _settledCardSize = rawSize;
      });
    });
    return prev;
  }

  Color _resolveTopEdgeColor({
    required ThemeData theme,
    required Book? activeBook,
    required String paperTexture,
    required bool isEInk,
    required bool readerChromeVisible,
  }) {
    if (isEInk) {
      return EInkTokens.paperSurface;
    }
    if (readerChromeVisible) {
      return theme.colorScheme.surface.withValues(alpha: 0.94);
    }
    final format = activeBook?.format.toLowerCase().trim() ?? '';
    final isTextBook = format == 'epub' ||
        format == 'mobi' ||
        format == 'azw' ||
        format == 'azw3' ||
        format == 'txt' ||
        format == 'docx';
    if (isTextBook) {
      return paperTexture == BookTextures.none
          ? theme.scaffoldBackgroundColor
          : BookTextures.getById(paperTexture).baseColor;
    }
    return theme.scaffoldBackgroundColor;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = _resolveAmbiance(context);
    final isEInk = ambiance.isEInk;
    final isConsole = ambiance.appTheme == AppTheme.console;
    final media = MediaQuery.of(context);

    final slots = context.select<BubbleSessionController, List<BubbleBookSlot>>(
      (s) => s.slots,
    );
    final activeBookId = context.select<BubbleSessionController, String?>(
      (s) => s.activeBookId,
    );
    final activeBook = context.select<BubbleSessionController, Book?>(
      (s) => s.activeBook,
    );
    final ttsOwnerBookId = context.select<TtsCoordinator, String?>(
      (t) => t.isActive ? t.ownerBookId : null,
    );
    final paperTexture = context.select<ReaderThemeRepository, String>(
      (r) => r.config.paperTexture,
    );

    // Auto-hide the top head strip momentarily when the soft keyboard shrinks
    // visible height below 280dp so dialogs/search inputs stay usable.
    final double visibleHeightAboveKeyboard = media.size.height -
        media.padding.top -
        media.padding.bottom -
        media.viewInsets.bottom;
    final bool hideStripForKeyboard =
        media.viewInsets.bottom > 0 &&
        visibleHeightAboveKeyboard < BubbleCanvasRoot.keyboardHideStripThreshold;

    final BorderRadius cardRadius = BorderRadius.vertical(
      top: Radius.circular(ambiance.radius.sheet),
      bottom: Radius.circular(ambiance.radius.card),
    );
    final Color cardBorderColor = isEInk
        ? EInkTokens.carbonInk
        : (isConsole
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);
    final double cardBorderWidth = isEInk
        ? 1.5
        : ambiance.surface.structuralBorderWidth;

    // Nested MediaQuery viewInsets relative to the reading card's bottom edge.
    final double cardKeyboardInset = (media.viewInsets.bottom -
            (media.padding.bottom + BubbleCanvasRoot.cardBottomInset))
        .clamp(0.0, double.infinity);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_handleSystemBack());
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          key: _rootStackKey,
          fit: StackFit.expand,
          children: <Widget>[
            // 1. Procedural GPU-tiled theme scrim (ZERO BackdropFilter blur)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _handleBackdropTap,
                child: AmbianceScrimOverlay(
                  pattern: ambiance.scrim.pattern,
                  baseColor: ambiance.scrim.baseColor,
                  baseOpacity: ambiance.scrim.opacity,
                  patternColor: ambiance.scrim.patternColor,
                  patternOpacity: ambiance.scrim.patternOpacity,
                ),
              ),
            ),

            // 2. Main vertical layout under SafeArea: head strip -> caret -> reading card
            SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (!hideStripForKeyboard)
                    ValueListenableBuilder<String?>(
                      valueListenable: _draggingBookIdNotifier,
                      builder: (context, draggingBookId, _) {
                        return BubbleHeadStrip(
                          slots: slots,
                          activeBookId: activeBookId,
                          ttsOwnerBookId: ttsOwnerBookId,
                          isEInk: isEInk,
                          draggingBookId: draggingBookId,
                          activeHeadCenterXNotifier: _activeHeadCenterXNotifier,
                          onCollapseRequested: _handleCollapseRequested,
                          onSelectBook: _handleSelectBook,
                          onAddBookRequested: _handleAddBookRequested,
                          onHeadDragStart: _handleHeadDragStart,
                          onHeadDragUpdate: _handleHeadDragUpdate,
                          onHeadDragEnd: _handleHeadDragEnd,
                        );
                      },
                    )
                  else
                    const SizedBox(height: 6),

                  // Sliding 14x7dp pointer caret + rounded reading card scaled/dimmed
                  // together as a single compositor unit during head drag.
                  Expanded(
                    child: ValueListenableBuilder<String?>(
                      valueListenable: _draggingBookIdNotifier,
                      builder: (context, draggingBookId, child) {
                        return IgnorePointer(
                          ignoring: draggingBookId != null,
                          child: child,
                        );
                      },
                      child: FadeTransition(
                        opacity: _cardOpacityAnim,
                        child: ScaleTransition(
                          scale: _cardScaleAnim,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (!hideStripForKeyboard)
                                ValueListenableBuilder<bool>(
                                  valueListenable: ReaderChromeController
                                      .anyNonFullScreenChromeVisible,
                                  builder: (context, chromeVisible, _) {
                                    final topEdgeColor = _resolveTopEdgeColor(
                                      theme: theme,
                                      activeBook: activeBook,
                                      paperTexture: paperTexture,
                                      isEInk: isEInk,
                                      readerChromeVisible: chromeVisible,
                                    );
                                    return _BubblePointerCaretBand(
                                      activeBookId: activeBookId,
                                      activeHeadCenterXNotifier:
                                          _activeHeadCenterXNotifier,
                                      fillColor: topEdgeColor,
                                      isEInk: isEInk,
                                    );
                                  },
                                ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    BubbleCanvasRoot.cardHorizontalInset,
                                    0,
                                    BubbleCanvasRoot.cardHorizontalInset,
                                    BubbleCanvasRoot.cardBottomInset,
                                  ),
                                  child: LayoutBuilder(
                                    builder: (context, constraints) {
                                      final rawSize = Size(
                                        constraints.maxWidth,
                                        constraints.maxHeight,
                                      );
                                      final cardSize =
                                          _resolveDebouncedCardSize(rawSize);
                                      final double readerHeight =
                                          (cardSize.height -
                                                  BubbleCanvasRoot.topEdgeHeight)
                                              .clamp(50.0, cardSize.height);
                                      final readerSize = Size(
                                        cardSize.width,
                                        readerHeight,
                                      );

                                      final Widget clippedCard = ClipRRect(
                                        borderRadius: cardRadius,
                                        child: RepaintBoundary(
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: <Widget>[
                                              Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: <Widget>[
                                                  // Subtle 14dp paper-blended top edge (zero double chrome)
                                                  ValueListenableBuilder<bool>(
                                                    valueListenable:
                                                        ReaderChromeController
                                                            .anyNonFullScreenChromeVisible,
                                                    builder: (
                                                      context,
                                                      chromeVisible,
                                                      _,
                                                    ) {
                                                      final topEdgeColor =
                                                          _resolveTopEdgeColor(
                                                        theme: theme,
                                                        activeBook: activeBook,
                                                        paperTexture:
                                                            paperTexture,
                                                        isEInk: isEInk,
                                                        readerChromeVisible:
                                                            chromeVisible,
                                                      );
                                                      return _BubbleCardTopEdge(
                                                        backgroundColor:
                                                            topEdgeColor,
                                                        isEInk: isEInk,
                                                        onCollapse:
                                                            _handleCollapseRequested,
                                                      );
                                                    },
                                                  ),

                                                  // Nested containment tree hosting ONE active ReaderScreen
                                                  Expanded(
                                                    child: MediaQuery(
                                                      data: media.copyWith(
                                                        size: readerSize,
                                                        padding: media.padding
                                                            .copyWith(
                                                          top: 0,
                                                          bottom: 0,
                                                        ),
                                                        viewPadding: media
                                                            .viewPadding
                                                            .copyWith(
                                                          top: 0,
                                                          bottom: 0,
                                                        ),
                                                        viewInsets: media
                                                            .viewInsets
                                                            .copyWith(
                                                          bottom:
                                                              cardKeyboardInset,
                                                        ),
                                                      ),
                                                      child: ScaffoldMessenger(
                                                        child: Navigator(
                                                          key:
                                                              _cardNavigatorKey,
                                                          onGenerateRoute: (_) =>
                                                              MaterialPageRoute<
                                                                  void>(
                                                            builder: (_) =>
                                                                _BubbleCardReaderBody(
                                                              key: _cardBodyKey,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),

                                              // E-Ink Carta paper grain aligned strictly inside the card
                                              if (isEInk)
                                                const IgnorePointer(
                                                  child: RepaintBoundary(
                                                    child:
                                                        EInkPaperNoiseOverlay(),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );

                                      final bool paintCornerDecorator =
                                          ambiance.surface.cornerDecorator ==
                                                  AmbianceCornerDecorator
                                                      .terminalBrackets ||
                                              ambiance.surface.cornerDecorator ==
                                                  AmbianceCornerDecorator
                                                      .topFrostEdge;

                                      return DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: cardRadius,
                                          boxShadow: ambiance.shadows.dialogShadow,
                                        ),
                                        child: DecoratedBox(
                                          position:
                                              DecorationPosition.foreground,
                                          decoration: BoxDecoration(
                                            borderRadius: cardRadius,
                                            border: Border.all(
                                              color: cardBorderColor,
                                              width: cardBorderWidth,
                                            ),
                                          ),
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              clippedCard,
                                              if (paintCornerDecorator)
                                                IgnorePointer(
                                                  child: CustomPaint(
                                                    painter:
                                                        AmbianceCornerDecoratorPainter(
                                                      decorator: ambiance
                                                          .surface
                                                          .cornerDecorator,
                                                      accentColor: ambiance
                                                          .surface
                                                          .activeBorderColor,
                                                      secondaryColor: ambiance
                                                              .surface
                                                              .topSpecularHighlightColor ??
                                                          ambiance
                                                              .surface
                                                              .borderColor,
                                                      radius:
                                                          ambiance.radius.sheet,
                                                      bracketLength: 12.0,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // 4. Bottom magnetic circular X dismiss target (visible only while dragging)
            Positioned(
              left: 0,
              right: 0,
              bottom: media.padding.bottom + BubbleDismissTarget.bottomMargin,
              child: Center(
                child: ValueListenableBuilder<_BubbleDragOverlayState?>(
                  valueListenable: _dragOverlayNotifier,
                  builder: (context, dragState, _) {
                    final visible =
                        dragState != null && !dragState.isReturning;
                    return BubbleDismissTarget(
                      visible: visible,
                      isSnapped: dragState?.isSnapped ?? false,
                      isEInk: isEInk,
                    );
                  },
                ),
              ),
            ),

            // 5. Floating dragged bubble head via Transform.translate + AnimatedBuilder(child:)
            ValueListenableBuilder<String?>(
              valueListenable: _draggingBookIdNotifier,
              builder: (context, draggingBookId, _) {
                final slot = _draggingSlot;
                if (draggingBookId == null || slot == null) {
                  return const SizedBox.shrink();
                }

                final isTtsOwner = slot.bookId == ttsOwnerBookId;
                final isActive = slot.bookId == activeBookId;
                final isConsole = ambiance.appTheme == AppTheme.console;
                final Color ringColor = isEInk
                    ? EInkTokens.carbonInk
                    : (isActive
                        ? theme.colorScheme.primary
                        : ambiance.surface.borderColor.withValues(alpha: 0.85));

                final Widget prebuiltDraggedHead = _DraggedBubbleHeadVisual(
                  slot: slot,
                  ringColor: ringColor,
                  isTtsOwner: isTtsOwner,
                  isEInk: isEInk,
                  isConsole: isConsole,
                );

                const double halfSize = BubbleHeadStrip.headDiameter / 2.0;

                return Positioned.fill(
                  child: IgnorePointer(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: AnimatedBuilder(
                        animation: _dragOverlayNotifier,
                        child: prebuiltDraggedHead,
                        builder: (_, child) {
                          final drag = _dragOverlayNotifier.value;
                          if (drag == null) return const SizedBox.shrink();
                          return Transform.translate(
                            offset: Offset(
                              drag.centerLocal.dx - halfSize,
                              drag.centerLocal.dy - halfSize,
                            ),
                            child: Transform.scale(
                              scale: drag.scale,
                              child: child,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Hosts the single active [ReaderScreen] inside the reading card's nested
/// [Navigator] wrapped with [ReaderHostContext] in `ReaderDisplayMode.bubble`.
///
/// Never mounts multiple live readers in an `IndexedStack`; switching books
/// swaps [KeyedSubtree] by `ValueKey<String>(activeBook.id)` so the outgoing
/// reader disposes cleanly and releases GPU/PDFium/CBZ caches.
class _BubbleCardReaderBody extends StatefulWidget {
  const _BubbleCardReaderBody({super.key});

  @override
  State<_BubbleCardReaderBody> createState() => _BubbleCardReaderBodyState();
}

class _BubbleCardReaderBodyState extends State<_BubbleCardReaderBody> {
  void _handleCollapseToBubble() {
    if (!mounted) return;
    unawaited(context.read<BubbleSessionController>().collapseToHead());
  }

  void _handlePromoteToFullApp() {
    if (!mounted) return;
    final session = context.read<BubbleSessionController>();
    final activeBook = session.activeBook;
    if (activeBook != null) {
      unawaited(session.promoteToFullApp(activeBook.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<BubbleSessionController>();
    final activeBook = session.activeBook;

    return ReaderHostContext(
      data: ReaderHostData.bubble(
        onCollapseToBubble: _handleCollapseToBubble,
        onPromoteToFullApp: activeBook == null ? null : _handlePromoteToFullApp,
      ),
      child: activeBook == null
          ? const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          : KeyedSubtree(
              key: ValueKey<String>(activeBook.id),
              child: ReaderScreen(book: activeBook),
            ),
    );
  }
}

/// Subtle `14dp` paper-blended top edge with a compact collapse grabber pill
/// (zero double chrome). Tapping or flicking down collapses to the head.
class _BubbleCardTopEdge extends StatelessWidget {
  final Color backgroundColor;
  final bool isEInk;
  final VoidCallback onCollapse;

  const _BubbleCardTopEdge({
    required this.backgroundColor,
    required this.isEInk,
    required this.onCollapse,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = ThemeData.estimateBrightnessForColor(backgroundColor);
    final Color pillColor = isEInk
        ? EInkTokens.hairlineInk
        : (brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.24)
            : Colors.black.withValues(alpha: 0.18));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.lightImpact();
        onCollapse();
      },
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0.0) > 120.0) {
          HapticFeedback.lightImpact();
          onCollapse();
        }
      },
      child: ColoredBox(
        color: backgroundColor,
        child: SizedBox(
          height: BubbleCanvasRoot.topEdgeHeight,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(isEInk ? 0.5 : 2.0),
              ),
              child: const SizedBox(width: 34, height: 3.5),
            ),
          ),
        ),
      ),
    );
  }
}

/// Horizontal `7dp` band between [BubbleHeadStrip] and the reading card that
/// draws the `14x7dp` pointer caret anchored to the active head's X center.
///
/// Slides smoothly (`180ms` easeOutCubic) when switching active books and
/// tracks 1:1 with zero lag when scrolling the strip (instant in E-Ink mode).
class _BubblePointerCaretBand extends StatefulWidget {
  final String? activeBookId;
  final ValueNotifier<double?> activeHeadCenterXNotifier;
  final Color fillColor;
  final bool isEInk;

  const _BubblePointerCaretBand({
    required this.activeBookId,
    required this.activeHeadCenterXNotifier,
    required this.fillColor,
    required this.isEInk,
  });

  @override
  State<_BubblePointerCaretBand> createState() =>
      _BubblePointerCaretBandState();
}

class _BubblePointerCaretBandState extends State<_BubblePointerCaretBand>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideController;
  double? _displayedX;
  double _slideFromX = 0.0;
  double _slideToX = 0.0;
  bool _pendingBookSwitchSlide = false;
  bool _disableMotion = false;

  @override
  void initState() {
    super.initState();
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _slideController.addListener(_onSlideTick);
    _displayedX = widget.activeHeadCenterXNotifier.value;
    widget.activeHeadCenterXNotifier.addListener(_onTargetXChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableMotion =
        widget.isEInk || MediaQuery.disableAnimationsOf(context);
  }

  @override
  void didUpdateWidget(covariant _BubblePointerCaretBand oldWidget) {
    super.didUpdateWidget(oldWidget);
    _disableMotion =
        widget.isEInk || MediaQuery.disableAnimationsOf(context);
    if (oldWidget.activeHeadCenterXNotifier !=
        widget.activeHeadCenterXNotifier) {
      oldWidget.activeHeadCenterXNotifier.removeListener(_onTargetXChanged);
      widget.activeHeadCenterXNotifier.addListener(_onTargetXChanged);
    }
    if (oldWidget.activeBookId != widget.activeBookId) {
      _pendingBookSwitchSlide = !_disableMotion && _displayedX != null;
    }
  }

  @override
  void dispose() {
    widget.activeHeadCenterXNotifier.removeListener(_onTargetXChanged);
    _slideController.removeListener(_onSlideTick);
    _slideController.dispose();
    super.dispose();
  }

  void _onTargetXChanged() {
    final target = widget.activeHeadCenterXNotifier.value;
    if (target == null) {
      _slideController.stop();
      _pendingBookSwitchSlide = false;
      if (_displayedX != null) {
        setState(() => _displayedX = null);
      }
      return;
    }

    if (_pendingBookSwitchSlide && _displayedX != null && !_disableMotion) {
      _pendingBookSwitchSlide = false;
      _slideFromX = _displayedX!;
      _slideToX = target;
      _slideController.forward(from: 0.0);
    } else {
      _pendingBookSwitchSlide = false;
      _slideController.stop();
      if (_displayedX != target) {
        setState(() => _displayedX = target);
      }
    }
  }

  void _onSlideTick() {
    final t = Curves.easeOutCubic.transform(_slideController.value);
    setState(() {
      _displayedX = _slideFromX + ((_slideToX - _slideFromX) * t);
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: BubbleCanvasRoot.caretHeight,
      child: CustomPaint(
        painter: _PointerCaretPainter(
          centerX: _displayedX,
          fillColor: widget.fillColor,
          isEInk: widget.isEInk,
        ),
      ),
    );
  }
}

/// Zero-allocation painter for the `14x7dp` pointer caret above the card.
class _PointerCaretPainter extends CustomPainter {
  static final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5
    ..strokeJoin = StrokeJoin.miter
    ..color = EInkTokens.carbonInk;
  static final Path _caretPath = Path();
  static final Path _strokePath = Path();

  final double? centerX;
  final Color fillColor;
  final bool isEInk;

  const _PointerCaretPainter({
    required this.centerX,
    required this.fillColor,
    required this.isEInk,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rawX = centerX;
    if (rawX == null || size.width <= 0) return;

    // Hide caret if the active head has scrolled completely past the card edge.
    const double sideInset = BubbleCanvasRoot.cardHorizontalInset;
    if (rawX < sideInset || rawX > size.width - sideInset) return;

    final double minX = isEInk ? (sideInset + 12.0) : (sideInset + 27.0);
    final double maxX = size.width - minX;
    if (maxX < minX) return;

    final double cx = rawX.clamp(minX, maxX);
    const double halfW = BubbleCanvasRoot.caretWidth / 2.0; // 7dp
    final double bottomY = size.height + (isEInk ? 1.5 : 1.0);
    const double topY = 0.0;

    _caretPath.reset();
    _caretPath.moveTo(cx - halfW, bottomY);
    if (isEInk) {
      _caretPath.lineTo(cx, topY);
      _caretPath.lineTo(cx + halfW, bottomY);
    } else {
      _caretPath.lineTo(cx - 1.2, topY + 1.1);
      _caretPath.quadraticBezierTo(cx, topY - 0.3, cx + 1.2, topY + 1.1);
      _caretPath.lineTo(cx + halfW, bottomY);
    }
    _caretPath.close();

    _fillPaint.color = fillColor;
    canvas.drawPath(_caretPath, _fillPaint);

    if (isEInk) {
      _strokePath.reset();
      _strokePath.moveTo(cx - halfW, size.height + 0.75);
      _strokePath.lineTo(cx, topY + 0.75);
      _strokePath.lineTo(cx + halfW, size.height + 0.75);
      canvas.drawPath(_strokePath, _strokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _PointerCaretPainter oldDelegate) {
    return oldDelegate.centerX != centerX ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.isEInk != isEInk;
  }
}

class _DraggedBubbleHeadVisual extends StatelessWidget {
  final BubbleBookSlot slot;
  final Color ringColor;
  final bool isTtsOwner;
  final bool isEInk;
  final bool isConsole;

  const _DraggedBubbleHeadVisual({
    required this.slot,
    required this.ringColor,
    required this.isTtsOwner,
    required this.isEInk,
    this.isConsole = false,
  });

  @override
  Widget build(BuildContext context) {
    const double ringWidth = 2.5;
    return SizedBox(
      width: BubbleHeadStrip.headDiameter,
      height: BubbleHeadStrip.headDiameter,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(
              shape: isConsole ? BoxShape.rectangle : BoxShape.circle,
              borderRadius: isConsole ? BorderRadius.circular(4) : null,
              border: Border.all(color: ringColor, width: ringWidth),
              boxShadow: (isEInk || isConsole)
                  ? null
                  : const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x70000000),
                        blurRadius: 14,
                        offset: Offset(0, 6),
                      ),
                    ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(ringWidth),
              child: BubbleBookAvatar(
                title: slot.title,
                coverPath: slot.coverPath,
                size: BubbleHeadStrip.headDiameter - (ringWidth * 2),
                isEInkOverride: isEInk,
                borderRadius: isConsole ? BorderRadius.circular(2) : null,
              ),
            ),
          ),
          if (isTtsOwner)
            Positioned(
              right: -1,
              bottom: -1,
              child: BubbleStaticSpeakerBadge(isEInk: isEInk),
            ),
        ],
      ),
    );
  }
}
