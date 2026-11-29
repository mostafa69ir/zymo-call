import 'package:flutter/material.dart';

/// Modern minimal WhatsApp-inspired color system & ThemeData for Zymo Call.
class AppTheme {
  AppTheme._();

  // Brand Emerald / Teal palette
  static const Color emerald = Color(0xFF00A884);
  static const Color emeraldDark = Color(0xFF008069);
  static const Color emeraldSoft = Color(0xFF00C29A);

  // Light surfaces
  static const Color lightScaffold = Color(0xFFF6F7F9);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightBorder = Color(0xFFE7ECEF);
  static const Color lightChatBg = Color(0xFFEFEAE2);
  static const Color lightOutgoingBubble = Color(0xFFD9FDD3);
  static const Color lightIncomingBubble = Color(0xFFFFFFFF);

  // Dark surfaces (WhatsApp Dark Minimal)
  static const Color darkScaffold = Color(0xFF0B141A);
  static const Color darkCard = Color(0xFF111B21);
  static const Color darkElevated = Color(0xFF202C33);
  static const Color darkBorder = Color(0xFF222E35);
  static const Color darkChatBg = Color(0xFF0B141A);
  static const Color darkOutgoingBubble = Color(0xFF005C4B);
  static const Color darkIncomingBubble = Color(0xFF202C33);

  static const List<Color> _avatarColors = [
    Color(0xFF00A884),
    Color(0xFF0284C7),
    Color(0xFF7C3AED),
    Color(0xFFD97706),
    Color(0xFFE11D48),
    Color(0xFF0D9488),
    Color(0xFF4F46E5),
  ];

  /// Deterministic soft accent color for a peer Personal ID avatar.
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
      secondary: emeraldDark,
      surface: lightCard,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: lightScaffold,
      appBarTheme: const AppBarTheme(
        backgroundColor: lightCard,
        foregroundColor: Color(0xFF111B21),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: lightCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: lightBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFFF0F2F5),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: emerald, width: 1.5),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: lightBorder,
        thickness: 1,
      ),
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: emerald,
      brightness: Brightness.dark,
      primary: emerald,
      secondary: emeraldSoft,
      surface: darkCard,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: darkScaffold,
      appBarTheme: const AppBarTheme(
        backgroundColor: darkCard,
        foregroundColor: Color(0xFFE9EDEF),
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: darkCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: darkBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: darkElevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: emerald, width: 1.5),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: darkBorder,
        thickness: 1,
      ),
    );
  }
}
