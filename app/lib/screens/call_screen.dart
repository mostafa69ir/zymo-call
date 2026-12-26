import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../config/webrtc_config.dart';
import '../services/call_history_service.dart';
import '../services/chat_storage_service.dart';
import '../services/contacts_service.dart';
import '../services/push_callkit_service.dart';
import '../services/keep_alive_service.dart';
import '../services/pip_service.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/secure_messaging.dart';
import '../services/webrtc_service.dart';

class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.roomId,
    this.peerPersonalId,
    this.isVideoCall = true,
  });

  final String roomId;
  final String? peerPersonalId;
  final bool isVideoCall;

  /// Room of the call screen that is open now. A second screen for the same
  /// room (a duplicate "accepted" event, the app relaunched by the call
  /// notification...) would fight the first over the camera and the
  /// connection, so callers check this before opening one.
  static String? activeRoomId;

  static bool isOpenFor(String roomId) => activeRoomId != null && activeRoomId == roomId;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  final SignalingService _signaling = SignalingService.instance;
  final ChatStorageService _chatStorage = ChatStorageService.instance;
  final WebRtcService _webrtc = WebRtcService();
  final Uuid _uuid = const Uuid();

  CallConnectionState _connectionState = CallConnectionState.initializing;
  String? _errorMessage;
  bool _isCleaningUp = false;
  bool _isEnding = false;
  bool _wasConnected = false;
  bool _isInitiator = false;
  DateTime? _lastIceRestartAt;
  Timer? _disconnectCloseTimer;

  // Live call duration timer
  Timer? _durationTimer;

  // Video calls: the control bar hides a few seconds after the call connects
  // so it does not cover the picture; a tap on the screen brings it back.
  bool _controlsVisible = true;
  Timer? _hideControlsTimer;

  void _armHideControls() {
    _hideControlsTimer?.cancel();
    if (!widget.isVideoCall || !_wasConnected) return;
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armHideControls();
  }
  int _elapsedSeconds = 0;

  // Draggable local/remote PiP position & swap state (video calls only)
  Offset? _pipOffset;
  bool _isLocalMainView = false;
  // Pinch-to-zoom on your own picture (back camera).
  double _pinchStartZoom = 1.0;

  /// Your own camera picture. Mirrored only for the front camera, like a
  /// mirror; the key makes it redraw when the camera or its place changes,
  /// so the picture never stays flipped the wrong way.
  Widget _localVideo({required bool big}) => RTCVideoView(
        _webrtc.localRenderer,
        key: ValueKey('local-$big-${_webrtc.isFrontCamera}'),
        mirror: _webrtc.isFrontCamera,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      );

  Future<void> _switchCamera() async {
    await _webrtc.switchCamera();
    if (mounted) setState(() {});
  }

  Future<void> _zoomTo(double z) async {
    setState(() {}); // show the new value at once
    await _webrtc.setZoom(z);
    if (mounted) setState(() {});
  }

  /// Controls on your own picture when it is the big one: switch camera and,
  /// for the back camera, zoom.
  Widget _localViewTools(EdgeInsets padding) {
    final zoom = _webrtc.zoom;
    return Positioned(
      right: 12,
      top: padding.top + 84,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_webrtc.canSwitchCamera)
            _RoundTool(
              icon: Icons.cameraswitch_rounded,
              tooltip: _webrtc.isFrontCamera ? 'Back camera' : 'Front camera',
              onPressed: _switchCamera,
            ),
          if (_webrtc.canZoom) ...[
            const SizedBox(height: 14),
            _RoundTool(
              icon: Icons.add_rounded,
              tooltip: 'Zoom in',
              onPressed: () => _zoomTo(zoom + 0.5),
            ),
            SizedBox(
              height: 170,
              child: RotatedBox(
                quarterTurns: 3,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: Colors.white24,
                    thumbColor: Colors.white,
                    overlayColor: Colors.white24,
                  ),
                  child: Slider(
                    min: 1,
                    max: WebRtcService.maxZoom,
                    value: zoom.clamp(1.0, WebRtcService.maxZoom).toDouble(),
                    onChanged: _zoomTo,
                  ),
                ),
              ),
            ),
            _RoundTool(
              icon: Icons.remove_rounded,
              tooltip: 'Zoom out',
              onPressed: () => _zoomTo(zoom - 0.5),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${zoom.toStringAsFixed(1)}×',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }
  static const double _pipWidth = 128;
  static const double _pipHeight = 180;

  @override
  void initState() {
    super.initState();
    CallScreen.activeRoomId = widget.roomId;
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_isEnding) {
        RingtoneService.setKeepScreenOn(true);
      }
    });
    _chatStorage.changes.addListener(_onChatUpdated);
    _startCallSession();
  }

  void _onChatUpdated() {
    if (mounted) setState(() {});
  }

  Future<void> _startCallSession() async {
    try {
      await _webrtc.initialize();
      await _webrtc.openLocalMedia(isVideoCall: widget.isVideoCall);
      // Keeps the call going when the user switches to another app.
      await KeepAliveService.startCall(isVideo: widget.isVideoCall);

      if (!mounted) return;
      setState(() {});

      _wireCallbacks();
      _signaling.joinRoom(widget.roomId);
      _startConnectWatchdog();
    } on MediaPermissionException catch (e) {
      if (!mounted) return;
      setState(() {
        _connectionState = CallConnectionState.error;
        _errorMessage = e.message;
      });
      await _showPermissionDialog(e);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connectionState = CallConnectionState.error;
        _errorMessage = 'Failed to initialize call: $e';
      });
    }
  }

  Timer? _connectWatchdog;

  /// A call that never gets going (the other side never arrives) must not
  /// leave this screen waiting forever.
  void _startConnectWatchdog() {
    _connectWatchdog?.cancel();
    _connectWatchdog = Timer(const Duration(seconds: 40), () {
      if (!mounted || _isEnding) return;
      const stuck = {
        CallConnectionState.initializing,
        CallConnectionState.waitingForPeer,
        CallConnectionState.connecting,
      };
      if (!stuck.contains(_connectionState)) return;
      setState(() {
        _connectionState = CallConnectionState.error;
        _errorMessage = 'Could not connect the call. Check the internet on both phones and try again.';
      });
    });
  }

  void _startDurationTimer() {
    if (_durationTimer != null) return;
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _elapsedSeconds++);
      }
    });
  }

  String _formattedDuration() {
    final mins = (_elapsedSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (_elapsedSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  void _wireCallbacks() {
    _webrtc.onLocalIceCandidate = (candidate) {
      _signaling.sendIceCandidate(widget.roomId, candidate);
    };

    _webrtc.onConnectionStateChanged = (state) {
      if (!mounted) return;
      if (state == CallConnectionState.connected) {
        _wasConnected = true;
        _disconnectCloseTimer?.cancel();
        _disconnectCloseTimer = null;
        RingtoneService.setKeepScreenOn(true);
        _startDurationTimer();
        _armHideControls();
      } else if ((state == CallConnectionState.reconnecting ||
              state == CallConnectionState.peerDisconnected) &&
          _wasConnected) {
        _disconnectCloseTimer ??= Timer(const Duration(seconds: 15), () {
          if (mounted && _connectionState != CallConnectionState.connected) {
            _endCall(peerEnded: true);
          }
        });
      }
      setState(() => _connectionState = state);
    };

    _webrtc.onIceRestartNeeded = () async {
      if (!_isInitiator || _isEnding || _isCleaningUp) return;
      final now = DateTime.now();
      if (_lastIceRestartAt != null &&
          now.difference(_lastIceRestartAt!).inSeconds < 5) {
        return;
      }
      _lastIceRestartAt = now;
      try {
        debugPrint('[CallScreen] Triggering ICE restart...');
        final offer = await _webrtc.createIceRestartOffer(
          isVideoCall: widget.isVideoCall,
        );
        if (offer != null && mounted) {
          _signaling.sendOffer(widget.roomId, offer);
        }
      } catch (e) {
        debugPrint('[CallScreen] ICE restart failed: $e');
      }
    };

    _webrtc.onRemoteStreamChanged = () {
      // Web: let the browser float the other person's video when the app is left.
      if (kIsWeb && widget.isVideoCall) {
        Future.delayed(const Duration(milliseconds: 800),
            () => PipService.arm(_remoteVideoIds()));
      }
      if (!mounted) return;
      setState(() {});
    };

    _signaling.onRoomJoined = (roomId, peerCount, isInitiator) async {
      if (!mounted) return;
      _isInitiator = isInitiator;
      if (isInitiator) {
        setState(() => _connectionState = CallConnectionState.connecting);
        try {
          final offer = await _webrtc.createOffer(isVideoCall: widget.isVideoCall);
          _signaling.sendOffer(roomId, offer);
        } catch (e) {
          if (!mounted) return;
          setState(() {
            _connectionState = CallConnectionState.error;
            _errorMessage = 'Failed to create call offer: $e';
          });
        }
      } else {
        setState(() => _connectionState = CallConnectionState.waitingForPeer);
      }
    };

    _signaling.onRoomFull = (_) {
      if (!mounted) return;
      setState(() {
        _connectionState = CallConnectionState.roomFull;
        _errorMessage = 'Room ${widget.roomId} already has 2 participants.';
      });
    };

    _signaling.onPeerJoined = (_) {
      if (!mounted) return;
      setState(() => _connectionState = CallConnectionState.connecting);
    };

    _signaling.onOffer = (payload) async {
      if (!mounted) return;
      setState(() => _connectionState = CallConnectionState.connecting);
      try {
        final answer = await _webrtc.handleOffer(
          payload,
          isVideoCall: widget.isVideoCall,
        );
        _signaling.sendAnswer(widget.roomId, answer);
      } catch (e) {
        debugPrint('[CallScreen] Error handling offer: $e');
      }
    };

    _signaling.onAnswer = (payload) async {
      try {
        await _webrtc.handleAnswer(payload);
      } catch (e) {
        debugPrint('[CallScreen] Error handling answer: $e');
      }
    };

    _signaling.onIceCandidate = (payload) async {
      try {
        await _webrtc.addRemoteIceCandidate(payload);
      } catch (e) {
        debugPrint('[CallScreen] Error adding ICE candidate: $e');
      }
    };

    _signaling.onPeerDisconnected = (_) async {
      await _endCall(peerEnded: true);
    };

    _signaling.onRoomError = (message) {
      if (!mounted) return;
      if (message == 'CALL_ENDED') {
        // This call finished while this screen was on its way: just close.
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(behavior: SnackBarBehavior.floating, content: Text('That call has already ended.')),
        );
        _endCall(peerEnded: true);
        return;
      }
      setState(() {
        _connectionState = CallConnectionState.error;
        _errorMessage = message;
      });
    };
  }

  Future<void> _openInCallChatSheet() async {
    final peerId = widget.peerPersonalId;
    final myId = _signaling.registeredPersonalId;
    if (peerId == null || myId == null) return;

    _chatStorage.setActivePeer(peerId);
    final controller = TextEditingController();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.58,
            child: ValueListenableBuilder<int>(
              valueListenable: _chatStorage.changes,
              builder: (context, _, __) {
                final messages = _chatStorage.messagesFor(peerId);
                final colorScheme = Theme.of(context).colorScheme;

                Future<void> send() async {
                  final text = controller.text.trim();
                  if (text.isEmpty) return;
                  controller.clear();
                  final msg = ChatMessage(
                    id: _uuid.v4(),
                    fromId: myId,
                    toId: peerId,
                    text: text,
                    timestampMs: DateTime.now().millisecondsSinceEpoch,
                  );
                  final result = await SecureMessaging.sendWithResult(msg);
                  final error = result.error;
                  if (error != null) {
                    controller.text = text;
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(error), behavior: SnackBarBehavior.floating),
                      );
                    }
                    return;
                  }
                  await _chatStorage.addMessage(
                    msg.copyWith(status: result.delivered ? 'delivered' : 'sent'),
                    myPersonalId: myId,
                  );
                }

                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.chat_rounded, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            'Chat with ${ContactsService.instance.displayNameFor(peerId)}',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.of(sheetContext).pop(),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: messages.isEmpty
                          ? const Center(child: Text('No messages yet.'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: messages.length,
                              itemBuilder: (context, index) {
                                final msg = messages[index];
                                final isMe = msg.fromId == myId;
                                return Align(
                                  alignment: isMe
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(vertical: 3),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isMe
                                          ? colorScheme.primary
                                          : colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Text(
                                      msg.text,
                                      style: TextStyle(
                                        color: isMe
                                            ? colorScheme.onPrimary
                                            : colorScheme.onSurface,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: controller,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => send(),
                              decoration: const InputDecoration(
                                hintText: 'Type a message...',
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: send,
                            style: FilledButton.styleFrom(
                              shape: const CircleBorder(),
                              padding: const EdgeInsets.all(12),
                            ),
                            child: const Icon(Icons.send_rounded, size: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );

    controller.dispose();
    if (_chatStorage.activeOpenPeerId == peerId) {
      _chatStorage.setActivePeer(null);
    }
  }

  Future<void> _showPermissionDialog(MediaPermissionException error) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(
            widget.isVideoCall
                ? 'Camera & Microphone Required'
                : 'Microphone Required',
          ),
          content: Text(error.message),
          actions: [
            if (!kIsWeb && error.isPermanentlyDenied)
              TextButton(
                onPressed: () {
                  openAppSettings();
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('Open Settings'),
              ),
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _endCall();
              },
              child: const Text('Go Back'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _copyInviteLink() async {
    final link = WebRtcConfig.shareableRoomUrl(widget.roomId);
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Invite link copied to clipboard'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );
  }

  Future<void> _cleanupResources() async {
    if (_isCleaningUp) return;
    _isCleaningUp = true;
    KeepAliveService.stopCall();
    if (kIsWeb) PipService.stop();
    _disconnectCloseTimer?.cancel();
    _durationTimer?.cancel();
    _hideControlsTimer?.cancel();

    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(false);
    _signaling.leaveRoom();
    _signaling.clearRoomCallbacks();

    await PushCallKitService.instance.endAllCalls();
    await _webrtc.dispose();
  }

  Future<void> _endCall({bool peerEnded = false}) async {
    if (_isEnding) return;
    _isEnding = true;
    _disconnectCloseTimer?.cancel();

    await _cleanupResources();
    if (mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      if (peerEnded) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Call ended.'),
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 2),
            ),
          );
      }
    }
  }

  @override
  void dispose() {
    if (CallScreen.activeRoomId == widget.roomId) CallScreen.activeRoomId = null;
    // Its line in the chat gets the call's length ("· 2:31").
    CallHistoryService.instance.callEnded(widget.roomId, seconds: _elapsedSeconds);
    _connectWatchdog?.cancel();
    _chatStorage.changes.removeListener(_onChatUpdated);
    _cleanupResources();
    super.dispose();
  }

  (String label, Color dotColor) _statusPresentation() {
    return switch (_connectionState) {
      CallConnectionState.initializing => ('Initializing...', Colors.amber),
      CallConnectionState.waitingForPeer => ('Waiting...', Colors.amber),
      CallConnectionState.connecting => ('Connecting...', Colors.lightBlueAccent),
      CallConnectionState.connected => (_formattedDuration(), Colors.greenAccent),
      CallConnectionState.reconnecting => ('Reconnecting...', Colors.orangeAccent),
      CallConnectionState.peerDisconnected => ('Disconnected', Colors.orangeAccent),
      CallConnectionState.roomFull => ('Room is full', Colors.redAccent),
      CallConnectionState.error => ('Connection issue', Colors.redAccent),
    };
  }

  @override
  Widget build(BuildContext context) {
    final (statusText, statusColor) = _statusPresentation();
    final hasRemote = _webrtc.hasRemoteVideo;
    final unreadChat = widget.peerPersonalId != null
        ? _chatStorage.unreadCountFor(widget.peerPersonalId!)
        : 0;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _endCall();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B1120),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            final maxHeight = constraints.maxHeight;
            final padding = MediaQuery.of(context).padding;

            final minX = 16.0;
            final maxX = (maxWidth - _pipWidth - 16.0).clamp(minX, double.infinity);
            final minY = padding.top + 76.0;
            final maxY = (maxHeight - _pipHeight - padding.bottom - 110.0)
                .clamp(minY, double.infinity);

            final currentPip = Offset(
              (_pipOffset?.dx ?? maxX).clamp(minX, maxX),
              (_pipOffset?.dy ?? minY).clamp(minY, maxY),
            );

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. Main full-screen video (remote by default, or local when swapped via PiP tap)
                if (widget.isVideoCall && _isLocalMainView)
                  (_webrtc.isCameraOff
                      ? _buildCameraOffMainView()
                      : _localVideo(big: true))
                else if (widget.isVideoCall && hasRemote)
                  RTCVideoView(
                    _webrtc.remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                else ...[
                  if (hasRemote)
                    // Keep remote audio renderer mounted invisibly for voice-only WebRTC playback
                    SizedBox.shrink(
                      child: RTCVideoView(_webrtc.remoteRenderer),
                    ),
                  _buildVoiceOrWaitingOverlay(statusText),
                ],

                // Tap anywhere on the picture: show or hide the controls.
                if (widget.isVideoCall)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _toggleControls,
                      // Pinch on your own big picture zooms the back camera.
                      onScaleStart: (_) => _pinchStartZoom = _webrtc.zoom,
                      onScaleUpdate: (d) {
                        if (!_isLocalMainView || !_webrtc.canZoom || d.pointerCount < 2) return;
                        _zoomTo(_pinchStartZoom * d.scale);
                      },
                    ),
                  ),

                // Switch camera and zoom on your own picture when it is big.
                if (widget.isVideoCall && _isLocalMainView && !_webrtc.isCameraOff)
                  _localViewTools(padding),

                // 2. Top status & Peer/Room pill bar
                Positioned(
                  top: padding.top + 14,
                  left: 16,
                  right: 16,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: statusColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  statusText,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      InkWell(
                        onTap: _copyInviteLink,
                        borderRadius: BorderRadius.circular(24),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                widget.peerPersonalId != null
                                    ? ContactsService.instance
                                        .displayNameFor(widget.peerPersonalId!)
                                    : 'Room ${widget.roomId}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 1,
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Icon(
                                Icons.copy_rounded,
                                size: 16,
                                color: Colors.white70,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 3. Draggable & tap-to-swap Picture-in-Picture (PiP) preview (video calls only)
                if (widget.isVideoCall)
                  Positioned(
                    left: currentPip.dx,
                    top: currentPip.dy,
                    child: GestureDetector(
                      onTap: () {
                        setState(() => _isLocalMainView = !_isLocalMainView);
                      },
                      onPanUpdate: (details) {
                        setState(() {
                          _pipOffset = Offset(
                            (currentPip.dx + details.delta.dx).clamp(minX, maxX),
                            (currentPip.dy + details.delta.dy).clamp(minY, maxY),
                          );
                        });
                      },
                      child: Container(
                        width: _pipWidth,
                        height: _pipHeight,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.35),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 16,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (_isLocalMainView)
                              (hasRemote
                                  ? RTCVideoView(
                                      _webrtc.remoteRenderer,
                                      objectFit: RTCVideoViewObjectFit
                                          .RTCVideoViewObjectFitCover,
                                    )
                                  : const Center(
                                      child: Icon(
                                        Icons.person_outline_rounded,
                                        color: Colors.white70,
                                        size: 36,
                                      ),
                                    ))
                            else if (_webrtc.isCameraOff)
                              const Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.videocam_off_rounded,
                                      color: Colors.white70,
                                      size: 30,
                                    ),
                                    SizedBox(height: 6),
                                    Text(
                                      'Camera Off',
                                      style: TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              _localVideo(big: false),
                            Positioned(
                              right: 6,
                              bottom: 6,
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.open_in_full_rounded,
                                  color: Colors.white,
                                  size: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 4. Floating bottom control bar (fades away during video calls)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: padding.bottom + 24,
                  child: IgnorePointer(
                   ignoring: !_controlsVisible,
                   child: AnimatedSlide(
                    offset: _controlsVisible ? Offset.zero : const Offset(0, 0.6),
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                    child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 250),
                    child: Listener(
                    // Any press on the bar keeps it on screen a little longer.
                    onPointerDown: (_) => _armHideControls(),
                    child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A).withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(36),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      child: Wrap(
                        spacing: 14,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          _ControlButton(
                            icon: _webrtc.isMicMuted
                                ? Icons.mic_off_rounded
                                : Icons.mic_rounded,
                            tooltip: _webrtc.isMicMuted ? 'Unmute' : 'Mute',
                            active: !_webrtc.isMicMuted,
                            onPressed: () {
                              setState(() => _webrtc.toggleMicrophone());
                            },
                          ),
                          if (widget.isVideoCall)
                            _ControlButton(
                              icon: _webrtc.isCameraOff
                                  ? Icons.videocam_off_rounded
                                  : Icons.videocam_rounded,
                              tooltip: _webrtc.isCameraOff
                                  ? 'Turn camera on'
                                  : 'Turn camera off',
                              active: !_webrtc.isCameraOff,
                              onPressed: () {
                                setState(() => _webrtc.toggleCamera());
                              },
                            ),
                          if (widget.isVideoCall && _webrtc.canSwitchCamera)
                            _ControlButton(
                              icon: Icons.cameraswitch_rounded,
                              tooltip: 'Switch camera',
                              active: true,
                              onPressed: _switchCamera,
                            ),
                          if (!kIsWeb)
                            _ControlButton(
                              icon: _webrtc.isSpeakerOn
                                  ? Icons.volume_up_rounded
                                  : Icons.hearing_rounded,
                              tooltip: _webrtc.isSpeakerOn
                                  ? 'Switch to earpiece'
                                  : 'Switch to speaker',
                              active: _webrtc.isSpeakerOn,
                              onPressed: () async {
                                await _webrtc.toggleSpeakerphone();
                                if (mounted) setState(() {});
                              },
                            ),
                          if (kIsWeb && widget.isVideoCall && PipService.isSupported)
                            _ControlButton(
                              icon: Icons.picture_in_picture_alt_rounded,
                              tooltip: 'Floating video',
                              active: true,
                              onPressed: () {
                                final ok = PipService.start(_remoteVideoIds());
                                if (!ok && mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                    content: Text('Floating video starts once the other person\'s video is showing.'),
                                    behavior: SnackBarBehavior.floating,
                                  ));
                                }
                              },
                            ),
                          if (widget.peerPersonalId != null)
                            _ControlButton(
                              icon: Icons.chat_rounded,
                              tooltip: 'Chat',
                              active: true,
                              badgeCount: unreadChat,
                              onPressed: _openInCallChatSheet,
                            ),
                          _ControlButton(
                            icon: Icons.call_end_rounded,
                            tooltip: 'End call',
                            backgroundColor: Colors.redAccent,
                            iconColor: Colors.white,
                            onPressed: _endCall,
                          ),
                        ],
                      ),
                    ),
                  ))))),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// The other person's stream id and video track ids, to find their video
  /// element for picture-in-picture on the web.
  List<String> _remoteVideoIds() {
    final stream = _webrtc.remoteRenderer.srcObject;
    if (stream == null) return const [];
    return [stream.id, ...stream.getVideoTracks().map((t) => t.id ?? '').where((id) => id.isNotEmpty)];
  }

  Widget _buildCameraOffMainView() {
    return Container(
      color: const Color(0xFF0C1517),
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_off_rounded, color: Colors.white70, size: 54),
            SizedBox(height: 10),
            Text(
              'Your camera is off',
              style: TextStyle(color: Colors.white70, fontSize: 16),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoiceOrWaitingOverlay(String statusText) {
    final isVoice = !widget.isVideoCall;
    final peerLabel = widget.peerPersonalId != null
        ? ContactsService.instance.displayNameFor(widget.peerPersonalId!)
        : null;
    final title = isVoice && peerLabel != null ? peerLabel : statusText;
    final subtitle = _errorMessage ??
        (isVoice
            ? (_connectionState == CallConnectionState.connected
                ? 'Voice Call • ${_formattedDuration()}'
                : statusText)
            : (peerLabel != null
                ? 'Connecting with $peerLabel...'
                : 'Share Room ${widget.roomId} to invite your peer.'));

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0C1517), Color(0xFF073B30)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _connectionState == CallConnectionState.error ||
                          _connectionState == CallConnectionState.roomFull
                      ? Icons.error_outline_rounded
                      : (isVoice ? Icons.call_rounded : Icons.person_outline_rounded),
                  size: 60,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 22),
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 16,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = true,
    this.backgroundColor,
    this.iconColor,
    this.badgeCount = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;
  final Color? backgroundColor;
  final Color? iconColor;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ??
        (active
            ? Colors.white.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.92));
    final fg = iconColor ?? (active ? Colors.white : const Color(0xFF0F172A));

    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: bg,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: onPressed,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 54,
                height: 54,
                child: Icon(icon, color: fg, size: 24),
              ),
            ),
          ),
          if (badgeCount > 0)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.redAccent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  badgeCount > 9 ? '9+' : '$badgeCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}


/// Small round button on top of the video (switch camera, zoom).
class _RoundTool extends StatelessWidget {
  const _RoundTool({required this.icon, required this.tooltip, required this.onPressed});

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: 0.5),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(11),
            child: Icon(icon, color: Colors.white, size: 24),
          ),
        ),
      ),
    );
  }
}
