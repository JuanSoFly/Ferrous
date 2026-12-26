import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ferrous/core/constants/dimension_tokens.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/models/app_dimension.dart';
import 'package:ferrous/core/services/update_service.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/update_dialog.dart';
import 'package:ferrous/features/annotations/annotations_hub_screen.dart';
import 'package:ferrous/features/annotations/controllers/annotation_reminder_controller.dart';
import 'package:ferrous/features/bubbles/widgets/parked_bubbles_banner.dart';
import 'package:ferrous/features/library/library_screen.dart';
import 'package:ferrous/features/settings/app_themes.dart';
import 'package:ferrous/features/settings/dimension_controller.dart';
import 'package:ferrous/features/settings/settings_screen.dart';

class AppShell extends StatefulWidget {
  final bool suppressInitialUpdateCheck;

  const AppShell({
    super.key,
    this.suppressInitialUpdateCheck = false,
  });

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  bool _deepLinkSuppressedUpdateCheck = false;
  late final AnimationController _tabEnterController;
  late final CurvedAnimation _tabCurvedAnimation;
  late final Animation<double> _tabFadeAnimation;
  late final Animation<Offset> _tabSlideAnimation;

  final List<Widget> _screens = const [
    LibraryScreen(),
    AnnotationsHubScreen(),
    SettingsScreen(),
  ];

  final List<bool> _activated = [true, false, false];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabEnterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
      value: 1.0,
    );
    _tabCurvedAnimation = CurvedAnimation(
      parent: _tabEnterController,
      curve: Curves.easeOutCubic,
    );
    _tabFadeAnimation =
        Tween<double>(begin: 0.90, end: 1.0).animate(_tabCurvedAnimation);
    _tabSlideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.012),
      end: Offset.zero,
    ).animate(_tabCurvedAnimation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkForUpdates();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.ambiance.motion.shouldDisableMotion(context) &&
        _tabEnterController.value != 1.0) {
      _tabEnterController.value = 1.0;
    }
  }

  @override
  void dispose() {
    _tabCurvedAnimation.dispose();
    _tabEnterController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _currentIndex == 1) {
      _recordAnnotationsViewedToday();
    }
  }

  /// Prevents the startup update prompt from stacking over a notification
  /// deep-link detail sheet.
  void suppressInitialUpdateDialog() {
    _deepLinkSuppressedUpdateCheck = true;
  }

  void _triggerTabEntrance() {
    final ambiance = context.ambiance;
    if (ambiance.motion.shouldDisableMotion(context)) {
      _tabEnterController.value = 1.0;
      return;
    }
    _tabEnterController.duration = ambiance.motion.microDuration;
    _tabEnterController.forward(from: 0.0);
  }

  /// Programmatically switches the active top-level tab (e.g., jumping to the
  /// Annotations tab on a daily reminder tap).
  void selectTab(int index) {
    if (index < 0 || index >= _screens.length) return;
    if (_currentIndex != index || !_activated[index]) {
      setState(() {
        _currentIndex = index;
        _activated[index] = true;
      });
      _triggerTabEntrance();
    }
    if (index == 1) {
      _recordAnnotationsViewedToday();
    }
  }

  void _recordAnnotationsViewedToday() {
    if (!mounted) return;
    try {
      final controller = context.read<AnnotationReminderController>();
      unawaited(controller.markAnnotationsViewedToday());
    } catch (_) {}
  }

  Future<void> _checkForUpdates() async {
    if (widget.suppressInitialUpdateCheck || _deepLinkSuppressedUpdateCheck) {
      return;
    }
    final updateInfo = await UpdateService.checkForUpdate();
    if (!mounted || _deepLinkSuppressedUpdateCheck) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (updateInfo != null && updateInfo.isUpdateAvailable) {
      showUpdateDialog(context, updateInfo);
    }
  }

  void _onTabSelected(int index) {
    if (_currentIndex == index) {
      HapticFeedback.lightImpact();
      if (index == 1) {
        _recordAnnotationsViewedToday();
      }
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _currentIndex = index;
      _activated[index] = true;
    });
    _triggerTabEntrance();
    if (index == 1) {
      _recordAnnotationsViewedToday();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ambiance = context.ambiance;
    final dimensionState = context.watch<DimensionState>();
    final config = dimensionState.config;

    final isTopHud = config.navStyle == DimensionNavStyle.topTerminalHud;
    final isFloating = config.navStyle == DimensionNavStyle.floatingIslandDock;

    final tabStack = IndexedStack(
      index: _currentIndex,
      children: List.generate(_screens.length, (i) {
        if (_activated[i]) return _screens[i];
        return const SizedBox.shrink();
      }),
    );

    // Always keep FadeTransition > SlideTransition > tabStack at a stable tree
    // depth so switching to/from E-Ink or toggling reduced motion never
    // unmounts active tabs or resets their scroll/search state.
    final bodyContent = FadeTransition(
      opacity: _tabFadeAnimation,
      child: SlideTransition(
        position: _tabSlideAnimation,
        child: tabStack,
      ),
    );

    return Scaffold(
      extendBody: isFloating,
      body: SafeArea(
        top: isTopHud,
        bottom: false,
        child: Column(
          children: [
            if (isTopHud) ...[
              _buildTopTerminalHud(context, theme, ambiance, config),
              const ParkedBubblesBanner(
                navStyle: DimensionNavStyle.topTerminalHud,
              ),
            ],
            Expanded(child: bodyContent),
          ],
        ),
      ),
      bottomNavigationBar: isTopHud
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ParkedBubblesBanner(navStyle: config.navStyle),
                _buildBottomNavigation(context, theme, ambiance, config),
              ],
            ),
    );
  }

  // ===========================================================================
  // 1. TOP TERMINAL HUD (Cyber Terminal Mode)
  // ===========================================================================
  Widget _buildTopTerminalHud(
    BuildContext context,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final onSurface =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final monoStyle = GoogleFonts.firaCode(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.5,
    );

    return Container(
      decoration: BoxDecoration(
        color: ambiance.surface.primarySurface,
        border: Border(
          bottom: BorderSide(
            color: ambiance.isEInk
                ? EInkTokens.carbonInk
                : ambiance.surface.activeBorderColor.withValues(alpha: 0.55),
            width: ambiance.surface.structuralBorderWidth,
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: primary,
                      shape: ambiance.appTheme == AppTheme.oledMidnight ||
                              ambiance.appTheme == AppTheme.matcha
                          ? BoxShape.circle
                          : BoxShape.rectangle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'SYS.HUD // ${ambiance.appTheme.name.toUpperCase()}',
                    style: monoStyle.copyWith(
                      color: primary,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              Text(
                'MODE: TERMINAL_EXEC',
                style: monoStyle.copyWith(
                  color: onSurface.withValues(alpha: 0.55),
                  fontSize: 9,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildHudNavItem(
                context,
                0,
                '01:LIB',
                'LIBRARY',
                theme,
                ambiance,
              ),
              const SizedBox(width: 8),
              _buildHudNavItem(
                context,
                1,
                '02:NOT',
                'NOTES',
                theme,
                ambiance,
              ),
              const SizedBox(width: 8),
              _buildHudNavItem(
                context,
                2,
                '03:SET',
                'CONFIG',
                theme,
                ambiance,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHudNavItem(
    BuildContext context,
    int index,
    String tag,
    String label,
    ThemeData theme,
    AppAmbianceTheme ambiance,
  ) {
    final isSelected = _currentIndex == index;
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final onPrimary =
        ambiance.isEInk ? EInkTokens.paperSurface : theme.colorScheme.onPrimary;
    final onSurface =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final bool invertSolid = isSelected &&
        (ambiance.controls.navIndicatorStyle ==
                AmbianceNavIndicatorStyle.phosphorBlock ||
            ambiance.isEInk);

    final Color bg = invertSolid
        ? primary
        : (isSelected ? primary.withValues(alpha: 0.16) : Colors.transparent);
    final Color fg =
        invertSolid ? onPrimary : (isSelected ? primary : onSurface.withValues(alpha: 0.7));
    final Color subFg =
        invertSolid ? onPrimary : (isSelected ? primary : onSurface.withValues(alpha: 0.5));

    return Expanded(
      child: InkWell(
        onTap: () => _onTabSelected(index),
        child: AnimatedContainer(
          duration: ambiance.motion.effectiveDuration(
            context,
            ambiance.motion.microDuration,
          ),
          curve: ambiance.motion.enterCurve,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(
              ambiance.radius.resolveWithDimension(2.0),
            ),
            border: Border.all(
              color: isSelected
                  ? ambiance.surface.activeBorderColor
                  : ambiance.surface.borderColor.withValues(alpha: 0.65),
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Column(
            children: [
              Text(
                isSelected ? '[$tag]' : ' $tag ',
                style: GoogleFonts.firaCode(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: fg,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: GoogleFonts.firaCode(
                  fontSize: 8,
                  letterSpacing: 1.0,
                  color: subFg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // 2. BOTTOM NAVIGATION RESOLVER
  // ===========================================================================
  Widget _buildBottomNavigation(
    BuildContext context,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    switch (config.navStyle) {
      case DimensionNavStyle.floatingIslandDock:
        return _buildFloatingIslandDock(context, theme, ambiance, config);
      case DimensionNavStyle.compactRibbon:
        return _buildAthenaeumRibbon(context, theme, ambiance, config);
      case DimensionNavStyle.bottomStandard:
      case DimensionNavStyle.topTerminalHud:
        return _buildStandardBottomNav(context, theme, ambiance, config);
    }
  }

  // ===========================================================================
  // 3. FLOATING ISLAND CAPSULE DOCK
  // ===========================================================================
  Widget _buildFloatingIslandDock(
    BuildContext context,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final bool sharp =
        ambiance.isEInk || ambiance.appTheme == AppTheme.console;
    final double dockRadius = sharp ? 2.0 : 30.0;
    final Color dockBg = ambiance.isEInk
        ? EInkTokens.paperSurface
        : (ambiance.preserveTrueBlackOled
            ? Colors.black
            : ambiance.surface.elevatedSurface.withValues(alpha: 0.96));
    final Color borderColor = ambiance.isEInk
        ? EInkTokens.carbonInk
        : (ambiance.appTheme == AppTheme.console
            ? ambiance.surface.activeBorderColor
            : ambiance.surface.borderColor);

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Container(
          height: 60,
          decoration: BoxDecoration(
            color: dockBg,
            borderRadius: BorderRadius.circular(dockRadius),
            border: Border.all(
              color: borderColor,
              width: ambiance.isEInk
                  ? 1.5
                  : ambiance.surface.structuralBorderWidth,
            ),
            boxShadow: ambiance.shadows.popupShadow,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildIslandNavItem(context, 0, 'Library', theme, ambiance, config),
              _buildIslandNavItem(context, 1, 'Notes', theme, ambiance, config),
              _buildIslandNavItem(context, 2, 'Settings', theme, ambiance, config),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIslandNavItem(
    BuildContext context,
    int index,
    String label,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final isSelected = _currentIndex == index;
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final onPrimary =
        ambiance.isEInk ? EInkTokens.paperSurface : theme.colorScheme.onPrimary;
    final onSurface =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;
    final indicatorStyle = ambiance.controls.navIndicatorStyle;

    final icon = index == 0
        ? DimensionIcons.navLibrary(config.iconStyle, isSelected)
        : index == 1
            ? DimensionIcons.navAnnotations(config.iconStyle, isSelected)
            : DimensionIcons.navSettings(config.iconStyle, isSelected);

    final bool solidActive = isSelected &&
        (indicatorStyle == AmbianceNavIndicatorStyle.phosphorBlock ||
            indicatorStyle == AmbianceNavIndicatorStyle.carbonBar);
    final bool orbitalOutline = isSelected &&
        indicatorStyle == AmbianceNavIndicatorStyle.orbitalDot;

    final Color pillBg = solidActive
        ? primary
        : (isSelected
            ? (orbitalOutline
                ? Colors.black
                : primary.withValues(alpha: 0.16))
            : Colors.transparent);
    final Color fgColor = solidActive
        ? onPrimary
        : (isSelected ? primary : onSurface.withValues(alpha: 0.55));
    final double pillRadius =
        (ambiance.isEInk || ambiance.appTheme == AppTheme.console) ? 2.0 : 22.0;

    return Expanded(
      child: GestureDetector(
        onTap: () => _onTabSelected(index),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: ambiance.motion.effectiveDuration(
            context,
            ambiance.motion.microDuration,
          ),
          curve: ambiance.motion.enterCurve,
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: pillBg,
            borderRadius: BorderRadius.circular(pillRadius),
            border: orbitalOutline
                ? Border.all(color: primary.withValues(alpha: 0.65), width: 0.9)
                : (isSelected &&
                        indicatorStyle == AmbianceNavIndicatorStyle.crystalBar
                    ? Border.all(
                        color: primary.withValues(alpha: 0.45),
                        width: 1.0,
                      )
                    : null),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: isSelected && !ambiance.motion.shouldDisableMotion(context)
                    ? 1.08
                    : 1.0,
                duration: ambiance.motion.effectiveDuration(
                  context,
                  ambiance.motion.microDuration,
                ),
                curve: ambiance.motion.enterCurve,
                child: Icon(icon, size: 20, color: fgColor),
              ),
              if (isSelected) ...[
                const SizedBox(width: 7),
                Text(
                  label,
                  style: TextStyle(
                    color: fgColor,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // 4. ATHENAEUM LITERARY RIBBON
  // ===========================================================================
  Widget _buildAthenaeumRibbon(
    BuildContext context,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final bool isSepia = ambiance.appTheme == AppTheme.sepia;
    return Container(
      decoration: BoxDecoration(
        color: ambiance.surface.primarySurface,
        border: Border(
          top: BorderSide(
            color: ambiance.isEInk
                ? EInkTokens.carbonInk
                : (isSepia
                    ? ambiance.surface.activeBorderColor.withValues(alpha: 0.55)
                    : ambiance.surface.borderColor),
            width: ambiance.isEInk ? 1.5 : ambiance.surface.structuralBorderWidth,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 54,
          child: Row(
            children: [
              _buildRibbonItem(context, 0, 'I', 'Books', theme, ambiance, config),
              VerticalDivider(
                color: ambiance.surface.dividerColor,
                indent: 12,
                endIndent: 12,
                width: 1,
              ),
              _buildRibbonItem(context, 1, 'II', 'Notes', theme, ambiance, config),
              VerticalDivider(
                color: ambiance.surface.dividerColor,
                indent: 12,
                endIndent: 12,
                width: 1,
              ),
              _buildRibbonItem(
                context,
                2,
                'III',
                'Settings',
                theme,
                ambiance,
                config,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRibbonItem(
    BuildContext context,
    int index,
    String roman,
    String title,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final isSelected = _currentIndex == index;
    final primary =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final onSurface =
        ambiance.isEInk ? EInkTokens.carbonInk : theme.colorScheme.onSurface;

    final icon = index == 0
        ? DimensionIcons.navLibrary(config.iconStyle, isSelected)
        : index == 1
            ? DimensionIcons.navAnnotations(config.iconStyle, isSelected)
            : DimensionIcons.navSettings(config.iconStyle, isSelected);

    return Expanded(
      child: InkWell(
        onTap: () => _onTabSelected(index),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: isSelected ? primary : onSurface.withValues(alpha: 0.52),
                ),
                const SizedBox(width: 6),
                Text(
                  '$roman. $title',
                  style: TextStyle(
                    fontFamily: 'serif',
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? primary : onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            _buildThemeActiveIndicator(
              context,
              ambiance: ambiance,
              primary: primary,
              isSelected: isSelected,
              compact: true,
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // 5. STANDARD MODERNIST BOTTOM NAV (8-Theme Signature Indicators)
  // ===========================================================================
  Widget _buildStandardBottomNav(
    BuildContext context,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final bool isEInk = ambiance.isEInk;
    return Container(
      decoration: BoxDecoration(
        color: isEInk
            ? EInkTokens.paperSurface
            : (ambiance.preserveTrueBlackOled
                ? Colors.black
                : ambiance.surface.primarySurface),
        border: Border(
          top: BorderSide(
            color: isEInk
                ? EInkTokens.carbonInk
                : (ambiance.appTheme == AppTheme.nord
                    ? ambiance.surface.borderColor
                    : ambiance.surface.dividerColor),
            width: isEInk ? 1.5 : ambiance.surface.hairlineBorderWidth,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 56,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildStandardNavItem(
                context,
                0,
                'Library',
                theme,
                ambiance,
                config,
              ),
              _buildStandardNavItem(
                context,
                1,
                'Annotations',
                theme,
                ambiance,
                config,
              ),
              _buildStandardNavItem(
                context,
                2,
                'Settings',
                theme,
                ambiance,
                config,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStandardNavItem(
    BuildContext context,
    int index,
    String label,
    ThemeData theme,
    AppAmbianceTheme ambiance,
    DimensionConfig config,
  ) {
    final isSelected = _currentIndex == index;
    final bool isEInk = ambiance.isEInk;
    final indicatorStyle = ambiance.controls.navIndicatorStyle;
    final bool isPhosphorBlock =
        indicatorStyle == AmbianceNavIndicatorStyle.phosphorBlock;

    final Color activeColor =
        isEInk ? EInkTokens.carbonInk : theme.colorScheme.primary;
    final Color inactiveColor = isEInk
        ? EInkTokens.inactiveNavInk
        : theme.colorScheme.onSurface.withValues(alpha: 0.58);
    final Color itemFg = (isPhosphorBlock && isSelected)
        ? theme.colorScheme.onPrimary
        : (isSelected ? activeColor : inactiveColor);

    final outlineIcon = index == 0
        ? DimensionIcons.navLibrary(config.iconStyle, false)
        : index == 1
            ? DimensionIcons.navAnnotations(config.iconStyle, false)
            : DimensionIcons.navSettings(config.iconStyle, false);

    final filledIcon = index == 0
        ? DimensionIcons.navLibrary(config.iconStyle, true)
        : index == 1
            ? DimensionIcons.navAnnotations(config.iconStyle, true)
            : DimensionIcons.navSettings(config.iconStyle, true);

    final animDuration = ambiance.motion.effectiveDuration(
      context,
      ambiance.motion.microDuration,
    );

    final bool topIndicator =
        indicatorStyle == AmbianceNavIndicatorStyle.carbonBar ||
            indicatorStyle == AmbianceNavIndicatorStyle.crystalBar ||
            indicatorStyle == AmbianceNavIndicatorStyle.copperRail;

    final bool pillWrap = isSelected &&
        (indicatorStyle == AmbianceNavIndicatorStyle.cobaltCapsule ||
            indicatorStyle == AmbianceNavIndicatorStyle.mossTeardrop ||
            indicatorStyle == AmbianceNavIndicatorStyle.orbitalDot ||
            indicatorStyle == AmbianceNavIndicatorStyle.phosphorBlock);

    return Expanded(
      child: Semantics(
        label: label,
        selected: isSelected,
        button: true,
        child: InkResponse(
          containedInkWell: true,
          highlightShape: BoxShape.rectangle,
          splashColor: isEInk
              ? Colors.transparent
              : activeColor.withValues(alpha: 0.12),
          highlightColor: Colors.transparent,
          onTap: () => _onTabSelected(index),
          child: AnimatedContainer(
            duration: animDuration,
            curve: ambiance.motion.enterCurve,
            margin: isPhosphorBlock
                ? const EdgeInsets.symmetric(horizontal: 6, vertical: 5)
                : EdgeInsets.zero,
            decoration: isPhosphorBlock
                ? BoxDecoration(
                    color: isSelected ? activeColor : Colors.transparent,
                    border: Border.all(
                      color: isSelected
                          ? activeColor
                          : ambiance.surface.borderColor.withValues(alpha: 0.4),
                      width: 1.0,
                    ),
                  )
                : null,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (topIndicator) ...[
                  _buildThemeActiveIndicator(
                    context,
                    ambiance: ambiance,
                    primary: activeColor,
                    isSelected: isSelected,
                  ),
                  const SizedBox(height: 3),
                ],
                AnimatedContainer(
                  duration: animDuration,
                  curve: ambiance.motion.enterCurve,
                  padding: pillWrap && !isPhosphorBlock
                      ? const EdgeInsets.symmetric(horizontal: 14, vertical: 2)
                      : EdgeInsets.zero,
                  decoration: pillWrap && !isPhosphorBlock
                      ? BoxDecoration(
                          color: indicatorStyle ==
                                  AmbianceNavIndicatorStyle.orbitalDot
                              ? Colors.black
                              : activeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(14),
                          border: indicatorStyle ==
                                  AmbianceNavIndicatorStyle.orbitalDot
                              ? Border.all(
                                  color: activeColor.withValues(alpha: 0.65),
                                  width: 0.9,
                                )
                              : null,
                        )
                      : null,
                  child: AnimatedScale(
                    scale: isSelected && !ambiance.motion.shouldDisableMotion(context)
                        ? 1.06
                        : 1.0,
                    duration: animDuration,
                    curve: ambiance.motion.enterCurve,
                    child: Icon(
                      isSelected ? filledIcon : outlineIcon,
                      color: itemFg,
                      size: 22,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: itemFg,
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    letterSpacing: -0.1,
                  ),
                ),
                if (!topIndicator &&
                    indicatorStyle != AmbianceNavIndicatorStyle.phosphorBlock &&
                    indicatorStyle !=
                        AmbianceNavIndicatorStyle.cobaltCapsule) ...[
                  const SizedBox(height: 2),
                  _buildThemeActiveIndicator(
                    context,
                    ambiance: ambiance,
                    primary: activeColor,
                    isSelected: isSelected,
                    compact: true,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Renders the signature animated active-tab ornament for each of the 8 themes.
  Widget _buildThemeActiveIndicator(
    BuildContext context, {
    required AppAmbianceTheme ambiance,
    required Color primary,
    required bool isSelected,
    bool compact = false,
  }) {
    final duration = ambiance.motion.effectiveDuration(
      context,
      ambiance.motion.microDuration,
    );
    final style = ambiance.controls.navIndicatorStyle;

    switch (style) {
      case AmbianceNavIndicatorStyle.carbonBar:
        return SizedBox(
          height: 2.5,
          child: isSelected
              ? Container(width: 28, height: 2.5, color: EInkTokens.carbonInk)
              : const SizedBox.shrink(),
        );

      case AmbianceNavIndicatorStyle.copperRail:
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          height: 2.5,
          width: isSelected ? (compact ? 24 : 32) : 0,
          decoration: BoxDecoration(
            color: primary,
            borderRadius: BorderRadius.circular(1.5),
          ),
        );

      case AmbianceNavIndicatorStyle.crystalBar:
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          height: 2.0,
          width: isSelected ? (compact ? 24 : 34) : 0,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: <Color>[
                primary.withValues(alpha: 0.4),
                primary,
                primary.withValues(alpha: 0.4),
              ],
            ),
          ),
        );

      case AmbianceNavIndicatorStyle.inkNotch:
        // Sepia center-outward ink underline with tiny diamond bookmark notch
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          height: 3.0,
          width: isSelected ? 28 : 0,
          alignment: Alignment.center,
          child: isSelected
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Expanded(child: Container(height: 1.5, color: primary)),
                    Transform.rotate(
                      angle: 0.785398, // 45 deg diamond
                      child: Container(width: 4, height: 4, color: primary),
                    ),
                    Expanded(child: Container(height: 1.5, color: primary)),
                  ],
                )
              : null,
        );

      case AmbianceNavIndicatorStyle.orbitalDot:
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          width: isSelected ? 5 : 0,
          height: isSelected ? 5 : 0,
          decoration: BoxDecoration(
            color: primary,
            shape: BoxShape.circle,
          ),
        );

      case AmbianceNavIndicatorStyle.mossTeardrop:
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          width: isSelected ? 14 : 0,
          height: 3.5,
          decoration: BoxDecoration(
            color: primary,
            borderRadius: BorderRadius.circular(4),
          ),
        );

      case AmbianceNavIndicatorStyle.cobaltCapsule:
      case AmbianceNavIndicatorStyle.phosphorBlock:
        return AnimatedContainer(
          duration: duration,
          curve: ambiance.motion.enterCurve,
          height: 2.0,
          width: isSelected ? 20 : 0,
          color: primary,
        );
    }
  }
}
