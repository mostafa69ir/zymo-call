import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config/webrtc_config.dart';
import 'signaling_service.dart';

/// Title, text and picture of a web page, shown above a message that holds a
/// link (like WhatsApp). The sender's app asks our server for it once and puts
/// it inside the encrypted message, so the receiver never contacts the site.
class LinkPreviewData {
  const LinkPreviewData({
    required this.url,
    required this.title,
    this.description = '',
    this.siteName = '',
    this.imagePath,
  });

  final String url;
  final String title;
  final String description;
  final String siteName;

  /// Path of the picture on our server (/api/link-preview/image?...), or null.
  final String? imagePath;

  String? get imageUrl => imagePath == null ? null : '${WebRtcConfig.signalingServerUrl}$imagePath';

  static String _clip(Object? v, int max) {
    final s = (v ?? '').toString().trim();
    return s.length > max ? s.substring(0, max) : s;
  }

  /// Only our own server's picture addresses are accepted from a message.
  static String? _safeImagePath(Object? v) {
    final s = (v ?? '').toString();
    return s.startsWith('/api/link-preview/image?') && s.length < 3000 ? s : null;
  }

  static LinkPreviewData? fromMap(Map<String, dynamic>? m) {
    if (m == null) return null;
    final url = _clip(m['u'], 2000);
    final title = _clip(m['t'], 200);
    final uri = Uri.tryParse(url);
    if (title.isEmpty || uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) return null;
    return LinkPreviewData(
      url: url,
      title: title,
      description: _clip(m['d'], 300),
      siteName: _clip(m['s'], 80),
      imagePath: _safeImagePath(m['i']),
    );
  }

  Map<String, dynamic> toMap() => {
        'u': url,
        't': title,
        if (description.isNotEmpty) 'd': description,
        if (siteName.isNotEmpty) 's': siteName,
        if (imagePath != null) 'i': imagePath,
      };
}

class LinkPreviewService {
  LinkPreviewService._();
  static final LinkPreviewService instance = LinkPreviewService._();

  final Map<String, LinkPreviewData?> _cache = {};

  static final RegExp _urlPattern = RegExp(
    r'''((?:https?://|www\.)[^\s<>"'“”]+)''',
    caseSensitive: false,
  );

  /// Every link in [text] with where it starts and ends (for tappable text).
  static List<({int start, int end, String url})> findLinks(String text) {
    final out = <({int start, int end, String url})>[];
    for (final m in _urlPattern.allMatches(text)) {
      var raw = m.group(0)!;
      // Trailing punctuation is usually not part of the link.
      while (raw.isNotEmpty && '.,!?;:)]}»'.contains(raw[raw.length - 1])) {
        raw = raw.substring(0, raw.length - 1);
      }
      if (raw.length < 5) continue;
      final url = raw.toLowerCase().startsWith('www.') ? 'https://$raw' : raw;
      out.add((start: m.start, end: m.start + raw.length, url: url));
    }
    return out;
  }

  /// The first link in [text], or null.
  static String? firstUrl(String text) {
    final links = findLinks(text);
    return links.isEmpty ? null : links.first.url;
  }

  /// Asks our server for the page's preview; null when there is none.
  Future<LinkPreviewData?> fetch(String url) async {
    if (_cache.containsKey(url)) return _cache[url];
    try {
      final headers = await SignalingService.instance.authHeaders();
      final response = await http
          .post(
            Uri.parse('${WebRtcConfig.signalingServerUrl}/api/link-preview'),
            headers: {'Content-Type': 'application/json', ...headers},
            body: jsonEncode({'url': url}),
          )
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) return null;
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      if (json['ok'] != true) {
        _cache[url] = null;
        return null;
      }
      final data = LinkPreviewData.fromMap({
        'u': url,
        't': json['title'],
        'd': json['description'],
        's': json['siteName'],
        'i': json['image'],
      });
      _cache[url] = data;
      return data;
    } catch (_) {
      return null;
    }
  }
}
