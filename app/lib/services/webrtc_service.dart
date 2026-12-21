import 'dart:async';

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
        _isFrontCamera = true;
        await _findCameras();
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
          _scheduleMicChecks();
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

  // ---- Microphone check ------------------------------------------------------
  // Seen on iPhone web: at the first connection the other side heard nothing
  // from us, and calling again fixed it. The browser had given us a
  // microphone track that stays silent ("muted" by the system) or sends
  // nothing. A few seconds after connecting we check, and if so we open the
  // microphone again and hand the new track to the call.
  Timer? _micTimer;
  static bool get _isIosWeb => kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  int _micChecks = 0;
  int _micFixes = 0;
  num? _lastAudioPackets;

  void _scheduleMicChecks() {
    _micTimer?.cancel();
    _micChecks = 0;
    _lastAudioPackets = null;
    _micTimer = Timer.periodic(const Duration(seconds: 2), (_) => _checkMicrophone());
  }

  Future<void> _checkMicrophone() async {
    if (_isDisposed || _peerConnection == null || ++_micChecks > 6) {
      _micTimer?.cancel();
      return;
    }
    final track = _localStream?.getAudioTracks().firstOrNull;
    var broken = track == null;
    // On the web `muted` means the system is not giving us any sound (the
    // user's own mute button only sets `enabled`).
    if (!broken && kIsWeb && track.muted == true) broken = true;
    if (!broken && !_isMicMuted) {
      final sent = await _audioPacketsSent();
      // Connected for a while but not one audio packet went out.
      if (sent != null) {
        if (_micChecks >= 2 && sent == 0) broken = true;
        if (_lastAudioPackets != null && sent == _lastAudioPackets && _micChecks >= 3) broken = true;
        _lastAudioPackets = sent;
      }
    }
    // iPhone web app: every new microphone request shows the "allow
    // microphone" prompt again in the middle of the call, and Safari's
    // statistics there are not reliable enough to judge the microphone.
    if (broken && _isIosWeb) {
      debugPrint('[WebRTC] microphone looks silent, not reopening it on iPhone web');
      broken = false;
    }
    if (broken && _micFixes < 2) {
      _micFixes++;
      debugPrint('[WebRTC] microphone sends nothing: opening it again');
      await refreshMicrophone();
      _lastAudioPackets = null;
    }
  }

  Future<num?> _audioPacketsSent() async {
    try {
      final senders = await _peerConnection!.getSenders();
      final audio = senders.where((s) => s.track?.kind == 'audio').firstOrNull;
      if (audio == null) return null;
      final reports = await audio.getStats();
      for (final r in reports) {
        if (r.type == 'outbound-rtp') {
          final v = r.values['packetsSent'];
          if (v is num) return v;
          if (v is String) return num.tryParse(v);
        }
      }
    } catch (_) {}
    return null;
  }

  /// Opens the microphone again and puts the new track in the call.
  Future<void> refreshMicrophone() async {
    final stream = _localStream;
    if (stream == null || _isDisposed) return;
    try {
      final fresh = await navigator.mediaDevices.getUserMedia({
        'audio': WebRtcConfig.mediaConstraints['audio'],
        'video': false,
      });
      final track = fresh.getAudioTracks().first;
      track.enabled = !_isMicMuted;
      final pc = _peerConnection;
      if (pc != null) {
        for (final sender in await pc.getSenders()) {
          if (sender.track?.kind == 'audio') await sender.replaceTrack(track);
        }
      }
      for (final old in stream.getAudioTracks()) {
        await stream.removeTrack(old);
        await old.stop();
      }
      await stream.addTrack(track);
    } catch (e) {
      debugPrint('[WebRTC] could not reopen the microphone: $e');
    }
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

  /// Cameras found after permission was given (labels are only filled in
  /// then). Empty until a video call has started.
  List<MediaDeviceInfo> _cameras = const [];
  String? _cameraId;
  bool _switching = false;

  // ---- Zoom (back camera) ---------------------------------------------------
  static const double maxZoom = 4.0;
  double _zoom = 1.0;
  bool _zoomFailed = false;
  bool _zoomBusy = false;
  double? _zoomNext;

  /// Current zoom of the back camera (1.0 = no zoom).
  double get zoom => _zoom;

  /// Zoom is offered for the back camera only, while the camera is on.
  bool get canZoom => !_isFrontCamera && !_isCameraOff && !_zoomFailed && _localStream != null;

  /// Zooms the back camera. Calls that come in while one is running are
  /// merged, so a pinch does not queue up dozens of camera commands.
  Future<void> setZoom(double level) async {
    if (!canZoom) return;
    _zoomNext = level.clamp(1.0, maxZoom).toDouble();
    _zoom = _zoomNext!; // the controls show the new value at once
    if (_zoomBusy) return;
    _zoomBusy = true;
    try {
      while (_zoomNext != null) {
        final z = _zoomNext!;
        _zoomNext = null;
        final track = _localStream?.getVideoTracks().firstOrNull;
        if (track == null) return;
        if (kIsWeb) {
          await track.applyConstraints({
            'advanced': [
              {'zoom': z},
            ],
          });
        } else {
          await Helper.setZoom(track, z);
        }
        _zoom = z;
      }
    } catch (_) {
      // This camera or browser cannot zoom: hide the zoom controls.
      _zoomFailed = true;
      _zoomNext = null;
    } finally {
      _zoomBusy = false;
    }
  }

  /// True when this device has more than one camera (front and back).
  bool get canSwitchCamera => _cameras.length > 1;

  Future<void> _findCameras() async {
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      _cameras = devices.where((d) => d.kind == 'videoinput').toList();
      final track = _localStream?.getVideoTracks().firstOrNull;
      final id = track?.getSettings()['deviceId'];
      // Some devices don't report which camera is open: then it is the first
      // one facing the way we asked for (front at the start of a call).
      _cameraId = id is String && id.isNotEmpty
          ? id
          : _cameras
              .firstWhere((c) => _looksFront(c) == _isFrontCamera, orElse: () => _cameras.first)
              .deviceId;
    } catch (_) {
      _cameras = const [];
    }
  }

  static bool _looksFront(MediaDeviceInfo d) {
    final l = d.label.toLowerCase();
    if (l.contains('back') || l.contains('rear') || l.contains('environment')) return false;
    return true;
  }

  /// Switches between the front and back camera by opening the other camera
  /// and handing its video to the call, so the other side sees it too.
  /// Returns true when the front camera is now in use.
  Future<bool> switchCamera() async {
    final stream = _localStream;
    final old = stream?.getVideoTracks().firstOrNull;
    if (stream == null || old == null || _switching) return _isFrontCamera;
    if (_cameras.length < 2) await _findCameras();
    if (_cameras.length < 2) return _isFrontCamera;

    // The next camera that faces the other way; otherwise simply the next one.
    final i = _cameras.indexWhere((c) => c.deviceId == _cameraId);
    final others = [
      for (var k = 1; k < _cameras.length; k++) _cameras[(i < 0 ? 0 : i + k) % _cameras.length],
    ];
    final next = others.firstWhere((c) => _looksFront(c) != _isFrontCamera, orElse: () => others.first);

    _switching = true;
    if (!kIsWeb) {
      // Android/iOS: let the camera capturer flip itself. The track, the
      // stream, the renderer and the call's sender all stay the same, so the
      // picture does not freeze. Closing the camera and opening the other one
      // with getUserMedia (the browser way below) left a frozen frame on
      // Android and could hang the call screen (2.8.2).
      try {
        _isFrontCamera = await Helper.switchCamera(old)
            .timeout(const Duration(seconds: 5), onTimeout: () => !_isFrontCamera);
        final id = old.getSettings()['deviceId'];
        _cameraId = id is String && id.isNotEmpty
            ? id
            : _cameras
                .firstWhere((c) => _looksFront(c) == _isFrontCamera, orElse: () => next)
                .deviceId;
        // A newly opened camera starts without zoom.
        _zoom = 1.0;
        _zoomFailed = false;
      } catch (_) {
        // The camera could not switch: keep the one that is open.
      } finally {
        _switching = false;
      }
      return _isFrontCamera;
    }
    try {
      final video = Map<String, dynamic>.from(WebRtcConfig.mediaConstraints['video'] as Map)
        // The camera by its id; the direction too, for devices that only
        // understand that.
        ..['facingMode'] = _looksFront(next) ? 'user' : 'environment'
        ..['deviceId'] = next.deviceId
        ..['optional'] = [
          {'sourceId': next.deviceId},
        ];
      // Browsers only allow zoom when it was asked for when the camera opened.
      if (kIsWeb && !_looksFront(next)) video['zoom'] = true;
      // Phones can usually keep only one camera open, so close the old one first.
      if (!kIsWeb) await old.stop();
      MediaStream fresh;
      try {
        fresh = await navigator.mediaDevices.getUserMedia({'audio': false, 'video': video});
      } catch (_) {
        if (!kIsWeb) {
          // Could not open the other camera: bring the old one back.
          final back = Map<String, dynamic>.from(video)
            ..['facingMode'] = _isFrontCamera ? 'user' : 'environment'
            ..['deviceId'] = _cameraId
            ..['optional'] = [
              {'sourceId': _cameraId},
            ];
          fresh = await navigator.mediaDevices.getUserMedia({'audio': false, 'video': back});
          await _useVideoTrack(stream, old, fresh.getVideoTracks().first);
        }
        return _isFrontCamera;
      }
      await _useVideoTrack(stream, old, fresh.getVideoTracks().first);
      if (kIsWeb) await old.stop();
      _cameraId = next.deviceId;
      _isFrontCamera = _looksFront(next);
      // A newly opened camera starts without zoom.
      _zoom = 1.0;
      _zoomFailed = false;
    } finally {
      _switching = false;
    }
    return _isFrontCamera;
  }

  Future<void> _useVideoTrack(MediaStream stream, MediaStreamTrack old, MediaStreamTrack track) async {
    track.enabled = !_isCameraOff;
    final pc = _peerConnection;
    if (pc != null) {
      for (final sender in await pc.getSenders()) {
        if (sender.track?.kind == 'video') await sender.replaceTrack(track);
      }
    }
    await stream.removeTrack(old);
    await stream.addTrack(track);
    localRenderer.srcObject = stream;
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
    _micTimer?.cancel();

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
