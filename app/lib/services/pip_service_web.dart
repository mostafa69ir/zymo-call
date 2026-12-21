import 'dart:js_interop';

@JS('zymoPip.supported')
external bool _supported();

@JS('zymoPip.arm')
external bool _arm(JSArray<JSString> ids);

@JS('zymoPip.start')
external bool _start(JSArray<JSString> ids);

@JS('zymoPip.stop')
external void _stop();

/// Picture-in-picture for the other person's video in a web video call
/// (`web/pip.js`), so an iPhone user who switches to another app has a
/// floating window to tap to come back.
class PipService {
  PipService._();

  static bool get isSupported {
    try {
      return _supported();
    } catch (_) {
      return false;
    }
  }

  /// Lets the browser start picture-in-picture by itself when the app is left.
  static void arm(List<String> ids) {
    try {
      _arm(ids.map((e) => e.toJS).toList().toJS);
    } catch (_) {}
  }

  /// Starts picture-in-picture now (call from a button tap). [ids]: the
  /// remote stream id and its video track ids.
  static bool start(List<String> ids) {
    try {
      return _start(ids.map((e) => e.toJS).toList().toJS);
    } catch (_) {
      return false;
    }
  }

  static void stop() {
    try {
      _stop();
    } catch (_) {}
  }
}
