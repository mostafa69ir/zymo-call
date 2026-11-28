import 'package:flutter/services.dart';

/// Native mobile/Chromebook (Android) ringtone controller backed by
/// `MainActivity.kt`'s AudioTrack MethodChannel.
class RingtoneService {
  RingtoneService._();

  static const MethodChannel _channel = MethodChannel(
    'com.example.zymo_call/ringtone',
  );

  static void startOutgoingRingback() {
    _channel.invokeMethod<void>('startOutgoing').catchError((_) {});
  }

  static void startIncomingRingtone() {
    _channel.invokeMethod<void>('startIncoming').catchError((_) {});
  }

  static void stop() {
    _channel.invokeMethod<void>('stop').catchError((_) {});
  }

  static void setKeepScreenOn(bool enabled) {
    _channel.invokeMethod<void>('setKeepScreenOn', enabled).catchError((_) {});
  }
}
