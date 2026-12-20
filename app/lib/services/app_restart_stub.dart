import 'package:flutter/services.dart';

/// Android: starts the app again in a fresh process (MainActivity
/// `restartApp`), so nothing of the previous account stays in memory.
class AppRestart {
  AppRestart._();

  static const MethodChannel _channel = MethodChannel('com.example.zymo_call/ringtone');

  static Future<void> restart() async {
    try {
      await _channel.invokeMethod<void>('restartApp');
    } catch (_) {
      await SystemNavigator.pop();
    }
  }
}
