/// Central WebRTC and signaling configuration for call.zymoweb.com.
class WebRtcConfig {
  WebRtcConfig._();

  /// Signaling server & hosted Flutter Web domain.
  static const String signalingServerUrl = 'https://call.zymoweb.com';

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
