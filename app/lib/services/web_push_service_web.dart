import 'dart:convert';
import 'dart:js_interop';

@JS('zymoWebPush.clearBadge')
external void _jsClearBadge();

@JS('zymoWebPush.isSupported')
external bool _jsIsSupported();

@JS('zymoWebPush.isIosBrowserNotInstalled')
external bool _jsIsIosBrowserNotInstalled();

@JS('zymoWebPush.getPermission')
external String _jsGetPermission();

@JS('zymoWebPush.getExistingSubscription')
external JSPromise<JSString> _jsGetExistingSubscription();

@JS('zymoWebPush.enableAndSubscribe')
external JSPromise<JSString> _jsEnableAndSubscribe();

/// Browser / iOS 16.4+ PWA Web Push controller backed by `web/web_push.js`.
class WebPushService {
  WebPushService._();

  /// The app is in front: clear the number on the app icon.
  static void clearBadge() {
    try {
      _jsClearBadge();
    } catch (_) {}
  }

  static bool get isSupported {
    try {
      return _jsIsSupported();
    } catch (_) {
      return false;
    }
  }

  static bool get isIosBrowserNotInstalled {
    try {
      return _jsIsIosBrowserNotInstalled();
    } catch (_) {
      return false;
    }
  }

  static String get permission {
    try {
      return _jsGetPermission();
    } catch (_) {
      return 'unsupported';
    }
  }

  static Future<Map<String, dynamic>?> getExistingSubscription() async {
    try {
      final raw = (await _jsGetExistingSubscription().toDart).toDart;
      if (raw.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> enableAndSubscribe() async {
    try {
      final raw = (await _jsEnableAndSubscribe().toDart).toDart;
      if (raw.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }
}
