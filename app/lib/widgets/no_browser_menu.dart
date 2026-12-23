import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// On the web, right-click normally opens the browser's own menu (Back,
/// Reload, Save as…) on top of ours. While the mouse is over [child] that menu
/// is switched off, so only the app's menu shows; text boxes elsewhere keep it.
class NoBrowserMenu extends StatelessWidget {
  const NoBrowserMenu({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    return MouseRegion(
      onEnter: (_) => BrowserContextMenu.disableContextMenu(),
      onExit: (_) => BrowserContextMenu.enableContextMenu(),
      child: child,
    );
  }
}
