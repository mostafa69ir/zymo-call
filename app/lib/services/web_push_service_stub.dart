/// Non-web stub for [WebPushService].
/// Mobile platforms use FCM (Android) and APNs PushKit (iOS) instead of Web Push.
class WebPushService {
  WebPushService._();

  static void clearBadge(String reason) {}

  static bool get isSupported => false;

  static bool get isIosBrowserNotInstalled => false;

  static String get permission => 'unsupported';

  static Future<Map<String, dynamic>?> getExistingSubscription() async => null;

  static Future<Map<String, dynamic>?> enableAndSubscribe() async => null;
}
