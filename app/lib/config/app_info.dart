/// Application metadata displayed in the About screen and headers.
class AppInfo {
  AppInfo._();

  static const String appName = 'Zymo Call';
  static const String version = '2.16.10';
  static const String buildNumber = '56';
  static const String fullVersion = 'v$version ($buildNumber)';
  static const String developerNameFa = 'مصطفی خادم حسینی';
  static const String developerNameEn = 'Mostafa Khadem Hosseini';
  static const String website = 'https://zymoweb.com';
  static const String callPortal = 'https://web.zymoweb.com';
  static const String email = 'info@zymoweb.com';
  static const String sourceCode = 'https://github.com/mostafa69ir/zymo-call';
  static const String license = 'GNU AGPL v3.0 or later';

  /// Rules users accept before using the app, privacy policy, and the page
  /// for deleting an account without the app (Google Play requirements).
  static const String termsUrl = 'https://zymoweb.com/zymo-call/terms/';
  static const String privacyUrl = 'https://zymoweb.com/zymo-call/privacy/';
  static const String deleteAccountUrl = 'https://zymoweb.com/zymo-call/delete-account/';

  /// Where this build is distributed. Google Play builds are made with
  /// `--dart-define=STORE=play` (release-play.ps1); everything else is the
  /// APK from zymoweb.com. Play builds never point users at an APK: Google
  /// Play delivers their updates.
  static const String store = String.fromEnvironment('STORE');
  static const bool isPlayBuild = store == 'play';
  static const String playStoreUrl =
      'https://play.google.com/store/apps/details?id=com.zymoweb.zymocall';
}
