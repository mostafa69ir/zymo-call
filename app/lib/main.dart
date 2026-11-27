import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ZymoCallApp());
}

class ZymoCallApp extends StatefulWidget {
  const ZymoCallApp({super.key});

  @override
  State<ZymoCallApp> createState() => _ZymoCallAppState();
}

class _ZymoCallAppState extends State<ZymoCallApp> {
  ThemeMode _themeMode = ThemeMode.system;

  String? get _initialRoomId {
    if (!kIsWeb) return null;
    final room = Uri.base.queryParameters['room']?.trim();
    if (room == null || room.isEmpty) return null;
    final digitsOnly = room.replaceAll(RegExp(r'[^0-9]'), '');
    return digitsOnly.length == 6 ? digitsOnly : null;
  }

  void _toggleThemeMode() {
    setState(() {
      if (_themeMode == ThemeMode.dark) {
        _themeMode = ThemeMode.light;
      } else {
        _themeMode = ThemeMode.dark;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF4F46E5);

    return MaterialApp(
      title: 'Zymo Call',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.dark,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      home: HomeScreen(
        initialRoomId: _initialRoomId,
        themeMode: _themeMode,
        onToggleTheme: _toggleThemeMode,
      ),
    );
  }
}
