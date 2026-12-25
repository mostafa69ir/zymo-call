import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_restart.dart';
import 'keep_alive_service.dart';
import 'push_callkit_service.dart';
import 'signaling_service.dart';

/// Logs this device out of its Personal ID so another ID can be used.
///
/// The server forgets this device's push tokens for the ID (so its calls no
/// longer ring here) but keeps the ID and its recovery backup: the ID can be
/// used again on any device with its recovery code. Everything the app keeps
/// on this device (chats, contacts, call history, encryption keys) is
/// deleted, then the app starts again at the "choose your ID" screen.
class LogoutService {
  LogoutService._();

  static Future<void> logout() async {
    await SignalingService.instance.logout();
    await KeepAliveService.stopCall();
    await KeepAliveService.stop();
    if (!kIsWeb) await PushCallKitService.instance.endAllCalls();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await AppRestart.restart();
  }

  /// After the account was deleted on the server: wipe this device and start
  /// over at the "choose your ID" screen (no server call; the ID is gone).
  static Future<void> wipeAndRestart() async {
    await SignalingService.instance.logout();
    await KeepAliveService.stopCall();
    await KeepAliveService.stop();
    if (!kIsWeb) await PushCallKitService.instance.endAllCalls();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await AppRestart.restart();
  }
}
