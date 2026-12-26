import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:http/http.dart' as http;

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

  static DateTime? _lastBadgeLog;

  /// Temporary: badge diagnostics to the admin page's Server log.
  static void _badgeLog(String msg) {
    try {
      http.post(
        Uri.base.resolve('/api/client-log'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'tag': 'badge-app', 'msg': msg}),
      );
    } catch (_) {}
  }

  /// The app is in front: clear the number on the app icon. Done here in the
  /// app itself (not only in web_push.js): set the badge to 0 and ask the
  /// service worker to reset its count.
  static bool _watchingVisibility = false;

  static void clearBadge(String reason) {
    // The app's own "resumed" event does not always fire for an iPhone
    // home-screen app, so also watch the page becoming visible.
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
    final now = DateTime.now();
    final log = _lastBadgeLog == null || now.difference(_lastBadgeLog!).inSeconds >= 2;
    if (log) _lastBadgeLog = now;
    try {
      final nav = globalContext['navigator'] as JSObject?;
      if (nav == null) return;
      if (nav.has('setAppBadge')) {
        final promise = nav.callMethod<JSPromise<JSAny?>>('setAppBadge'.toJS, 0.toJS);
        promise.toDart.then(
          (_) {
            if (log) _badgeLog('$reason: app setAppBadge(0) ok');
          },
          onError: (Object e) {
            if (log) _badgeLog('$reason: app setAppBadge(0) failed $e');
          },
        );
      } else if (log) {
        _badgeLog('$reason: no setAppBadge in this browser');
      }
      // The worker keeps the count. On iPhone it often does not "control" the
      // page, so reach it through its registration instead.
      final sw = nav.has('serviceWorker') ? nav['serviceWorker'] as JSObject? : null;
      if (sw != null) {
        // `ready` waits until the worker is registered and active (at app start
        // it is not yet; getRegistration then returned nothing).
        final regPromise = sw['ready'] as JSPromise<JSAny?>;
        regPromise.toDart.then((regAny) {
          final reg = regAny as JSObject?;
          final worker = (reg?['active'] ?? reg?['waiting'] ?? reg?['installing']) as JSObject?;
          if (worker == null) {
            if (log) _badgeLog('$reason: no service worker registration');
            return;
          }
          worker.callMethod<JSAny?>('postMessage'.toJS, {'type': 'zymo-clear-badge'}.jsify());
          if (log) _badgeLog('$reason: message to worker sent');
        }, onError: (Object e) {
          if (log) _badgeLog('$reason: getRegistration failed $e');
        });
      }
    } catch (e) {
      if (log) _badgeLog('$reason: error $e');
    }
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
