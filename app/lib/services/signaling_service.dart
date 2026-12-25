import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/webrtc_config.dart';
import 'user_identity_service.dart';

typedef RoomJoinedCallback = void Function(
  String roomId,
  int peerCount,
  bool isInitiator,
);
typedef RoomEventCallback = void Function(String roomId);
typedef PeerEventCallback = void Function(String peerId);
typedef SignalPayloadCallback = void Function(Map<String, dynamic> payload);

/// Singleton Socket.io signaling client for https://call.zymoweb.com.
///
/// Manages BOTH:
/// 1. Persistent Personal ID registration & direct call invitations
/// 2. Active 1-on-1 WebRTC room signaling (offer, answer, ICE candidates)
class SignalingService {
  SignalingService._();

  static final SignalingService instance = SignalingService._();

  io.Socket? _socket;
  String? _currentRoomId;

  // Cached registration payload for automatic re-registration on reconnect
  String? _registeredPersonalId;
  String? _deviceId;
  String? _identityKey; // our public E2EE key, registered with the server
  String? _fcmToken;
  String? _apnsVoipToken;
  Map<String, dynamic>? _webPushSubscription;
  String _platform = 'unknown';

  // Connection & Personal ID call callbacks (owned by Home/App shell)
  VoidCallback? onConnected;
  VoidCallback? onDisconnected;
  void Function(String personalId)? onUserRegistered;

  /// The server refused to register my ID (e.g. ID_TAKEN, RATE_LIMITED).
  void Function(String error)? onRegisterError;

  /// True once the server confirmed my ID on the current connection.
  bool get isRegisteredNow => _registerConfirmed;
  bool _registerConfirmed = false;

  /// Last reason the server gave for not registering my ID, if any.
  String? lastRegisterError;
  SignalPayloadCallback? onIncomingCall;
  SignalPayloadCallback? onCallRinging;
  SignalPayloadCallback? onCallAccepted;
  SignalPayloadCallback? onCallRejected;
  SignalPayloadCallback? onCallCancelled;
  SignalPayloadCallback? onNewMessage;

  /// Delivery / read receipts for my messages: {fromId, ids, type}.
  SignalPayloadCallback? onReceipt;

  /// "Typing…" from another ID: {fromId, on}.
  final StreamController<Map<String, dynamic>> typingEvents =
      StreamController<Map<String, dynamic>>.broadcast();

  /// A group I'm in changed (created, renamed, members), or I was removed
  /// ({..., removed: true}).
  final StreamController<Map<String, dynamic>> groupEvents =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Online / last seen of IDs this device watches: {personalId, online, lastSeenMs}.
  final StreamController<Map<String, dynamic>> presenceEvents =
      StreamController<Map<String, dynamic>>.broadcast();
  void Function(String message)? onCallError;

  // Active WebRTC room callbacks (owned by CallScreen)
  void Function(String message)? onRoomError;
  RoomJoinedCallback? onRoomJoined;
  RoomEventCallback? onRoomFull;
  PeerEventCallback? onPeerJoined;
  PeerEventCallback? onPeerDisconnected;
  SignalPayloadCallback? onOffer;
  SignalPayloadCallback? onAnswer;
  SignalPayloadCallback? onIceCandidate;

  int _connectErrors = 0;

  Timer? _reconnectWatchdog;

  bool get isConnected => _socket?.connected ?? false;
  String? get currentRoomId => _currentRoomId;
  String? get registeredPersonalId => _registeredPersonalId;

  void connect() {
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
        .setReconnectionAttempts(999)
        .setReconnectionDelay(1500)
        .setTimeout(20000)
        .enableForceNew()
        .build();

    _socket = io.io(WebRtcConfig.signalingServerUrl, options);

    _socket!.onConnect((_) {
      _connectErrors = 0;
      debugPrint('[Signaling] Connected (${_socket?.id})');
      onConnected?.call();
      if (_registeredPersonalId != null) {
        _emitRegisterUser();
      }
      if (_currentRoomId != null) {
        _emitJoinRoom(_currentRoomId!);
      }
    });

    _socket!.onDisconnect((reason) {
      debugPrint('[Signaling] Disconnected: $reason');
      _registerConfirmed = false;
      onDisconnected?.call();
      // A server restart (deploy) can end the connection in a way the
      // library does not retry by itself ("io server disconnect").
      if ('$reason' == 'io server disconnect') {
        Future.delayed(const Duration(seconds: 2), () => _socket?.connect());
      }
    });

    // Safety net: if the connection stays down (for example the server was
    // restarted while this page was open), try again every 10 s instead of
    // staying on "Connecting..." until the page is reloaded.
    _reconnectWatchdog?.cancel();
    _reconnectWatchdog = Timer.periodic(const Duration(seconds: 10), (_) {
      final socket = _socket;
      if (socket != null && !socket.connected) {
        debugPrint('[Signaling] Still disconnected: connecting again');
        socket.connect();
      } else if (socket != null && !_registerConfirmed && _registeredPersonalId != null) {
        // Connected but my ID was never confirmed (lost or refused register):
        // ask again instead of staying on "Connecting..." forever.
        debugPrint('[Signaling] Connected but not registered: registering again');
        _emitRegisterUser();
      }
    });

    _socket!.onConnectError((error) {
      debugPrint('[Signaling] Connect error: $error');
      _connectErrors++;
      // Native apps: after two failures try the other address (main / mirror).
      if (!kIsWeb && _connectErrors >= 2) {
        _connectErrors = 0;
        WebRtcConfig.switchServer();
        debugPrint('[Signaling] Switching to ${WebRtcConfig.signalingServerUrl}');
        final old = _socket;
        _socket = null;
        old?.dispose();
        connect();
      }
    });

    // --- Dynamic STUN/TURN configuration from server ---
    _socket!.on('ice-servers', (data) {
      if (data is Map && data['iceServers'] is List) {
        final parsed = (data['iceServers'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (parsed.isNotEmpty) {
          WebRtcConfig.updateIceServers(parsed);
          debugPrint('[Signaling] Updated ICE servers from backend (${parsed.length} entries)');
        }
      }
    });

    // --- Personal ID & Direct Call events ---
    _socket!.on('user-registered', (data) {
      if (data is Map && data['personalId'] != null) {
        _registerConfirmed = true;
        lastRegisterError = null;
        // A new connection starts as "in front" on the server.
        if (!_inForeground) _socket?.emit('app-state', {'foreground': false});
        onUserRegistered?.call(data['personalId'].toString());
      }
    });

    _socket!.on('register-error', (data) {
      final map = data is Map ? data : const {};
      final error = '${map['message'] ?? map['error'] ?? 'UNKNOWN'}';
      debugPrint('[Signaling] Register refused: $error');
      _registerConfirmed = false;
      lastRegisterError = error;
      onRegisterError?.call(error);
    });

    _socket!.on('incoming-call', (data) {
      if (data is Map) {
        onIncomingCall?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('call-ringing', (data) {
      if (data is Map) {
        onCallRinging?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('call-accepted', (data) {
      if (data is Map) {
        onCallAccepted?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('call-rejected', (data) {
      if (data is Map) {
        onCallRejected?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('call-cancelled', (data) {
      if (data is Map) {
        onCallCancelled?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('call-error', (data) {
      final msg = data is Map ? (data['message']?.toString() ?? 'Call failed.') : 'Call failed.';
      onCallError?.call(msg);
    });

    _socket!.on('new-message', (data) {
      if (data is Map) {
        onNewMessage?.call(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('receipt', (data) {
      if (data is Map) onReceipt?.call(Map<String, dynamic>.from(data));
    });

    _socket!.on('account-deleted', (_) => onAccountDeleted?.call());

    _socket!.on('group-updated', (data) {
      if (data is Map) groupEvents.add(Map<String, dynamic>.from(data));
    });

    _socket!.on('typing', (data) {
      if (data is Map) typingEvents.add(Map<String, dynamic>.from(data));
    });

    _socket!.on('presence', (data) {
      if (data is Map) presenceEvents.add(Map<String, dynamic>.from(data));
    });

    // --- WebRTC Room Signaling events ---
    _socket!.on('room-joined', (data) {
      if (data is! Map) return;
      final map = Map<String, dynamic>.from(data);
      final roomId = map['roomId']?.toString() ?? '';
      final peerCount = (map['peerCount'] as num?)?.toInt() ?? 1;
      final isInitiator = map['isInitiator'] == true;
      onRoomJoined?.call(roomId, peerCount, isInitiator);
    });

    _socket!.on('room-full', (data) {
      final roomId = data is Map ? (data['roomId']?.toString() ?? '') : '';
      onRoomFull?.call(roomId);
    });

    _socket!.on('room-error', (data) {
      final message = data is Map ? (data['error']?.toString() ?? 'Room error') : 'Room error';
      onRoomError?.call(message);
    });

    _socket!.on('peer-joined', (data) {
      final peerId = data is Map ? (data['peerId']?.toString() ?? '') : '';
      onPeerJoined?.call(peerId);
    });

    _socket!.on('peer-disconnected', (data) {
      final peerId = data is Map ? (data['peerId']?.toString() ?? '') : '';
      // Sent by ID too (when we had not reached the room yet): only for our call.
      final roomId = data is Map ? (data['roomId']?.toString() ?? '') : '';
      if (roomId.isNotEmpty && _currentRoomId != null && roomId != _currentRoomId) return;
      onPeerDisconnected?.call(peerId);
    });

    _socket!.on('offer', (data) {
      if (data is! Map) return;
      onOffer?.call(Map<String, dynamic>.from(data));
    });

    _socket!.on('answer', (data) {
      if (data is! Map) return;
      onAnswer?.call(Map<String, dynamic>.from(data));
    });

    _socket!.on('ice-candidate', (data) {
      if (data is! Map) return;
      onIceCandidate?.call(Map<String, dynamic>.from(data));
    });

    _socket!.connect();
  }

  Future<({bool ok, String? message})> claimPersonalId({
    required String personalId,
    required String deviceId,
  }) async {
    connect();
    final socket = _socket;
    if (socket == null) {
      return (ok: false, message: 'Unable to reach signaling server.');
    }

    // Wait briefly for socket connection if not yet connected
    if (!socket.connected) {
      final connectedCompleter = Completer<bool>();
      void onConn(dynamic _) {
        if (!connectedCompleter.isCompleted) connectedCompleter.complete(true);
      }

      socket.once('connect', onConn);
      final isReady = await connectedCompleter.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => false,
      );
      if (!isReady) {
        return (
          ok: false,
          message: 'Could not connect to server to verify Personal ID. Please try again.'
        );
      }
    }

    final completer = Completer<({bool ok, String? message})>();
    socket.emitWithAck(
      'claim-personal-id',
      {'personalId': personalId, 'deviceId': deviceId},
      ack: (dynamic response) {
        if (completer.isCompleted) return;
        if (response is Map && response['ok'] == true) {
          completer.complete((ok: true, message: null));
        } else {
          final msg = response is Map
              ? (response['message']?.toString() ?? 'This Personal ID is already taken.')
              : 'This Personal ID is already taken.';
          completer.complete((ok: false, message: msg));
        }
      },
    );

    return completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => (
        ok: false,
        message: 'Server timed out while verifying Personal ID. Please try again.'
      ),
    );
  }

  void registerUser({
    required String personalId,
    String? deviceId,
    String? fcmToken,
    String? apnsVoipToken,
    Map<String, dynamic>? webPushSubscription,
    required String platform,
  }) {
    _registeredPersonalId = personalId;
    if (deviceId != null) _deviceId = deviceId;
    if (fcmToken != null) _fcmToken = fcmToken;
    if (apnsVoipToken != null) _apnsVoipToken = apnsVoipToken;
    if (webPushSubscription != null) _webPushSubscription = webPushSubscription;
    _platform = platform;

    connect();
    if (_socket?.connected == true) {
      _emitRegisterUser();
    }
  }

  void _emitRegisterUser() {
    if (_registeredPersonalId == null) return;
    _socket?.emit('register-user', {
      'personalId': _registeredPersonalId,
      'deviceId': _deviceId,
      'fcmToken': _fcmToken,
      'apnsVoipToken': _apnsVoipToken,
      'webPushSubscription': _webPushSubscription,
      'platform': _platform,
      if (_identityKey != null) 'identityKey': _identityKey,
      // Android: chat pushes may carry the sealed message, shown with Reply.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) 'pushFeatures': ['chat-data-v1'],
    });
  }

  /// Sets our public end-to-end encryption key (sent with every registration).
  void setIdentityKey(String publicKeyB64) {
    final changed = _identityKey != publicKeyB64;
    _identityKey = publicKeyB64;
    if (changed && _registeredPersonalId != null && _socket?.connected == true) {
      _emitRegisterUser();
    }
  }

  /// Emits [event] and waits for the server's acknowledgement (null on timeout).
  Future<Map<String, dynamic>?> _request(
    String event,
    Map<String, dynamic> data, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    connect();
    final socket = _socket;
    if (socket == null) return null;
    final completer = Completer<Map<String, dynamic>?>();
    socket.emitWithAck(event, data, ack: (dynamic response) {
      if (completer.isCompleted) return;
      dynamic value = response;
      if (value is List && value.isNotEmpty) value = value.first;
      completer.complete(value is Map ? Map<String, dynamic>.from(value) : null);
    });
    return completer.future.timeout(timeout, onTimeout: () => null);
  }

  /// Tells the server this device leaves its Personal ID (it drops this
  /// device's push tokens for the ID), then closes the connection.
  Future<void> logout() async {
    try {
      if (_socket != null) {
        await _request('logout', {}, timeout: const Duration(seconds: 4));
      }
    } catch (_) {}
    _registeredPersonalId = null;
    _reconnectWatchdog?.cancel();
    final socket = _socket;
    _socket = null;
    try {
      socket?.disconnect();
      socket?.dispose();
    } catch (_) {}
  }

  /// Saves this account's encrypted recovery backup on the server.
  /// Returns null on success, otherwise an error code.
  Future<String?> setRecovery({
    required String authHash,
    required Map<String, dynamic> blob,
  }) async {
    final res = await _request('set-recovery', {'authHash': authHash, 'blob': blob});
    if (res == null) return 'NETWORK';
    return res['ok'] == true ? null : '${res['error'] ?? 'UNKNOWN'}';
  }

  /// Asks for the encrypted backup of [personalId] using a recovery token.
  Future<({Map<String, dynamic>? blob, String? error})> recoverAccount({
    required String personalId,
    required String authToken,
  }) async {
    final res = await _request(
      'recover-account',
      {'personalId': personalId, 'authToken': authToken},
    );
    if (res == null) return (blob: null, error: 'NETWORK');
    final blob = res['blob'];
    if (res['ok'] == true && blob is Map) {
      return (blob: Map<String, dynamic>.from(blob), error: null);
    }
    return (blob: null, error: '${res['error'] ?? 'UNKNOWN'}');
  }

  /// Looks up another user's public identity key.
  /// Returns (found: false) if the ID doesn't exist, key: null if they haven't
  /// updated to an app version with encryption, or null on network failure.
  Future<({bool found, String? key})?> fetchIdentityKey(String personalId) async {
    final res = await _request('get-identity-key', {'personalId': personalId});
    if (res == null) return null;
    if (res['ok'] == true) {
      final key = res['identityKey'];
      return (found: true, key: key is String && key.isNotEmpty ? key : null);
    }
    if (res['error'] == 'USER_NOT_FOUND') return (found: false, key: null);
    return null;
  }

  /// Sends an end-to-end encrypted message. Returns the server's reply
  /// ({ok: true} or {ok: false, error: ...}), or null on timeout.
  Future<Map<String, dynamic>?> sendEncryptedMessage({
    required String id,
    required String toId,
    required int timestampMs,
    required Map<String, dynamic> envelope,
  }) {
    return _request('send-message', {
      'id': id,
      'toId': toId,
      'timestampMs': timestampMs,
      'enc': envelope,
    });
  }

  /// Called when this ID was deleted from another of its devices.
  void Function()? onAccountDeleted;

  bool _inForeground = true;

  /// Web app only: tells the server when the page goes to the background or
  /// comes back. A hidden iPhone web app is frozen, so the server then also
  /// rings it and announces messages with push notifications, and on return
  /// hands over what arrived meanwhile.
  void setAppState({required bool foreground}) {
    if (_inForeground == foreground) return;
    _inForeground = foreground;
    try {
      _socket?.emit('app-state', {'foreground': foreground});
    } catch (_) {}
  }

  /// Any request with a reply (block, report, delete account…), or null
  /// when offline.
  Future<Map<String, dynamic>?> request(String event, Map<String, dynamic> data) {
    return _request(event, data, timeout: const Duration(seconds: 12));
  }

  /// Group requests (create-group, get-groups, update-group, …): the
  /// server's reply, or null when offline.
  Future<Map<String, dynamic>?> groupRequest(String event, Map<String, dynamic> data) {
    return _request(event, data, timeout: const Duration(seconds: 12));
  }

  /// Sends one sealed copy of a message per group member.
  Future<Map<String, dynamic>?> sendGroupMessage({
    required String groupId,
    required String id,
    required int timestampMs,
    required Map<String, Map<String, dynamic>> envelopes,
  }) {
    return _request(
      'send-group-message',
      {'groupId': groupId, 'id': id, 'timestampMs': timestampMs, 'envelopes': envelopes},
      timeout: const Duration(seconds: 20),
    );
  }

  /// Saves my profile name and "about". Returns null on success, else an error code.
  Future<String?> setProfile({required String name, required String about}) async {
    final res = await _request('set-profile', {'name': name, 'about': about});
    if (res == null) return 'NETWORK';
    return res['ok'] == true ? null : '${res['error'] ?? 'UNKNOWN'}';
  }

  /// Public profiles of [ids]: {id: {name, about, avatarVersion}}, or null offline.
  Future<Map<String, dynamic>?> getProfiles(List<String> ids) async {
    final res = await _request('get-profiles', {'ids': ids.take(100).toList()},
        timeout: const Duration(seconds: 8));
    if (res == null || res['ok'] != true || res['profiles'] is! Map) return null;
    return Map<String, dynamic>.from(res['profiles'] as Map);
  }

  /// Tells [toId] that I am (or stopped) typing to them.
  void sendTyping(String toId, bool on) {
    final socket = _socket;
    if (socket == null || !socket.connected) return;
    socket.emit('typing', {'toId': toId, 'on': on});
  }

  /// Tells [toId] that their messages [ids] reached me ('delivered') or that
  /// I opened them ('read').
  void sendReceipt(String toId, List<String> ids, String type) {
    if (ids.isEmpty) return;
    final socket = _socket;
    if (socket == null || !socket.connected) return;
    socket.emit('receipt', {'toId': toId, 'ids': ids.take(200).toList(), 'type': type});
  }

  /// Online state and last seen of [personalId]; the server also sends
  /// updates to [presenceEvents] while this connection watches it.
  Future<Map<String, dynamic>?> watchPresence(String personalId) {
    return _request('watch-presence', {'personalId': personalId},
        timeout: const Duration(seconds: 6));
  }

  void callUser({
    required String callerId,
    required String targetId,
    required String roomId,
    required String callUuid,
    String callType = 'video',
  }) {
    connect();
    _socket?.emit('call-user', {
      'callerId': callerId,
      'targetId': targetId,
      'roomId': roomId,
      'callUuid': callUuid,
      'callType': callType,
    });
  }

  void acceptCall({
    required String callerId,
    required String targetId,
    required String roomId,
    required String callUuid,
    String callType = 'video',
  }) {
    connect();
    authFields().then((auth) => _socket?.emit('call-accepted', {
      'deviceId': auth['deviceId'],
      'callerId': callerId,
      'targetId': targetId.isNotEmpty ? targetId : (auth['personalId'] ?? ''),
      'roomId': roomId,
      'callUuid': callUuid,
      'callType': callType,
    }));
  }

  /// Personal ID + device ID, so the server can verify who we are even before
  /// `register-user` has completed (e.g. answering a call from a notification).
  Future<Map<String, String>> authFields() async {
    final deviceId = _deviceId ?? await UserIdentityService.getOrCreateDeviceId();
    final personalId = _registeredPersonalId ?? await UserIdentityService.getPersonalId();
    return {
      'deviceId': deviceId,
      if (personalId != null) 'personalId': personalId,
    };
  }

  /// HTTP headers that authenticate uploads to /api/chat/upload.
  Future<Map<String, String>> authHeaders() async {
    final fields = await authFields();
    return {
      'X-Zymo-Device-Id': fields['deviceId'] ?? '',
      'X-Zymo-Personal-Id': fields['personalId'] ?? '',
    };
  }

  void rejectCall({
    required String callerId,
    required String targetId,
    required String roomId,
    required String callUuid,
    String reason = 'declined',
  }) {
    connect();
    authFields().then((auth) => _socket?.emit('call-rejected', {
      'deviceId': auth['deviceId'],
      'callerId': callerId,
      'targetId': targetId.isNotEmpty ? targetId : (auth['personalId'] ?? ''),
      'roomId': roomId,
      'callUuid': callUuid,
      'reason': reason,
    }));
  }

  void cancelCall({
    required String callerId,
    required String targetId,
    required String roomId,
    required String callUuid,
  }) {
    connect();
    authFields().then((auth) => _socket?.emit('cancel-call', {
      'deviceId': auth['deviceId'],
      'callerId': callerId.isNotEmpty ? callerId : (auth['personalId'] ?? ''),
      'targetId': targetId,
      'roomId': roomId,
      'callUuid': callUuid,
    }));
  }

  void joinRoom(String roomId) {
    _currentRoomId = roomId;
    connect();
    if (_socket?.connected == true) {
      _emitJoinRoom(roomId);
    }
  }

  void _emitJoinRoom(String roomId) {
    authFields().then((auth) {
      // Skip if we left or switched rooms while reading credentials.
      if (_currentRoomId != roomId) return;
      _socket?.emit('join-room', {'roomId': roomId, ...auth});
    });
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

  void clearRoomCallbacks() {
    onRoomError = null;
    onRoomJoined = null;
    onRoomFull = null;
    onPeerJoined = null;
    onPeerDisconnected = null;
    onOffer = null;
    onAnswer = null;
    onIceCandidate = null;
  }
}
