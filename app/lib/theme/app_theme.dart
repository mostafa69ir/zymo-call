import 'package:flutter/material.dart';

/// Zymo Call light & dark colour palette and ThemeData (Zymo teal, from the logo).
class AppTheme {
  AppTheme._();

  // Zymo teal (the logo colour)
  static const Color brandAccent = Color(0xFF14A8A4);
  static const Color emerald = Color(0xFF0E8C89);
  static const Color emeraldDark = Color(0xFF0B6B69);
  static const Color emeraldSoft = Color(0xFF14A8A4);
  static const Color tealHeader = Color(0xFF0E7C7B);

  // Light Mode
  static const Color lightScaffold = Color(0xFFFFFFFF);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightSearchFill = Color(0xFFEEF3F4);
  static const Color lightBorder = Color(0xFFE6EEEF);
  static const Color lightChatBg = Color(0xFFEAF2F3);
  static const Color lightOutgoingBubble = Color(0xFFCDEFEA);
  static const Color lightIncomingBubble = Color(0xFFFFFFFF);
  static const Color lightSecondaryText = Color(0xFF5F7173);

  // Dark Mode 
  static const Color darkScaffold = Color(0xFF0C1517);
  static const Color darkCard = Color(0xFF111E21);
  static const Color darkElevated = Color(0xFF1B2B2F);
  static const Color darkBorder = Color(0xFF1E2E31);
  static const Color darkChatBg = Color(0xFF0C1517);
  static const Color darkOutgoingBubble = Color(0xFF0F4F4C);
  static const Color darkIncomingBubble = Color(0xFF1B2B2F);
  static const Color darkSecondaryText = Color(0xFF8A9DA0);

  static const List<Color> _avatarColors = [
    Color(0xFF0E8C89),
    Color(0xFF009DE2),
    Color(0xFF7F66FF),
    Color(0xFFE542A3),
    Color(0xFFFF7A00),
    Color(0xFF00BFA5),
    Color(0xFF53BDEB),
  ];

  static Color avatarColorFor(String id) {
    var hash = 0;
    for (final unit in id.codeUnits) {
      hash = (hash * 31 + unit) & 0x7FFFFFFF;
    }
    return _avatarColors[hash % _avatarColors.length];
  }

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: emerald,
      brightness: Brightness.light,
      primary: emerald,
      secondary: brandAccent,
      surface: lightCard,
    );

    return ThemeData(
      useMaterial3: true,
      // Bundled font: on the web Flutter would otherwise download Roboto and
      // fallback fonts from fonts.gstatic.com, which is blocked in Iran.
      fontFamily: 'Vazirmatn',
      colorScheme: scheme,
      scaffoldBackgroundColor: lightScaffold,
      appBarTheme: const AppBarTheme(
        backgroundColor: lightScaffold,
        foregroundColor: Color(0xFF111E21),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: lightScaffold,
        indicatorColor: brandAccent.withValues(alpha: 0.18),
        elevation: 0,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? const Color(0xFF111E21) : lightSecondaryText,
          );
        }),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: brandAccent,
        foregroundColor: Colors.white,
        elevation: 3,
      ),
      cardTheme: CardThemeData(
        color: lightCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: lightBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: lightSearchFill,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: const BorderSide(color: emerald, width: 1.2),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: lightBorder,
        thickness: 0.8,
      ),
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: emerald,
      brightness: Brightness.dark,
      primary: brandAccent,
      secondary: emerald,
      surface: darkCard,
    );

    return ThemeData(
      useMaterial3: true,
      // Bundled font: on the web Flutter would otherwise download Roboto and
      // fallback fonts from fonts.gstatic.com, which is blocked in Iran.
      fontFamily: 'Vazirmatn',
      colorScheme: scheme,
      scaffoldBackgroundColor: darkScaffold,
      appBarTheme: const AppBarTheme(
        backgroundColor: darkScaffold,
        foregroundColor: Color(0xFFE6EEEF),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: darkScaffold,
        indicatorColor: brandAccent.withValues(alpha: 0.18),
        elevation: 0,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? const Color(0xFFE6EEEF) : darkSecondaryText,
          );
        }),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: brandAccent,
        foregroundColor: Color(0xFF0C1517),
        elevation: 3,
      ),
      cardTheme: CardThemeData(
        color: darkCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: darkBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: darkElevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: const BorderSide(color: brandAccent, width: 1.2),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: darkBorder,
        thickness: 0.8,
      ),
    );
  }
}
