import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../config/webrtc_config.dart';
import '../services/push_callkit_service.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/webrtc_service.dart';

class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.roomId,
    this.peerPersonalId,
  });

  final String roomId;
  final String? peerPersonalId;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  final SignalingService _signaling = SignalingService.instance;
  final WebRtcService _webrtc = WebRtcService();

  CallConnectionState _connectionState = CallConnectionState.initializing;
  String? _errorMessage;
  bool _isCleaningUp = false;
  bool _isEnding = false;
  bool _wasConnected = false;
  Timer? _disconnectCloseTimer;

  // Draggable local PiP position
  Offset? _pipOffset;
  static const double _pipWidth = 128;
  static const double _pipHeight = 180;

  @override
  void initState() {
    super.initState();
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(true);
    _startCallSession();
  }

  Future<void> _startCallSession() async {
    try {
      await _webrtc.initialize();
      await _webrtc.openLocalMedia();

      if (!mounted) return;
      setState(() {});

      _wireCallbacks();
      _signaling.joinRoom(widget.roomId);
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

  void _wireCallbacks() {
    _webrtc.onLocalIceCandidate = (candidate) {
      _signaling.sendIceCandidate(widget.roomId, candidate);
    };

    _webrtc.onConnectionStateChanged = (state) {
      if (!mounted) return;
      if (state == CallConnectionState.connected) {
        _wasConnected = true;
        _disconnectCloseTimer?.cancel();
      } else if (state == CallConnectionState.peerDisconnected && _wasConnected) {
        _disconnectCloseTimer?.cancel();
        _disconnectCloseTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) {
            _endCall(peerEnded: true);
          }
        });
      }
      setState(() => _connectionState = state);
    };

    _webrtc.onRemoteStreamChanged = () {
      if (!mounted) return;
      setState(() {});
    };

    _signaling.onRoomJoined = (roomId, peerCount, isInitiator) async {
      if (!mounted) return;
      if (isInitiator) {
        setState(() => _connectionState = CallConnectionState.connecting);
        try {
          final offer = await _webrtc.createOffer();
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
        final answer = await _webrtc.handleOffer(payload);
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
      setState(() {
        _connectionState = CallConnectionState.error;
        _errorMessage = message;
      });
    };
  }

  Future<void> _showPermissionDialog(MediaPermissionException error) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Camera & Microphone Required'),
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
    _disconnectCloseTimer?.cancel();

    // Leave only the WebRTC room while keeping the user's Personal ID socket connected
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
    _cleanupResources();
    super.dispose();
  }

  (String label, Color dotColor) _statusPresentation() {
    return switch (_connectionState) {
      CallConnectionState.initializing => ('Initializing...', Colors.amber),
      CallConnectionState.waitingForPeer => ('Waiting for peer...', Colors.amber),
      CallConnectionState.connecting => ('Connecting...', Colors.lightBlueAccent),
      CallConnectionState.connected => ('Connected', Colors.greenAccent),
      CallConnectionState.peerDisconnected => ('Peer disconnected', Colors.orangeAccent),
      CallConnectionState.roomFull => ('Room is full', Colors.redAccent),
      CallConnectionState.error => ('Connection issue', Colors.redAccent),
    };
  }

  @override
  Widget build(BuildContext context) {
    final (statusText, statusColor) = _statusPresentation();
    final hasRemote = _webrtc.hasRemoteVideo;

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
                // 1. Full-screen remote video view
                if (hasRemote)
                  RTCVideoView(
                    _webrtc.remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                else
                  _buildWaitingOverlay(statusText),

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
                                    ? 'ID ${widget.peerPersonalId}'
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

                // 3. Draggable Picture-in-Picture (PiP) local camera preview
                Positioned(
                  left: currentPip.dx,
                  top: currentPip.dy,
                  child: GestureDetector(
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
                      child: _webrtc.isCameraOff
                          ? const Center(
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
                          : RTCVideoView(
                              _webrtc.localRenderer,
                              mirror: _webrtc.isFrontCamera,
                              objectFit:
                                  RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                            ),
                    ),
                  ),
                ),

                // 4. Floating bottom control bar
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: padding.bottom + 24,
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
                          if (!kIsWeb)
                            _ControlButton(
                              icon: Icons.cameraswitch_rounded,
                              tooltip: 'Switch camera',
                              active: true,
                              onPressed: () async {
                                await _webrtc.switchCamera();
                                if (mounted) setState(() {});
                              },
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
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildWaitingOverlay(String statusText) {
    final subtitle = _errorMessage ??
        (widget.peerPersonalId != null
            ? 'Connecting with ID ${widget.peerPersonalId}...'
            : 'Share Room ${widget.roomId} to invite your peer.');

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0F172A), Color(0xFF1E1B4B)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _connectionState == CallConnectionState.error ||
                          _connectionState == CallConnectionState.roomFull
                      ? Icons.error_outline_rounded
                      : Icons.person_outline_rounded,
                  size: 56,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                statusText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 15,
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
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;
  final Color? backgroundColor;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ??
        (active
            ? Colors.white.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.92));
    final fg = iconColor ?? (active ? Colors.white : const Color(0xFF0F172A));

    return Tooltip(
      message: tooltip,
      child: Material(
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
    );
  }
}
