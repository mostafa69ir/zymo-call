import 'dart:js_interop';

@JS('window.location.replace')
external void _replace(String url);

/// Web: loads the app again from its start page, so nothing of the previous
/// account stays in memory.
class AppRestart {
  AppRestart._();

  static Future<void> restart() async {
    _replace('/');
  }
}
