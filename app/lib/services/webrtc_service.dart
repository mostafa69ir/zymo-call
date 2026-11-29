import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../config/webrtc_config.dart';

enum CallConnectionState {
  initializing,
  waitingForPeer,
  connecting,
  connected,
  reconnecting,
  peerDisconnected,
  roomFull,
  error,
}

class MediaPermissionException implements Exception {
  MediaPermissionException(this.message, {this.isPermanentlyDenied = false});

  final String message;
  final bool isPermanentlyDenied;

  @override
  String toString() => message;
}

/// Manages local/remote media streams, video renderers, and RTCPeerConnection
/// lifecycle across Android, iOS, and Flutter Web.
class WebRtcService {
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  MediaStream? _localStream;
  MediaStream? _remoteStream;
  RTCPeerConnection? _peerConnection;

  final List<RTCIceCandidate> _pendingIceCandidates = [];
  bool _hasRemoteDescription = false;
  bool _isDisposed = false;

  bool _isMicMuted = false;
  bool _isCameraOff = false;
  bool _isFrontCamera = true;
  bool _isSpeakerOn = true;

  void Function(RTCIceCandidate candidate)? onLocalIceCandidate;
  void Function(CallConnectionState state)? onConnectionStateChanged;
  VoidCallback? onRemoteStreamChanged;
  VoidCallback? onIceRestartNeeded;

  bool get isMicMuted => _isMicMuted;
  bool get isCameraOff => _isCameraOff;
  bool get isFrontCamera => _isFrontCamera;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get hasRemoteVideo => remoteRenderer.srcObject != null;

  Future<void> initialize() async {
    await localRenderer.initialize();
    await remoteRenderer.initialize();
  }

  /// Requests Camera & Microphone permissions (or Microphone only for voice calls)
  /// and opens the local media stream.
  Future<void> openLocalMedia({bool isVideoCall = true}) async {
    _isCameraOff = !isVideoCall;
    _isSpeakerOn = isVideoCall;

    if (!kIsWeb) {
      final requested = isVideoCall
          ? [Permission.camera, Permission.microphone]
          : [Permission.microphone];
      final statuses = await requested.request();

      final micStatus = statuses[Permission.microphone];
      final cameraStatus = isVideoCall ? statuses[Permission.camera] : PermissionStatus.granted;

      if (cameraStatus?.isGranted != true || micStatus?.isGranted != true) {
        final permanentlyDenied = (cameraStatus?.isPermanentlyDenied ?? false) ||
            (micStatus?.isPermanentlyDenied ?? false);
        throw MediaPermissionException(
          permanentlyDenied
              ? '${isVideoCall ? 'Camera and microphone' : 'Microphone'} permissions are permanently denied. Please enable them in system settings.'
              : '${isVideoCall ? 'Camera and microphone' : 'Microphone'} permissions are required for this call.',
          isPermanentlyDenied: permanentlyDenied,
        );
      }
    }

    final constraints = isVideoCall
        ? WebRtcConfig.mediaConstraints
        : <String, dynamic>{
            'audio': WebRtcConfig.mediaConstraints['audio'],
            'video': false,
          };

    try {
      _localStream = await navigator.mediaDevices.getUserMedia(constraints);
      if (isVideoCall) {
        localRenderer.srcObject = _localStream;
      }

      if (!kIsWeb) {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      }
    } catch (e) {
      throw MediaPermissionException(
        kIsWeb
            ? 'Could not access ${isVideoCall ? 'camera/microphone' : 'microphone'}. Ensure you are using HTTPS (https://call.zymoweb.com) and granted browser permissions.'
            : 'Failed to open ${isVideoCall ? 'camera or microphone' : 'microphone'}: $e',
      );
    }
  }

  Future<void> _ensurePeerConnection() async {
    if (_peerConnection != null || _isDisposed) return;

    _hasRemoteDescription = false;
    _pendingIceCandidates.clear();

    final pc = await createPeerConnection(WebRtcConfig.rtcConfiguration);
    _peerConnection = pc;

    // Attach local audio & video tracks
    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
      }
    }

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (_isDisposed || candidate.candidate == null || candidate.candidate!.isEmpty) {
        return;
      }
      onLocalIceCandidate?.call(candidate);
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (_isDisposed) return;
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        remoteRenderer.srcObject = _remoteStream;
        onRemoteStreamChanged?.call();
      } else {
        // Fallback for browsers/engines that deliver tracks without a bound stream
        _attachOrphanRemoteTrack(event.track);
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (_isDisposed) return;
      debugPrint('[WebRTC] PeerConnection state: $state');
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          onConnectionStateChanged?.call(CallConnectionState.connecting);
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          onConnectionStateChanged?.call(CallConnectionState.connected);
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          onConnectionStateChanged?.call(CallConnectionState.reconnecting);
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          onConnectionStateChanged?.call(CallConnectionState.reconnecting);
          onIceRestartNeeded?.call();
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          onConnectionStateChanged?.call(CallConnectionState.peerDisconnected);
        case RTCPeerConnectionState.RTCPeerConnectionStateNew:
          break;
      }
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      if (_isDisposed) return;
      debugPrint('[WebRTC] ICE state: $state');
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        onConnectionStateChanged?.call(CallConnectionState.connected);
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateChecking) {
        onConnectionStateChanged?.call(CallConnectionState.connecting);
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        onConnectionStateChanged?.call(CallConnectionState.reconnecting);
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        onConnectionStateChanged?.call(CallConnectionState.reconnecting);
        onIceRestartNeeded?.call();
      }
    };
  }

  Future<void> _attachOrphanRemoteTrack(MediaStreamTrack track) async {
    _remoteStream ??= await createLocalMediaStream('remote_stream');
    await _remoteStream!.addTrack(track);
    remoteRenderer.srcObject = _remoteStream;
    onRemoteStreamChanged?.call();
  }

  /// Creates an SDP offer (called by the 2nd peer entering the room).
  Future<RTCSessionDescription> createOffer({bool isVideoCall = true}) async {
    await _ensurePeerConnection();
    final offer = await _peerConnection!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': isVideoCall,
    });
    await _peerConnection!.setLocalDescription(offer);
    return offer;
  }

  /// Triggers an in-place ICE restart offer to recover from transient network drops.
  Future<RTCSessionDescription?> createIceRestartOffer({
    bool isVideoCall = true,
  }) async {
    if (_peerConnection == null || _isDisposed) return null;
    final offer = await _peerConnection!.createOffer({
      'iceRestart': true,
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': isVideoCall,
    });
    await _peerConnection!.setLocalDescription(offer);
    return offer;
  }

  /// Processes an incoming SDP offer (initial or ICE restart) and returns the SDP answer.
  Future<RTCSessionDescription> handleOffer(
    Map<String, dynamic> data, {
    bool isVideoCall = true,
  }) async {
    await _ensurePeerConnection();

    final remoteDesc = RTCSessionDescription(
      data['sdp'] as String?,
      data['type'] as String? ?? 'offer',
    );
    await _peerConnection!.setRemoteDescription(remoteDesc);
    _hasRemoteDescription = true;
    await _flushPendingIceCandidates();

    final answer = await _peerConnection!.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': isVideoCall,
    });
    await _peerConnection!.setLocalDescription(answer);
    return answer;
  }

  /// Processes an incoming SDP answer.
  Future<void> handleAnswer(Map<String, dynamic> data) async {
    if (_peerConnection == null) return;
    final remoteDesc = RTCSessionDescription(
      data['sdp'] as String?,
      data['type'] as String? ?? 'answer',
    );
    await _peerConnection!.setRemoteDescription(remoteDesc);
    _hasRemoteDescription = true;
    await _flushPendingIceCandidates();
  }

  /// Adds a remote ICE candidate (or queues it until remote description is set).
  Future<void> addRemoteIceCandidate(Map<String, dynamic> data) async {
    final candidateStr = data['candidate'] as String?;
    if (candidateStr == null || candidateStr.isEmpty) return;

    final candidate = RTCIceCandidate(
      candidateStr,
      data['sdpMid'] as String?,
      (data['sdpMLineIndex'] as num?)?.toInt(),
    );

    if (_peerConnection == null || !_hasRemoteDescription) {
      _pendingIceCandidates.add(candidate);
      return;
    }

    await _peerConnection!.addCandidate(candidate);
  }

  Future<void> _flushPendingIceCandidates() async {
    if (_peerConnection == null || _pendingIceCandidates.isEmpty) return;
    final queued = List<RTCIceCandidate>.from(_pendingIceCandidates);
    _pendingIceCandidates.clear();
    for (final candidate in queued) {
      try {
        await _peerConnection!.addCandidate(candidate);
      } catch (e) {
        debugPrint('[WebRTC] Failed adding queued ICE candidate: $e');
      }
    }
  }

  /// Tears down only the active RTCPeerConnection when the remote peer leaves,
  /// keeping the local preview alive in case another peer joins.
  Future<void> resetPeerConnection() async {
    _hasRemoteDescription = false;
    _pendingIceCandidates.clear();

    if (_remoteStream != null) {
      for (final track in _remoteStream!.getTracks()) {
        await track.stop();
      }
      await _remoteStream!.dispose();
      _remoteStream = null;
    }

    remoteRenderer.srcObject = null;
    onRemoteStreamChanged?.call();

    if (_peerConnection != null) {
      await _peerConnection!.close();
      await _peerConnection!.dispose();
      _peerConnection = null;
    }
  }

  bool toggleMicrophone() {
    _isMicMuted = !_isMicMuted;
    final audioTracks = _localStream?.getAudioTracks() ?? [];
    for (final track in audioTracks) {
      track.enabled = !_isMicMuted;
    }
    return _isMicMuted;
  }

  bool toggleCamera() {
    _isCameraOff = !_isCameraOff;
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    for (final track in videoTracks) {
      track.enabled = !_isCameraOff;
    }
    return _isCameraOff;
  }

  Future<bool> switchCamera() async {
    if (kIsWeb) return _isFrontCamera;
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    if (videoTracks.isEmpty) return _isFrontCamera;
    await Helper.switchCamera(videoTracks.first);
    _isFrontCamera = !_isFrontCamera;
    return _isFrontCamera;
  }

  Future<bool> toggleSpeakerphone() async {
    if (kIsWeb) return _isSpeakerOn;
    _isSpeakerOn = !_isSpeakerOn;
    await Helper.setSpeakerphoneOn(_isSpeakerOn);
    return _isSpeakerOn;
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;

    await resetPeerConnection();

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await track.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
    }

    localRenderer.srcObject = null;
    await localRenderer.dispose();
    await remoteRenderer.dispose();
  }
}
