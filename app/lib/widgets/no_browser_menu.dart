import 'package:flutter/widgets.dart';

/// Marks areas with the app's own right-click menu. The browser's menu is
/// switched off for the whole web app in main(), so this only passes [child]
/// through (switching it per area raced between list items).
class NoBrowserMenu extends StatelessWidget {
  const NoBrowserMenu({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
