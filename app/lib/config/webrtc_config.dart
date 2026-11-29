/// Central WebRTC and signaling configuration for call.zymoweb.com.
class WebRtcConfig {
  WebRtcConfig._();

  /// Signaling server & hosted Flutter Web domain.
  static const String signalingServerUrl = 'https://call.zymoweb.com';

  /// Base URL used when generating shareable room invite links.
  static const String webBaseUrl = 'https://call.zymoweb.com';

  /// Generates a direct shareable web link that auto-fills the room ID.
  static String shareableRoomUrl(String roomId) => '$webBaseUrl/?room=$roomId';

  /// Default fallback STUN servers (includes non-Google & port-443 STUN for restricted networks).
  static const List<Map<String, dynamic>> iceServers = [
    {'urls': 'stun:stun.cloudflare.com:3478'},
    {'urls': 'stun:stun.nextcloud.com:443'},
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
  ];

  /// Runtime STUN/TURN servers pushed dynamically by the signaling server.
  static List<Map<String, dynamic>>? _dynamicIceServers;

  static void updateIceServers(List<Map<String, dynamic>> servers) {
    if (servers.isNotEmpty) {
      _dynamicIceServers = servers;
    }
  }

  /// Active RTCPeerConnection configuration (uses server-provided TURN/STUN when available).
  static Map<String, dynamic> get rtcConfiguration => {
        'iceServers': _dynamicIceServers ?? iceServers,
        'sdpSemantics': 'unified-plan',
      };

  /// Default getUserMedia constraints compatible with Android, iOS, and Web.
  static const Map<String, dynamic> mediaConstraints = {
    'audio': {
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
    },
    'video': {
      'facingMode': 'user',
      'width': {'ideal': 1280},
      'height': {'ideal': 720},
      'frameRate': {'ideal': 30},
    },
  };
}
