import 'dart:js_interop';

@JS('zymoRingtone.startOutgoing')
external void _jsStartOutgoing();

@JS('zymoRingtone.startIncoming')
external void _jsStartIncoming();

@JS('zymoRingtone.stop')
external void _jsStop();

@JS('zymoRingtone.setKeepScreenOn')
external void _jsSetKeepScreenOn(bool enabled);

/// Web / Chromebook ringtone controller backed by Web Audio API (`web/ringtone.js`).
class RingtoneService {
  RingtoneService._();

  static void startOutgoingRingback() {
    try {
      _jsStartOutgoing();
    } catch (_) {}
  }

  static void startIncomingRingtone() {
    try {
      _jsStartIncoming();
    } catch (_) {}
  }

  static void stop() {
    try {
      _jsStop();
    } catch (_) {}
  }

  static void setKeepScreenOn(bool enabled) {
    try {
      _jsSetKeepScreenOn(enabled);
    } catch (_) {}
  }
}
