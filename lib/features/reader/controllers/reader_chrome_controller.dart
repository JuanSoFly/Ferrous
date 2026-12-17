import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Controller for reader chrome visibility and lock mode.
class ReaderChromeController extends ChangeNotifier {
  static final Set<ReaderChromeController> _nonFullScreenInstances =
      <ReaderChromeController>{};

  /// Tracks whether any non-fullscreen (bubble/split) reader currently has
  /// visible unlocked chrome. Used by `BubbleCanvasRoot` to blend its subtle
  /// 14dp top edge and dismiss reader chrome before collapsing on Back.
  static final ValueNotifier<bool> anyNonFullScreenChromeVisible =
      ValueNotifier<bool>(false);

  static void _syncNonFullScreenChromeVisibility() {
    final visible = _nonFullScreenInstances.any(
      (controller) => controller._showChrome && !controller._isLocked,
    );
    if (anyNonFullScreenChromeVisible.value != visible) {
      anyNonFullScreenChromeVisible.value = visible;
    }
  }

  /// Dismisses visible chrome on any active non-fullscreen (bubble/split)
  /// reader. Returns `true` if chrome was visible and dismissed.
  static bool dismissVisibleNonFullScreenChrome() {
    bool dismissedAny = false;
    for (final controller in List<ReaderChromeController>.from(
      _nonFullScreenInstances,
    )) {
      if (controller._showChrome && !controller._isLocked) {
        controller.setShowChrome(false);
        dismissedAny = true;
      }
    }
    return dismissedAny;
  }

  bool _showChrome = false;
  bool _isLocked = false;
  bool _manageSystemUi;

  ReaderChromeController({bool manageSystemUi = true})
      : _manageSystemUi = manageSystemUi {
    if (!_manageSystemUi) {
      _nonFullScreenInstances.add(this);
      _syncNonFullScreenChromeVisibility();
    }
  }

  bool get showChrome => _showChrome;
  bool get isLocked => _isLocked;
  bool get manageSystemUi => _manageSystemUi;

  set manageSystemUi(bool value) {
    if (_manageSystemUi == value) return;
    _manageSystemUi = value;
    if (_manageSystemUi) {
      _nonFullScreenInstances.remove(this);
    } else {
      _nonFullScreenInstances.add(this);
    }
    _syncNonFullScreenChromeVisibility();
  }

  /// Toggle chrome visibility.
  void toggleChrome() {
    if (_isLocked) return;
    _showChrome = !_showChrome;
    _updateSystemUiMode();
    if (!_manageSystemUi) {
      _syncNonFullScreenChromeVisibility();
    }
    notifyListeners();
  }

  /// Set chrome visibility explicitly.
  void setShowChrome(bool value) {
    if (_showChrome == value) return;
    _showChrome = value;
    _updateSystemUiMode();
    if (!_manageSystemUi) {
      _syncNonFullScreenChromeVisibility();
    }
    notifyListeners();
  }

  /// Toggle lock mode.
  bool toggleLockMode() {
    _isLocked = !_isLocked;
    if (_isLocked) {
      _showChrome = false;
    } else {
      _showChrome = true;
    }
    _updateSystemUiMode();
    if (!_manageSystemUi) {
      _syncNonFullScreenChromeVisibility();
    }
    notifyListeners();
    return _isLocked;
  }

  /// Update system UI mode based on chrome/lock state.
  void _updateSystemUiMode() {
    if (!_manageSystemUi) return;
    if (_showChrome && !_isLocked) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  /// Force system UI to immersive mode (used when entering reader).
  void enterImmersiveMode() {
    if (!_manageSystemUi) return;
    _updateSystemUiMode();
  }

  /// Restore system UI to normal (used when exiting reader).
  void exitToNormalMode() {
    if (!_manageSystemUi) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// Check if a local position is within the center tap zone of [viewportSize].
  bool isCenterTapLocal(Offset localPosition, Size viewportSize) {
    if (viewportSize.isEmpty) return false;
    final centerWidth = viewportSize.width * 0.45;
    final centerHeight = viewportSize.height * 0.35;
    final left = (viewportSize.width - centerWidth) / 2;
    final top = (viewportSize.height - centerHeight) / 2;
    final rect = Rect.fromLTWH(left, top, centerWidth, centerHeight);
    return rect.contains(localPosition);
  }

  /// Check if a global position is within the center tap zone.
  bool isCenterTap(Offset globalPosition, Size screenSize) {
    return isCenterTapLocal(globalPosition, screenSize);
  }

  /// Reset to default state.
  void reset() {
    _showChrome = false;
    _isLocked = false;
    if (!_manageSystemUi) {
      _syncNonFullScreenChromeVisibility();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_nonFullScreenInstances.remove(this)) {
      _syncNonFullScreenChromeVisibility();
    }
    super.dispose();
  }
}
