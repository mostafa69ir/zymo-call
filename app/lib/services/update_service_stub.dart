/// Native (Android / iOS) builds are updated by installing a new APK or app
/// version, so the web auto-update flow is a no-op here.
class UpdateService {
  UpdateService._();

  static bool get isSupported => false;

  static bool get hasPendingDeepLink => false;

  static Future<int?> fetchLatestBuildNumber() async => null;

  static Future<void> reloadToLatest() async {}
}
