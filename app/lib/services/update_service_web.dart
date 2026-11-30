import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;

@JS('zymoUpdate.reloadToLatest')
external JSPromise<JSAny?> _jsReloadToLatest();

@JS('zymoUpdate.hasDeepLink')
external bool _jsHasDeepLink();

/// Web / PWA updater backed by `web/update.js`.
///
/// Installed PWAs (especially on iOS) can keep running an old `main.dart.js`
/// for a long time. We compare our build number with the server's
/// `version.json` and, when it is newer, force-refresh the cached files and
/// reload the page.
class UpdateService {
  UpdateService._();

  static bool get isSupported => true;

  /// True when the page was opened to join a call (`?room=...`), e.g. from a
  /// call notification. We never auto-reload in that case.
  static bool get hasPendingDeepLink {
    try {
      return _jsHasDeepLink();
    } catch (_) {
      return false;
    }
  }

  /// Build number currently deployed on the server, or null if unknown.
  static Future<int?> fetchLatestBuildNumber() async {
    try {
      final uri = Uri.base.resolve('/version.json').replace(
        queryParameters: {'t': DateTime.now().millisecondsSinceEpoch.toString()},
      );
      final response = await http
          .get(uri, headers: {'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      return int.tryParse('${data['build_number']}');
    } catch (_) {
      return null;
    }
  }

  /// Re-downloads the app files (bypassing the browser cache) and reloads.
  static Future<void> reloadToLatest() async {
    try {
      await _jsReloadToLatest().toDart;
    } catch (_) {}
  }
}
