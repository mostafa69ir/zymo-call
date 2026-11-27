import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/webrtc_config.dart';

typedef RoomJoinedCallback = void Function(
  String roomId,
  int peerCount,
  bool isInitiator,
);
typedef RoomEventCallback = void Function(String roomId);
typedef PeerEventCallback = void Function(String peerId);
typedef SignalPayloadCallback = void Function(Map<String, dynamic> payload);

/// Handles Socket.io signaling communication with https://call.zymoweb.com.
///
/// Explicitly enables both `websocket` and `polling` transports for reliable
/// operation behind cPanel's Phusion Passenger reverse proxy.
class SignalingService {
  io.Socket? _socket;
  String? _currentRoomId;
  bool _isDisposed = false;

  VoidCallback? onConnected;
  VoidCallback? onDisconnected;
  void Function(String message)? onError;
  RoomJoinedCallback? onRoomJoined;
  RoomEventCallback? onRoomFull;
  PeerEventCallback? onPeerJoined;
  PeerEventCallback? onPeerDisconnected;
  SignalPayloadCallback? onOffer;
  SignalPayloadCallback? onAnswer;
  SignalPayloadCallback? onIceCandidate;

  bool get isConnected => _socket?.connected ?? false;
  String? get currentRoomId => _currentRoomId;

  void connect() {
    if (_isDisposed) return;

    if (_socket != null) {
      if (!_socket!.connected) {
        _socket!.connect();
      }
      return;
    }

    final options = io.OptionBuilder()
        .setTransports(['websocket', 'polling'])
        .disableAutoConnect()
        .enableReconnection()
        .setReconnectionAttempts(10)
        .setReconnectionDelay(1000)
        .setTimeout(20000)
        .build();

    _socket = io.io(WebRtcConfig.signalingServerUrl, options);

    _socket!.onConnect((_) {
      if (_isDisposed) return;
      debugPrint('[Signaling] Connected (${_socket?.id})');
      onConnected?.call();
      if (_currentRoomId != null) {
        _socket!.emit('join-room', {'roomId': _currentRoomId});
      }
    });

    _socket!.onDisconnect((reason) {
      if (_isDisposed) return;
      debugPrint('[Signaling] Disconnected: $reason');
      onDisconnected?.call();
    });

    _socket!.onConnectError((error) {
      if (_isDisposed) return;
      debugPrint('[Signaling] Connect error: $error');
      onError?.call('Unable to connect to signaling server.');
    });

    _socket!.on('room-joined', (data) {
      if (_isDisposed || data is! Map) return;
      final map = Map<String, dynamic>.from(data);
      final roomId = map['roomId']?.toString() ?? '';
      final peerCount = (map['peerCount'] as num?)?.toInt() ?? 1;
      final isInitiator = map['isInitiator'] == true;
      onRoomJoined?.call(roomId, peerCount, isInitiator);
    });

    _socket!.on('room-full', (data) {
      if (_isDisposed) return;
      final roomId = data is Map ? (data['roomId']?.toString() ?? '') : '';
      onRoomFull?.call(roomId);
    });

    _socket!.on('room-error', (data) {
      if (_isDisposed) return;
      final message = data is Map ? (data['error']?.toString() ?? 'Room error') : 'Room error';
      onError?.call(message);
    });

    _socket!.on('peer-joined', (data) {
      if (_isDisposed) return;
      final peerId = data is Map ? (data['peerId']?.toString() ?? '') : '';
      onPeerJoined?.call(peerId);
    });

    _socket!.on('peer-disconnected', (data) {
      if (_isDisposed) return;
      final peerId = data is Map ? (data['peerId']?.toString() ?? '') : '';
      onPeerDisconnected?.call(peerId);
    });

    _socket!.on('offer', (data) {
      if (_isDisposed || data is! Map) return;
      onOffer?.call(Map<String, dynamic>.from(data));
    });

    _socket!.on('answer', (data) {
      if (_isDisposed || data is! Map) return;
      onAnswer?.call(Map<String, dynamic>.from(data));
    });

    _socket!.on('ice-candidate', (data) {
      if (_isDisposed || data is! Map) return;
      onIceCandidate?.call(Map<String, dynamic>.from(data));
    });

    _socket!.connect();
  }

  void joinRoom(String roomId) {
    _currentRoomId = roomId;
    if (_socket == null) {
      connect();
      return;
    }
    if (_socket!.connected) {
      _socket!.emit('join-room', {'roomId': roomId});
    } else {
      _socket!.connect();
    }
  }

  void sendOffer(String roomId, RTCSessionDescription offer) {
    _socket?.emit('offer', {
      'roomId': roomId,
      'sdp': offer.sdp,
      'type': offer.type,
    });
  }

  void sendAnswer(String roomId, RTCSessionDescription answer) {
    _socket?.emit('answer', {
      'roomId': roomId,
      'sdp': answer.sdp,
      'type': answer.type,
    });
  }

  void sendIceCandidate(String roomId, RTCIceCandidate candidate) {
    _socket?.emit('ice-candidate', {
      'roomId': roomId,
      'candidate': candidate.candidate,
      'sdpMid': candidate.sdpMid,
      'sdpMLineIndex': candidate.sdpMLineIndex,
    });
  }

  void leaveRoom() {
    if (_currentRoomId != null) {
      _socket?.emit('leave-room', {'roomId': _currentRoomId});
      _currentRoomId = null;
    }
  }

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    leaveRoom();
    _socket?.clearListeners();
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
  }
}
