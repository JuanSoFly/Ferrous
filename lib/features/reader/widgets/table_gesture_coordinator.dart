import 'package:flutter/widgets.dart';

/// Tracks whether the pointer currently down sits inside an overflowing Tier 3
/// scrollable table and which horizontal directions still have scroll extent.
///
/// Outside an overflowing table (or when the user drags past its left/right
/// edge), [shouldYieldHorizontalDrag] returns `false` so `RealisticPageTurn`
/// or `PageView` wins the gesture arena normally.
class TableGestureCoordinator {
  bool _hasActiveTable = false;
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  bool get hasActiveTable => _hasActiveTable;

  void registerActiveTable({
    required bool canScrollLeft,
    required bool canScrollRight,
  }) {
    _hasActiveTable = canScrollLeft || canScrollRight;
    _canScrollLeft = canScrollLeft;
    _canScrollRight = canScrollRight;
  }

  void updateScrollState({
    required bool canScrollLeft,
    required bool canScrollRight,
  }) {
    if (!_hasActiveTable) return;
    _canScrollLeft = canScrollLeft;
    _canScrollRight = canScrollRight;
    _hasActiveTable = canScrollLeft || canScrollRight;
  }

  void clearActiveTable() {
    _hasActiveTable = false;
    _canScrollLeft = false;
    _canScrollRight = false;
  }

  /// Returns `true` when a horizontal drag delta [dx] (pointer moving right > 0,
  /// left < 0) should be handled by the active table instead of turning the page.
  bool shouldYieldHorizontalDrag(double dx) {
    if (!_hasActiveTable) return false;
    if (dx < 0) return _canScrollRight;
    if (dx > 0) return _canScrollLeft;
    return _canScrollLeft || _canScrollRight;
  }
}

/// Provides a [TableGestureCoordinator] to descendant tables and page-turn widgets.
class TableGestureCoordinatorScope extends InheritedWidget {
  final TableGestureCoordinator coordinator;

  const TableGestureCoordinatorScope({
    super.key,
    required this.coordinator,
    required super.child,
  });

  static TableGestureCoordinator? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<TableGestureCoordinatorScope>()
        ?.coordinator;
  }

  @override
  bool updateShouldNotify(TableGestureCoordinatorScope oldWidget) =>
      oldWidget.coordinator != coordinator;
}
