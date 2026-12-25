import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../config/app_info.dart';
import '../config/webrtc_config.dart';

/// Latest native release, as published in `web/app-version.json`.
class NativeRelease {
  const NativeRelease({
    required this.build,
    required this.version,
    required this.url,
    required this.notes,
  });

  final int build;
  final String version;
  final String url;
  final String notes;
}

/// Tells installed Android / iOS apps when a newer build has been published.
///
/// Native apps can't update themselves from our server, so we only point the
/// user at the download (APK for Android, TestFlight/App Store link for iOS).
class NativeUpdateService {
  NativeUpdateService._();

  static String get _manifestUrl => '${WebRtcConfig.signalingServerUrl}/app-version.json';

  static String? get _platformKey {
    if (kIsWeb) return null;
    // Google Play updates Play installs itself; they must not download APKs.
    if (AppInfo.isPlayBuild) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.iOS:
        return 'ios';
      default:
        return null;
    }
  }

  static bool get isSupported => _platformKey != null;

  /// The published release for this platform, or null if none / unreachable.
  static Future<NativeRelease?> fetchLatest() async {
    final key = _platformKey;
    if (key == null) return null;
    try {
      final uri = Uri.parse(_manifestUrl).replace(
        queryParameters: {'t': DateTime.now().millisecondsSinceEpoch.toString()},
      );
      final response = await http
          .get(uri, headers: {'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map || data[key] is! Map) return null;
      final entry = data[key] as Map;
      final build = int.tryParse('${entry['build']}') ?? 0;
      final url = '${entry['url'] ?? ''}'.trim();
      if (build <= 0 || !url.startsWith('https://')) return null;
      return NativeRelease(
        build: build,
        version: '${entry['version'] ?? ''}'.trim(),
        url: url,
        notes: '${entry['notes'] ?? ''}'.trim(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Opens the download link in the browser / store.
  static Future<bool> openDownload(String url) async {
    try {
      return await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
