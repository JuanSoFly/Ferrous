import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ferrous/core/theme/ambiance_page_transitions.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';

enum AppTheme {
  ferrous,
  console,
  sepia,
  light,
  oledMidnight,
  matcha,
  nord,
  eInk,
}

class AppThemes {
  static final PageTransitionsTheme _ferrousTransitions =
      buildPlatformPageTransitionsTheme(
    const FerrousForgePageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _consoleTransitions =
      buildPlatformPageTransitionsTheme(
    const ConsoleTerminalPageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _sepiaTransitions =
      buildPlatformPageTransitionsTheme(
    const SepiaFolioPageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _lightTransitions =
      buildPlatformPageTransitionsTheme(
    const LightSwissPageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _oledTransitions =
      buildPlatformPageTransitionsTheme(
    const OledDriftPageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _matchaTransitions =
      buildPlatformPageTransitionsTheme(
    const MatchaBloomPageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _nordTransitions =
      buildPlatformPageTransitionsTheme(
    const NordGlidePageTransitionsBuilder(),
  );
  static final PageTransitionsTheme _eInkPageTransitionsTheme =
      buildPlatformPageTransitionsTheme(
    const InstantEInkPageTransitionsBuilder(),
  );

  static final Map<AppTheme, ThemeData> themeData = {
    AppTheme.ferrous: _ferrousTheme,
    AppTheme.console: _consoleTheme,
    AppTheme.sepia: _sepiaTheme,
    AppTheme.light: _lightTheme,
    AppTheme.oledMidnight: _oledMidnightTheme,
    AppTheme.matcha: _matchaTheme,
    AppTheme.nord: _nordTheme,
    AppTheme.eInk: _eInkTheme,
  };

  // 1. Ferrous (default) - Dark, Warm Charcoal, Premium Rust accents
  static final ThemeData _ferrousTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFFE0623A),
      brightness: Brightness.dark,
      primary: const Color(0xFFE0623A),
      onPrimary: Colors.white,
      secondary: const Color(0xFFD67B5E),
      surface: const Color(0xFF1E1C19),
      onSurface: const Color(0xFFECE6E2),
      surfaceContainerLowest: const Color(0xFF131210),
      surfaceContainerLow: const Color(0xFF191715),
      surfaceContainer: const Color(0xFF1E1C19),
      surfaceContainerHigh: const Color(0xFF262420),
      surfaceContainerHighest: const Color(0xFF2F2C28),
    ),
    scaffoldBackgroundColor: const Color(0xFF12110F),
    textTheme: GoogleFonts.outfitTextTheme(ThemeData.dark().textTheme).copyWith(
      titleLarge: GoogleFonts.outfit(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.outfit(fontWeight: FontWeight.w600, letterSpacing: -0.1),
      bodyLarge: GoogleFonts.outfit(height: 1.5),
      bodyMedium: GoogleFonts.outfit(height: 1.4),
    ).apply(
      bodyColor: const Color(0xFFECE6E2),
      displayColor: const Color(0xFFECE6E2),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF1E1C19),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF3A3530), width: 1.25),
        borderRadius: BorderRadius.circular(12),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFFE0623A).withValues(alpha: 0.15),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.outfit(color: const Color(0xFFE0623A), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.outfit(color: Colors.grey, fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFFE0623A), size: 24);
        }
        return const IconThemeData(color: Colors.grey, size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF1E1C19),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFFE0623A),
      labelColor: const Color(0xFFE0623A),
      unselectedLabelColor: Colors.grey,
      labelStyle: GoogleFonts.outfit(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.outfit(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF1E1C19),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF2B2824), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF2B2824), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE0623A), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.ferrous],
    pageTransitionsTheme: _ferrousTransitions,
  );

  // 2. Console - Cyberpunk/Hacker theme, Neon Green, Tech details
  static final ThemeData _consoleTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFF00FF41),
      onPrimary: Colors.black,
      secondary: Color(0xFF008F11),
      surface: Color(0xFF0D0208),
      onSurface: Color(0xFF00FF41),
      surfaceContainer: Color(0xFF12050E),
      surfaceContainerHigh: Color(0xFF1B0A16),
      surfaceContainerHighest: Color(0xFF240D1D),
    ),
    scaffoldBackgroundColor: Colors.black,
    textTheme: GoogleFonts.jetBrainsMonoTextTheme(ThemeData.dark().textTheme).apply(
      bodyColor: const Color(0xFF00FF41),
      displayColor: const Color(0xFF00FF41),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFF00FF41)),
      titleTextStyle: TextStyle(color: Color(0xFF00FF41), fontFamily: 'JetBrains Mono', fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: Colors.black,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF008F11), width: 1.25),
        borderRadius: BorderRadius.circular(2),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF00FF41).withValues(alpha: 0.2),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        return const TextStyle(color: Color(0xFF00FF41), fontFamily: 'JetBrains Mono', fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        return const IconThemeData(color: Color(0xFF00FF41), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF060606),
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: Color(0xFF00FF41), width: 1.25),
        borderRadius: BorderRadius.vertical(top: Radius.circular(2)),
      ),
    ),
    tabBarTheme: const TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: Color(0xFF00FF41),
      labelColor: Color(0xFF00FF41),
      unselectedLabelColor: Color(0xFF008F11),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.black,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(4),
        borderSide: const BorderSide(color: Color(0xFF00FF41), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(4),
        borderSide: const BorderSide(color: Color(0xFF008F11), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(2),
        borderSide: const BorderSide(color: Color(0xFF00FF41), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.console],
    pageTransitionsTheme: _consoleTransitions,
  );

  // 3. Sepia - Soft Warm Paper, Comfortable Serif
  static final ThemeData _sepiaTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF5D4037),
      brightness: Brightness.light,
      primary: const Color(0xFF5D4037),
      onPrimary: Colors.white,
      secondary: const Color(0xFF8D6E63),
      surface: const Color(0xFFF4ECD8),
      onSurface: const Color(0xFF4E342E),
      surfaceContainer: const Color(0xFFE9E0C9),
      surfaceContainerHigh: const Color(0xFFDDD2B8),
    ),
    scaffoldBackgroundColor: const Color(0xFFF4ECD8),
    textTheme: GoogleFonts.merriweatherTextTheme(ThemeData.light().textTheme).copyWith(
      titleLarge: GoogleFonts.merriweather(fontWeight: FontWeight.w700),
      titleMedium: GoogleFonts.merriweather(fontWeight: FontWeight.w600),
    ).apply(
      bodyColor: const Color(0xFF4E342E),
      displayColor: const Color(0xFF3E2723),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFF5D4037)),
      titleTextStyle: TextStyle(color: Color(0xFF3E2723), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFFE9E0C9),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFFC9B996), width: 1.0),
        borderRadius: BorderRadius.circular(8),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF5D4037).withValues(alpha: 0.12),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.merriweather(color: const Color(0xFF5D4037), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.merriweather(color: const Color(0xFF8D6E63), fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF5D4037), size: 24);
        }
        return const IconThemeData(color: Color(0xFF8D6E63), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFFF4ECD8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF5D4037),
      labelColor: const Color(0xFF5D4037),
      unselectedLabelColor: const Color(0xFF8D6E63),
      labelStyle: GoogleFonts.merriweather(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.merriweather(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFE9E0C9),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFDFD4B7), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFDFD4B7), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFF5D4037), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.sepia],
    pageTransitionsTheme: _sepiaTransitions,
  );

  // 4. Light - Crisp Minimalist Light, Cool Blue accents
  static final ThemeData _lightTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF2B5C8F),
      brightness: Brightness.light,
      primary: const Color(0xFF2B5C8F),
      onPrimary: Colors.white,
      secondary: const Color(0xFF4A7FB5),
      surface: const Color(0xFFF8F9FA),
      onSurface: const Color(0xFF212529),
      surfaceContainer: const Color(0xFFEDF1F5),
      surfaceContainerHigh: const Color(0xFFE2E7ED),
    ),
    scaffoldBackgroundColor: const Color(0xFFFFFFFF),
    textTheme: GoogleFonts.outfitTextTheme(ThemeData.light().textTheme).copyWith(
      titleLarge: GoogleFonts.outfit(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.outfit(fontWeight: FontWeight.w600, letterSpacing: -0.1),
      bodyLarge: GoogleFonts.outfit(height: 1.5),
      bodyMedium: GoogleFonts.outfit(height: 1.4),
    ).apply(
      bodyColor: const Color(0xFF212529),
      displayColor: const Color(0xFF212529),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFF2B5C8F)),
      titleTextStyle: TextStyle(color: Color(0xFF212529), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFFF8F9FA),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFFD8E0E8), width: 1),
        borderRadius: BorderRadius.circular(12),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF2B5C8F).withValues(alpha: 0.1),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.outfit(color: const Color(0xFF2B5C8F), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.outfit(color: Colors.grey, fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF2B5C8F), size: 24);
        }
        return const IconThemeData(color: Colors.grey, size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF2B5C8F),
      labelColor: const Color(0xFF2B5C8F),
      unselectedLabelColor: Colors.grey,
      labelStyle: GoogleFonts.outfit(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.outfit(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFF8F9FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE2E7ED), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE2E7ED), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF2B5C8F), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.light],
    pageTransitionsTheme: _lightTransitions,
  );

  // 5. OLED Midnight - Pure 0-nit black, Starlight Silver, Celestial Blue
  static final ThemeData _oledMidnightTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF4C9AFF),
      onPrimary: Color(0xFF001C3D),
      secondary: Color(0xFF3A75C4),
      onSecondary: Colors.white,
      surface: Color(0xFF0D0D0E),
      onSurface: Color(0xFFD8DCE3),
      surfaceContainerLowest: Color(0xFF050505),
      surfaceContainerLow: Color(0xFF0A0A0C),
      surfaceContainer: Color(0xFF121214),
      surfaceContainerHigh: Color(0xFF1A1A1E),
      surfaceContainerHighest: Color(0xFF24242A),
      outline: Color(0xFF24242A),
      outlineVariant: Color(0xFF1E1E22),
      error: Color(0xFFCF6679),
      onError: Colors.black,
    ),
    scaffoldBackgroundColor: Colors.black,
    textTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme).copyWith(
      titleLarge: GoogleFonts.inter(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.inter(fontWeight: FontWeight.w600, letterSpacing: -0.1),
    ).apply(
      bodyColor: const Color(0xFFD8DCE3),
      displayColor: const Color(0xFFF0F3F8),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFFD8DCE3)),
      titleTextStyle: TextStyle(color: Color(0xFFD8DCE3), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF08080A),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF2A2D38), width: 0.85),
        borderRadius: BorderRadius.circular(18),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF4C9AFF).withValues(alpha: 0.18),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.inter(color: const Color(0xFF4C9AFF), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.inter(color: const Color(0xFF8E95A0), fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF4C9AFF), size: 24);
        }
        return const IconThemeData(color: Color(0xFF8E95A0), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF121214),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF4C9AFF),
      labelColor: const Color(0xFF4C9AFF),
      unselectedLabelColor: const Color(0xFF8E95A0),
      labelStyle: GoogleFonts.inter(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.inter(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF121214),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF24242A), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF24242A), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFF4C9AFF), width: 1.25),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.oledMidnight],
    pageTransitionsTheme: _oledTransitions,
  );

  // 6. Matcha - Botanical Sage Paper, Deep Forest Moss, Restorative Daytime Reading
  static final ThemeData _matchaTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF2D5A43),
      onPrimary: Colors.white,
      secondary: Color(0xFF4A725D),
      onSecondary: Colors.white,
      surface: Color(0xFFE5ECE1),
      onSurface: Color(0xFF1A2E22),
      surfaceContainerLowest: Color(0xFFF4F7F2),
      surfaceContainerLow: Color(0xFFE9F0E5),
      surfaceContainer: Color(0xFFE5ECE1),
      surfaceContainerHigh: Color(0xFFDDE6D8),
      surfaceContainerHighest: Color(0xFFD3DEC8),
      outline: Color(0xFFCBD8C5),
      outlineVariant: Color(0xFFB8C8B1),
      error: Color(0xFFBA1A1A),
      onError: Colors.white,
    ),
    scaffoldBackgroundColor: const Color(0xFFEEF2EB),
    textTheme: GoogleFonts.literataTextTheme(ThemeData.light().textTheme).copyWith(
      titleLarge: GoogleFonts.literata(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.literata(fontWeight: FontWeight.w600, letterSpacing: -0.1),
    ).apply(
      bodyColor: const Color(0xFF1A2E22),
      displayColor: const Color(0xFF122319),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFF2D5A43)),
      titleTextStyle: TextStyle(color: Color(0xFF1A2E22), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFFE5ECE1),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFFC4D3BD), width: 1),
        borderRadius: BorderRadius.circular(18),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF2D5A43).withValues(alpha: 0.15),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.literata(color: const Color(0xFF2D5A43), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.literata(color: const Color(0xFF43574A), fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF2D5A43), size: 24);
        }
        return const IconThemeData(color: Color(0xFF43574A), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFFEEF2EB),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF2D5A43),
      labelColor: const Color(0xFF2D5A43),
      unselectedLabelColor: const Color(0xFF43574A),
      labelStyle: GoogleFonts.literata(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.literata(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFE5ECE1),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFCBD8C5), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFCBD8C5), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFF2D5A43), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.matcha],
    pageTransitionsTheme: _matchaTransitions,
  );

  // 7. Nord Arctic - Polar Night Slates, Snow Storm White, Frostbite Cyan
  static final ThemeData _nordTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF88C0D0),
      onPrimary: Color(0xFF1A2B35),
      secondary: Color(0xFF81A1C1),
      onSecondary: Color(0xFF1A2B35),
      surface: Color(0xFF2E3440),
      onSurface: Color(0xFFECEFF4),
      surfaceContainerLowest: Color(0xFF1E222B),
      surfaceContainerLow: Color(0xFF282E39),
      surfaceContainer: Color(0xFF353C4A),
      surfaceContainerHigh: Color(0xFF3B4252),
      surfaceContainerHighest: Color(0xFF434C5E),
      outline: Color(0xFF4C566A),
      outlineVariant: Color(0xFF3B4252),
      error: Color(0xFFBF616A),
      onError: Colors.white,
    ),
    scaffoldBackgroundColor: const Color(0xFF242933),
    textTheme: GoogleFonts.dmSansTextTheme(ThemeData.dark().textTheme).copyWith(
      titleLarge: GoogleFonts.dmSans(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.dmSans(fontWeight: FontWeight.w600, letterSpacing: -0.1),
    ).apply(
      bodyColor: const Color(0xFFECEFF4),
      displayColor: const Color(0xFFECEFF4),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(color: Color(0xFF88C0D0)),
      titleTextStyle: TextStyle(color: Color(0xFFECEFF4), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF2E3440),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF434C5E), width: 1),
        borderRadius: BorderRadius.circular(12),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: const Color(0xFF88C0D0).withValues(alpha: 0.18),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.dmSans(color: const Color(0xFF88C0D0), fontWeight: FontWeight.w600, fontSize: 12);
        }
        return GoogleFonts.dmSans(color: const Color(0xFF94A3B8), fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF88C0D0), size: 24);
        }
        return const IconThemeData(color: Color(0xFF94A3B8), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF2E3440),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF88C0D0),
      labelColor: const Color(0xFF88C0D0),
      unselectedLabelColor: const Color(0xFF94A3B8),
      labelStyle: GoogleFonts.dmSans(fontWeight: FontWeight.w600, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.dmSans(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF2E3440),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF434C5E), width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF434C5E), width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF88C0D0), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.nord],
    pageTransitionsTheme: _nordTransitions,
  );

  // 8. E-Ink Paper - Distraction-free Physical Paper Greyscale, Carbon Typography (Kindle Carta 1300)
  static final ThemeData _eInkTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF1A1A18),
      onPrimary: Color(0xFFEAE6DF),
      secondary: Color(0xFF3D3C38),
      onSecondary: Color(0xFFEAE6DF),
      surface: Color(0xFFEAE6DF),
      onSurface: Color(0xFF1A1A18),
      surfaceContainerLowest: Color(0xFFEAE6DF),
      surfaceContainerLow: Color(0xFFE0DCD3),
      surfaceContainer: Color(0xFFE0DCD3),
      surfaceContainerHigh: Color(0xFFD5D0C5),
      surfaceContainerHighest: Color(0xFFD5D0C5),
      outline: Color(0xFF9E9A90),
      outlineVariant: Color(0xFF9E9A90),
      error: Color(0xFF1A1A18),
      onError: Color(0xFFEAE6DF),
    ),
    scaffoldBackgroundColor: const Color(0xFFEAE6DF),
    textTheme: GoogleFonts.robotoSlabTextTheme(ThemeData.light().textTheme).copyWith(
      titleLarge: GoogleFonts.robotoSlab(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: GoogleFonts.robotoSlab(fontWeight: FontWeight.w600, letterSpacing: -0.1),
    ).apply(
      bodyColor: const Color(0xFF1A1A18),
      displayColor: const Color(0xFF1A1A18),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: const Color(0xFFEAE6DF),
      elevation: 0,
      scrolledUnderElevation: 0,
      iconTheme: const IconThemeData(color: Color(0xFF1A1A18)),
      titleTextStyle: GoogleFonts.robotoSlab(color: const Color(0xFF1A1A18), fontSize: 20, fontWeight: FontWeight.bold),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFFE0DCD3),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF9E9A90), width: 1),
        borderRadius: BorderRadius.circular(2),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: const Color(0xFFEAE6DF),
      elevation: 0,
      indicatorColor: const Color(0xFF1A1A18),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.robotoSlab(color: const Color(0xFF1A1A18), fontWeight: FontWeight.w700, fontSize: 12);
        }
        return GoogleFonts.robotoSlab(color: const Color(0xFF4A4945), fontSize: 12);
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Color(0xFF1A1A18), size: 24);
        }
        return const IconThemeData(color: Color(0xFF4A4945), size: 24);
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFFEAE6DF),
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: Color(0xFF1A1A18), width: 1.5),
        borderRadius: BorderRadius.vertical(top: Radius.circular(2)),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorColor: const Color(0xFF1A1A18),
      labelColor: const Color(0xFF1A1A18),
      unselectedLabelColor: const Color(0xFF4A4945),
      labelStyle: GoogleFonts.robotoSlab(fontWeight: FontWeight.w700, fontSize: 14),
      unselectedLabelStyle: GoogleFonts.robotoSlab(fontWeight: FontWeight.w500, fontSize: 14),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: Color(0xFFE0DCD3),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(2)),
        borderSide: BorderSide(color: Color(0xFF1A1A18), width: 1.5),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(2)),
        borderSide: BorderSide(color: Color(0xFF1A1A18), width: 1.5),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(2)),
        borderSide: BorderSide(color: Color(0xFF1A1A18), width: 1.5),
      ),
    ),
    extensions: const <ThemeExtension<dynamic>>[AppAmbianceTheme.eInk],
    pageTransitionsTheme: _eInkPageTransitionsTheme,
  );
}
