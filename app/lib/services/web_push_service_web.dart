import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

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

  static bool _watchingVisibility = false;

  /// The app is in front: clear the number on the app icon and ask the
  /// service worker (which keeps the count) to reset it. Done here in the app
  /// itself, because web_push.js alone did not do it on iPhone.
  static void clearBadge(String reason) {
    // Flutter's "resumed" does not always fire for an iPhone home-screen app,
    // so also watch the page becoming visible.
    if (!_watchingVisibility) {
      _watchingVisibility = true;
      try {
        final doc = globalContext['document'] as JSObject?;
        doc?.callMethod<JSAny?>(
          'addEventListener'.toJS,
          'visibilitychange'.toJS,
          ((JSAny? _) {
            if ((doc['visibilityState'] as JSString?)?.toDart == 'visible') clearBadge('visible');
          }).toJS,
        );
      } catch (_) {}
    }
    try {
      final nav = globalContext['navigator'] as JSObject?;
      if (nav == null) return;
      if (nav.has('setAppBadge')) {
        nav.callMethod<JSPromise<JSAny?>>('setAppBadge'.toJS, 0.toJS).toDart.then((_) {}, onError: (Object _) {});
      }
      // On iPhone the worker often does not "control" the page, and at app
      // start it is not active yet: `ready` waits for it.
      final sw = nav.has('serviceWorker') ? nav['serviceWorker'] as JSObject? : null;
      if (sw != null) {
        (sw['ready'] as JSPromise<JSAny?>).toDart.then((regAny) {
          final reg = regAny as JSObject?;
          final worker = (reg?['active'] ?? reg?['waiting'] ?? reg?['installing']) as JSObject?;
          worker?.callMethod<JSAny?>('postMessage'.toJS, {'type': 'zymo-clear-badge'}.jsify());
        }, onError: (Object _) {});
      }
    } catch (_) {}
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
