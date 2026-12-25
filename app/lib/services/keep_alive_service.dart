import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_info.dart';

/// Android only: keeps Zymo Call connected to our own server while it is in
/// the background, so calls ring even where Google push (FCM) is blocked,
/// e.g. in Iran. Backed by `KeepAliveService.kt` (a quiet ongoing
/// notification, "Ready for calls").
class KeepAliveService {
  KeepAliveService._();

  static const MethodChannel _channel = MethodChannel('com.example.zymo_call/ringtone');
  static const String _askedBatteryKey = 'keepalive_asked_battery_v1';

  static bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The always-on connection and the battery request exist only in the
  /// website APK. Google Play builds have no KeepAliveService (see
  /// android/app/src/play/AndroidManifest.xml) and ring through FCM.
  static bool get _keepAliveAvailable => isSupported && !AppInfo.isPlayBuild;

  static Future<void> start() async {
    if (!_keepAliveAvailable) return;
    try {
      await _channel.invokeMethod<void>('startKeepAlive');
    } catch (e) {
      debugPrint('[KeepAlive] Could not start: $e');
    }
  }

  static Future<void> stop() async {
    if (!_keepAliveAvailable) return;
    try {
      await _channel.invokeMethod<void>('stopKeepAlive');
    } catch (_) {}
  }

  /// While a call is in progress: an ongoing "Call in progress" notification
  /// (`CallService.kt`) that lets the microphone and camera keep working
  /// when the user switches to another app.
  static Future<void> startCall({required bool isVideo}) async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>('startCallService', isVideo);
    } catch (e) {
      debugPrint('[CallService] Could not start: $e');
    }
  }

  static Future<void> stopCall() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>('stopCallService');
    } catch (_) {}
  }

  /// True once: the phone limits Zymo Call in the background and we have not
  /// asked the user about it yet.
  static Future<bool> shouldAskBatteryExemption() async {
    if (!_keepAliveAvailable) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_askedBatteryKey) ?? false) return false;
      final optimized = await _channel.invokeMethod<bool>('isBatteryOptimized') ?? false;
      return optimized;
    } catch (_) {
      return false;
    }
  }

  static Future<void> askBatteryExemption() async {
    if (!_keepAliveAvailable) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_askedBatteryKey, true);
      await _channel.invokeMethod<void>('askBatteryExemption');
    } catch (_) {}
  }

  static Future<void> skipBatteryExemption() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_askedBatteryKey, true);
  }
}
