import 'package:flutter/material.dart';

/// Authentic WhatsApp Light & Dark color palette and ThemeData.
class AppTheme {
  AppTheme._();

  // Authentic WhatsApp Greens
  static const Color whatsappGreen = Color(0xFF25D366);
  static const Color emerald = Color(0xFF00A884);
  static const Color emeraldDark = Color(0xFF008069);
  static const Color emeraldSoft = Color(0xFF25D366);
  static const Color tealHeader = Color(0xFF075E54);

  // Light Mode (WhatsApp White/Clean)
  static const Color lightScaffold = Color(0xFFFFFFFF);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightSearchFill = Color(0xFFF0F2F5);
  static const Color lightBorder = Color(0xFFE9EDEF);
  static const Color lightChatBg = Color(0xFFEFEAE2);
  static const Color lightOutgoingBubble = Color(0xFFD9FDD3);
  static const Color lightIncomingBubble = Color(0xFFFFFFFF);
  static const Color lightSecondaryText = Color(0xFF667781);

  // Dark Mode (WhatsApp Official Dark)
  static const Color darkScaffold = Color(0xFF0B141A);
  static const Color darkCard = Color(0xFF111B21);
  static const Color darkElevated = Color(0xFF202C33);
  static const Color darkBorder = Color(0xFF1F2C34);
  static const Color darkChatBg = Color(0xFF0B141A);
  static const Color darkOutgoingBubble = Color(0xFF005C4B);
  static const Color darkIncomingBubble = Color(0xFF202C33);
  static const Color darkSecondaryText = Color(0xFF8696A0);

  static const List<Color> _avatarColors = [
    Color(0xFF00A884),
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
      secondary: whatsappGreen,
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
        foregroundColor: Color(0xFF111B21),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: lightScaffold,
        indicatorColor: whatsappGreen.withValues(alpha: 0.18),
        elevation: 0,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? const Color(0xFF111B21) : lightSecondaryText,
          );
        }),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: whatsappGreen,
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
      primary: whatsappGreen,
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
        foregroundColor: Color(0xFFE9EDEF),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: darkScaffold,
        indicatorColor: whatsappGreen.withValues(alpha: 0.18),
        elevation: 0,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? const Color(0xFFE9EDEF) : darkSecondaryText,
          );
        }),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: whatsappGreen,
        foregroundColor: Color(0xFF0B141A),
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
          borderSide: const BorderSide(color: whatsappGreen, width: 1.2),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: darkBorder,
        thickness: 0.8,
      ),
    );
  }
}
