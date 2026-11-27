/// Central WebRTC and signaling configuration for call.zymoweb.com.
class WebRtcConfig {
  WebRtcConfig._();

  /// Signaling server & hosted Flutter Web domain.
  static const String signalingServerUrl = 'https://call.zymoweb.com';

  /// Base URL used when generating shareable room invite links.
  static const String webBaseUrl = 'https://call.zymoweb.com';

  /// Generates a direct shareable web link that auto-fills the room ID.
  static String shareableRoomUrl(String roomId) => '$webBaseUrl/?room=$roomId';

  /// Google public STUN servers for NAT traversal.
  static const List<Map<String, dynamic>> iceServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
  ];

  /// RTCPeerConnection configuration.
  static const Map<String, dynamic> rtcConfiguration = {
    'iceServers': iceServers,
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
