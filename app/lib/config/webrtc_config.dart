import 'package:flutter/foundation.dart' show kIsWeb;

/// Central WebRTC and signaling configuration for call.zymoweb.com.
class WebRtcConfig {
  WebRtcConfig._();

  /// Main server and the mirror for networks that block it (e.g. some
  /// mobile operators in Iran). The mirror forwards to the same server.
  static const String primaryServerUrl = 'https://call.zymoweb.com';
  static const String mirrorServerUrl = 'https://ir.zymoweb.com';

  static bool _useMirror = false;

  /// Signaling server. On the web this is the address the page was opened
  /// from, so the mirror site talks to the mirror.
  static String get signalingServerUrl {
    if (kIsWeb) {
      final origin = Uri.base.origin;
      if (origin == mirrorServerUrl || origin == primaryServerUrl) return origin;
      return primaryServerUrl;
    }
    return _useMirror ? mirrorServerUrl : primaryServerUrl;
  }

  /// Native apps: switch between the main server and the mirror.
  static void switchServer() => _useMirror = !_useMirror;

  /// Files on our server, rewritten to whichever address works here.
  static String? ownFileUrl(String? url) {
    if (url == null) return null;
    for (final base in [primaryServerUrl, mirrorServerUrl]) {
      if (url.startsWith('$base/uploads/')) {
        return '$signalingServerUrl${url.substring(base.length)}';
      }
    }
    return null;
  }

  /// Base URL used when generating shareable room invite links.
  static const String webBaseUrl = 'https://call.zymoweb.com';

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
