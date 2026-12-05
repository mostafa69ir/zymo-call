import 'package:flutter/foundation.dart' show kIsWeb;

/// Central WebRTC and signaling configuration for call.zymoweb.com.
class WebRtcConfig {
  WebRtcConfig._();

  /// Addresses of the same server, tried in this order by the apps. The
  /// main address works almost everywhere; in Iran it is blocked, and the
  /// mirror on the Hetzner server (web.zymoweb.com) is the one that works
  /// there (tested from Karaj on home and mobile internet).
  static const List<String> serverUrls = [
    'https://call.zymoweb.com',
    'https://web.zymoweb.com',
    'https://app.zymoweb.com',
  ];

  static int _server = 0;

  /// Signaling server. On the web this is the address the page was opened
  /// from, so each address talks to itself.
  static String get signalingServerUrl {
    if (kIsWeb) {
      final origin = Uri.base.origin;
      if (serverUrls.contains(origin)) return origin;
      return serverUrls.first;
    }
    return serverUrls[_server];
  }

  /// Native apps: move on to the next address.
  static void switchServer() => _server = (_server + 1) % serverUrls.length;

  /// Files on our server, rewritten to whichever address works here.
  static String? ownFileUrl(String? url) {
    if (url == null) return null;
    for (final base in serverUrls) {
      if (url.startsWith('$base/uploads/')) {
        return '$signalingServerUrl${url.substring(base.length)}';
      }
    }
    return null;
  }

  /// Base URL used when generating shareable room invite links.
  static const String webBaseUrl = 'https://web.zymoweb.com';

  /// Generates a direct shareable web link that auto-fills the room ID.
  static String shareableRoomUrl(String roomId) => '$webBaseUrl/?room=$roomId';

  /// Default fallback STUN servers (lean list avoids slow ICE timeouts on restricted networks).
  static const List<Map<String, dynamic>> iceServers = [
    {'urls': 'stun:stun.relay.metered.ca:80'},
    {'urls': 'stun:stun.cloudflare.com:3478'},
  ];

  /// Runtime STUN/TURN servers pushed dynamically by the signaling server.
  static List<Map<String, dynamic>>? _dynamicIceServers;

  static void updateIceServers(List<Map<String, dynamic>> servers) {
    if (servers.isNotEmpty) {
      _dynamicIceServers = servers;
    }
  }

  /// Active RTCPeerConnection configuration tuned for faster ICE gathering & stability.
  static Map<String, dynamic> get rtcConfiguration => {
        'iceServers': _dynamicIceServers ?? iceServers,
        'sdpSemantics': 'unified-plan',
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
        'iceCandidatePoolSize': 4,
      };

  /// Balanced mobile/web media constraints (480p @ 24fps stays smooth & low-latency over TURN).
  static const Map<String, dynamic> mediaConstraints = {
    'audio': {
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
    },
    'video': {
      'facingMode': 'user',
      'width': {'ideal': 640, 'max': 854},
      'height': {'ideal': 480, 'max': 480},
      'frameRate': {'ideal': 24, 'max': 24},
    },
  };
}
