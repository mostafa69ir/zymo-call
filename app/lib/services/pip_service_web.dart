import 'dart:js_interop';

@JS('zymoPip.supported')
external bool _supported();

@JS('zymoPip.arm')
external bool _arm(String streamId);

@JS('zymoPip.start')
external bool _start(String streamId);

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
  static void arm(String? streamId) {
    if (streamId == null) return;
    try {
      _arm(streamId);
    } catch (_) {}
  }

  /// Starts picture-in-picture now (call from a button tap).
  static bool start(String? streamId) {
    if (streamId == null) return false;
    try {
      return _start(streamId);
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
