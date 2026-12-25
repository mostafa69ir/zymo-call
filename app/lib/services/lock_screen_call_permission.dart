import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Android 14+: showing an incoming call over the lock screen needs the
/// "full-screen notifications" permission, which the system may turn off for
/// apps not installed from Google Play. Without it the phone rings but the
/// call screen does not appear while the phone is locked.
class LockScreenCallPermission {
  LockScreenCallPermission._();

  static const _askedKey = 'zymo_full_screen_intent_asked_ms';
  static const _askAgainAfter = Duration(days: 7);

  /// Explains and opens the system setting when the permission is off.
  /// Asks at most once a week.
  static Future<void> askIfNeeded(BuildContext context) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final allowed = await FlutterCallkitIncoming.canUseFullScreenIntent();
      if (allowed == true) return;
    } catch (_) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_askedKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - last < _askAgainAfter.inMilliseconds) return;
    await prefs.setInt(_askedKey, now);
    if (!context.mounted) return;

    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.phone_locked_rounded),
        title: const Text('Show calls on the lock screen'),
        content: const Text(
          'To see who is calling and answer while your phone is locked, allow '
          '"Full-screen notifications" for Zymo Call on the next screen.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Open settings')),
        ],
      ),
    );
    if (open == true) {
      try {
        await FlutterCallkitIncoming.requestFullIntentPermission();
      } catch (_) {}
    }
  }
}
