import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../services/chat_storage_service.dart';
import '../services/push_callkit_service.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/user_identity_service.dart';
import '../services/web_push_service.dart';
import 'about_screen.dart';
import 'call_screen.dart';
import 'chat_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.personalId,
    this.initialRoomId,
    this.initialCallerId,
    this.initialCallUuid,
    this.initialIsVideoCall = true,
    this.initialChatPeerId,
    this.autoJoinFromNotification = false,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final String personalId;
  final String? initialRoomId;
  final String? initialCallerId;
  final String? initialCallUuid;
  final bool initialIsVideoCall;
  final String? initialChatPeerId;
  final bool autoJoinFromNotification;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TextEditingController _targetIdController = TextEditingController();
  final SignalingService _signaling = SignalingService.instance;
  final PushCallKitService _pushCallKit = PushCallKitService.instance;
  final ChatStorageService _chatStorage = ChatStorageService.instance;
  final Random _random = Random.secure();
  final Uuid _uuid = const Uuid();

  String? _deviceId;
  bool _isRegistered = false;
  String? _validationError;
  bool _webPushActive = false;
  bool _enablingWebPush = false;
  bool _handledAutoJoin = false;
  bool _handledInitialChat = false;

  // Track active outgoing ringing call
  String? _outgoingTargetId;
  String? _outgoingRoomId;
  String? _outgoingCallUuid;
  bool _outgoingIsVideo = true;
  bool _isOutgoingDialogOpen = false;

  // Track active incoming call dialog
  String? _incomingCallUuid;
  bool _isIncomingDialogOpen = false;
  Timer? _incomingRingTimeout;

  @override
  void initState() {
    super.initState();
    _chatStorage.changes.addListener(_onChatUpdated);
    _setupSignalingAndPush();

    if (widget.initialChatPeerId != null && !_handledInitialChat) {
      _handledInitialChat = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _openChat(widget.initialChatPeerId!);
        }
      });
    }
  }

  void _onChatUpdated() {
    if (mounted) setState(() {});
  }

  void _setupSignalingAndPush() {
    _signaling.onConnected = () {
      if (mounted) setState(() {});
    };

    _signaling.onDisconnected = () {
      if (mounted) setState(() => _isRegistered = false);
    };

    _signaling.onUserRegistered = (_) {
      if (!mounted) return;
      setState(() => _isRegistered = true);
      if (widget.autoJoinFromNotification &&
          widget.initialRoomId != null &&
          !_handledAutoJoin) {
        _handledAutoJoin = true;
        if (widget.initialCallerId != null) {
          _signaling.acceptCall(
            callerId: widget.initialCallerId!,
            targetId: widget.personalId,
            roomId: widget.initialRoomId!,
            callUuid: widget.initialCallUuid ?? '',
            callType: widget.initialIsVideoCall ? 'video' : 'audio',
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _enterCallRoom(
              widget.initialRoomId!,
              peerPersonalId: widget.initialCallerId,
              isVideoCall: widget.initialIsVideoCall,
            );
          }
        });
      }
    };

    _signaling.onNewMessage = (data) async {
      final msg = ChatMessage.fromJson(data);
      final added = await _chatStorage.addMessage(
        msg,
        myPersonalId: widget.personalId,
      );
      if (!added || !mounted) return;

      if (msg.fromId != widget.personalId &&
          _chatStorage.activeOpenPeerId != msg.fromId) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('ID ${msg.fromId}: ${msg.text}'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              action: SnackBarAction(
                label: 'Open',
                onPressed: () => _openChat(msg.fromId),
              ),
            ),
          );
      }
    };

    _signaling.onIncomingCall = (data) {
      final callerId = data['callerId']?.toString() ?? 'Unknown';
      final roomId = data['roomId']?.toString() ?? '';
      final callUuid = data['callUuid']?.toString() ?? _uuid.v4();
      final isVideo = data['callType']?.toString() != 'audio';
      if (roomId.isEmpty) return;

      _showIncomingCallDialog(
        callerId: callerId,
        roomId: roomId,
        callUuid: callUuid,
        isVideo: isVideo,
      );

      if (!kIsWeb) {
        PushCallKitService.showNativeIncomingCall(
          callUuid: callUuid,
          callerId: callerId,
          roomId: roomId,
          isVideo: isVideo,
        );
      }
    };

    _signaling.onCallAccepted = (data) {
      final roomId = data['roomId']?.toString() ?? _outgoingRoomId;
      final targetId = data['targetId']?.toString() ?? _outgoingTargetId;
      final isVideo = data['callType'] != null
          ? data['callType'].toString() != 'audio'
          : _outgoingIsVideo;
      _dismissOutgoingDialog();
      if (roomId != null && roomId.isNotEmpty && mounted) {
        _enterCallRoom(roomId, peerPersonalId: targetId, isVideoCall: isVideo);
      }
    };

    _signaling.onCallRejected = (data) {
      final targetId = data['targetId']?.toString() ?? _outgoingTargetId ?? 'User';
      _dismissOutgoingDialog();
      _showSnackBar('ID $targetId declined the call.');
    };

    _signaling.onCallCancelled = (data) {
      RingtoneService.stop();
      final callUuid = data['callUuid']?.toString() ?? '';
      if (!kIsWeb && callUuid.isNotEmpty) {
        _pushCallKit.endCall(callUuid);
      }
      if (_isIncomingDialogOpen &&
          (callUuid.isEmpty || callUuid == _incomingCallUuid)) {
        _dismissIncomingDialog();
        _showSnackBar('Caller cancelled the call.');
      }
    };

    _signaling.onCallError = (message) {
      _dismissOutgoingDialog();
      _showSnackBar(message);
    };

    if (!kIsWeb) {
      _pushCallKit.onTokensUpdated = (fcmToken, apnsVoipToken) {
        _registerWithServer(fcmToken: fcmToken, apnsVoipToken: apnsVoipToken);
      };
      _pushCallKit.onCallDismissedFromNative = () {
        _dismissIncomingDialog();
      };
    }

    _initDeviceAndRegister();
  }

  Future<void> _initDeviceAndRegister() async {
    _deviceId = await UserIdentityService.getOrCreateDeviceId();
    if (!mounted) return;
    _registerWithServer(
      fcmToken: _pushCallKit.fcmToken,
      apnsVoipToken: _pushCallKit.apnsVoipToken,
    );

    if (kIsWeb) {
      await _syncExistingWebPush();
    }
  }

  Future<void> _syncExistingWebPush() async {
    final existing = await WebPushService.getExistingSubscription();
    if (!mounted) return;
    if (existing != null) {
      setState(() => _webPushActive = true);
      _registerWithServer(webPushSubscription: existing);
    }
  }

  Future<void> _handleEnableWebPush() async {
    setState(() => _enablingWebPush = true);
    final subscription = await WebPushService.enableAndSubscribe();
    if (!mounted) return;
    setState(() {
      _enablingWebPush = false;
      _webPushActive = subscription != null;
    });
    if (subscription != null) {
      _registerWithServer(webPushSubscription: subscription);
      _showSnackBar('Background alerts enabled!');
    } else {
      _showSnackBar(
        WebPushService.permission == 'denied'
            ? 'Notification permission was blocked in browser settings.'
            : 'Could not enable notifications on this browser.',
      );
    }
  }

  void _registerWithServer({
    String? fcmToken,
    String? apnsVoipToken,
    Map<String, dynamic>? webPushSubscription,
  }) {
    _signaling.registerUser(
      personalId: widget.personalId,
      deviceId: _deviceId,
      fcmToken: fcmToken,
      apnsVoipToken: apnsVoipToken,
      webPushSubscription: webPushSubscription,
      platform: _pushCallKit.platformName,
    );
  }

  @override
  void dispose() {
    _chatStorage.changes.removeListener(_onChatUpdated);
    _incomingRingTimeout?.cancel();
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(false);
    _targetIdController.dispose();
    super.dispose();
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<void> _copyPersonalId() async {
    await Clipboard.setData(ClipboardData(text: widget.personalId));
    _showSnackBar('Your Personal ID (${widget.personalId}) copied to clipboard');
  }

  String? _validateTargetInput() {
    final targetId = _targetIdController.text.trim();
    if (!UserIdentityService.isValidPersonalId(targetId)) {
      setState(() {
        _validationError = 'Enter a valid 4 to 6 digit Personal ID.';
      });
      return null;
    }
    if (targetId == widget.personalId) {
      setState(() {
        _validationError = 'You cannot message or call your own Personal ID.';
      });
      return null;
    }
    setState(() => _validationError = null);
    return targetId;
  }

  void _handleOpenChatFromInput() {
    final targetId = _validateTargetInput();
    if (targetId != null) {
      _openChat(targetId);
    }
  }

  void _openChat(String peerId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          myPersonalId: widget.personalId,
          peerPersonalId: peerId,
          onStartCall: (targetId, {required bool isVideo}) {
            _startCallTo(targetId, isVideo: isVideo);
          },
        ),
      ),
    );
  }

  void _handleStartCallFromInput({required bool isVideo}) {
    final targetId = _validateTargetInput();
    if (targetId != null) {
      _startCallTo(targetId, isVideo: isVideo);
    }
  }

  void _startCallTo(String targetId, {required bool isVideo}) {
    final roomId = (100000 + _random.nextInt(900000)).toString();
    final callUuid = _uuid.v4();

    _outgoingTargetId = targetId;
    _outgoingRoomId = roomId;
    _outgoingCallUuid = callUuid;
    _outgoingIsVideo = isVideo;

    _signaling.callUser(
      callerId: widget.personalId,
      targetId: targetId,
      roomId: roomId,
      callUuid: callUuid,
      callType: isVideo ? 'video' : 'audio',
    );

    _showOutgoingRingingDialog(targetId, roomId, callUuid, isVideo: isVideo);
  }

  void _showOutgoingRingingDialog(
    String targetId,
    String roomId,
    String callUuid, {
    required bool isVideo,
  }) {
    _isOutgoingDialogOpen = true;
    RingtoneService.setKeepScreenOn(true);
    RingtoneService.startOutgoingRingback();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(
            isVideo ? Icons.videocam_rounded : Icons.call_rounded,
            size: 40,
            color: colorScheme.primary,
          ),
          title: Text('${isVideo ? 'Video' : 'Voice'} Calling ID $targetId'),
          content: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(height: 8),
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text(
                'Ringing recipient device...',
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                _signaling.cancelCall(
                  callerId: widget.personalId,
                  targetId: targetId,
                  roomId: roomId,
                  callUuid: callUuid,
                );
                _dismissOutgoingDialog();
              },
              icon: const Icon(Icons.call_end_rounded),
              label: const Text('Cancel Call'),
            ),
          ],
        );
      },
    ).then((_) {
      _isOutgoingDialogOpen = false;
      RingtoneService.stop();
      RingtoneService.setKeepScreenOn(false);
    });
  }

  void _dismissOutgoingDialog() {
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(false);
    if (_isOutgoingDialogOpen && mounted) {
      _isOutgoingDialogOpen = false;
      Navigator.of(context, rootNavigator: true).pop();
    }
    _outgoingTargetId = null;
    _outgoingRoomId = null;
    _outgoingCallUuid = null;
  }

  void _showIncomingCallDialog({
    required String callerId,
    required String roomId,
    required String callUuid,
    required bool isVideo,
  }) {
    if (_isIncomingDialogOpen || !mounted) return;
    _isIncomingDialogOpen = true;
    _incomingCallUuid = callUuid;
    RingtoneService.setKeepScreenOn(true);
    RingtoneService.startIncomingRingtone();

    _incomingRingTimeout?.cancel();
    _incomingRingTimeout = Timer(const Duration(seconds: 30), () {
      if (!kIsWeb) {
        _pushCallKit.endCall(callUuid);
      }
      _dismissIncomingDialog();
    });

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(
            isVideo ? Icons.video_call_rounded : Icons.phone_in_talk_rounded,
            size: 42,
            color: colorScheme.primary,
          ),
          title: Text('Incoming ${isVideo ? 'Video' : 'Voice'} Call'),
          content: Text(
            'Personal ID $callerId is calling you.',
            textAlign: TextAlign.center,
            style: Theme.of(dialogContext).textTheme.titleMedium,
          ),
          actionsAlignment: MainAxisAlignment.spaceEvenly,
          actions: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: Colors.redAccent),
              onPressed: () {
                if (!kIsWeb) {
                  _pushCallKit.endCall(callUuid);
                }
                _signaling.rejectCall(
                  callerId: callerId,
                  targetId: widget.personalId,
                  roomId: roomId,
                  callUuid: callUuid,
                );
                _dismissIncomingDialog();
              },
              icon: const Icon(Icons.call_end_rounded),
              label: const Text('Decline'),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.green,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                if (!kIsWeb) {
                  _pushCallKit.endCall(callUuid);
                }
                _dismissIncomingDialog();
                _signaling.acceptCall(
                  callerId: callerId,
                  targetId: widget.personalId,
                  roomId: roomId,
                  callUuid: callUuid,
                  callType: isVideo ? 'video' : 'audio',
                );
                _enterCallRoom(
                  roomId,
                  peerPersonalId: callerId,
                  isVideoCall: isVideo,
                );
              },
              icon: Icon(isVideo ? Icons.videocam_rounded : Icons.call_rounded),
              label: const Text('Accept'),
            ),
          ],
        );
      },
    ).then((_) {
      _incomingRingTimeout?.cancel();
      _isIncomingDialogOpen = false;
      _incomingCallUuid = null;
      RingtoneService.stop();
      RingtoneService.setKeepScreenOn(false);
    });
  }

  void _dismissIncomingDialog() {
    _incomingRingTimeout?.cancel();
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(false);
    if (_isIncomingDialogOpen && mounted) {
      _isIncomingDialogOpen = false;
      _incomingCallUuid = null;
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  void _enterCallRoom(
    String roomId, {
    String? peerPersonalId,
    bool isVideoCall = true,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CallScreen(
          roomId: roomId,
          peerPersonalId: peerPersonalId,
          isVideoCall: isVideoCall,
        ),
      ),
    );
  }

  String _formatShortTime(int timestampMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final conversations = _chatStorage.getSummaries();

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.forum_rounded, color: colorScheme.primary),
            const SizedBox(width: 8),
            const Text('Zymo Call'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Chip(
              avatar: Icon(
                Icons.circle,
                size: 10,
                color: _isRegistered ? Colors.green : Colors.amber,
              ),
              label: Text(
                _isRegistered ? 'Online' : 'Connecting...',
                style: theme.textTheme.labelSmall,
              ),
              visualDensity: VisualDensity.compact,
            ),
          ),
          IconButton(
            tooltip: isDark ? 'Switch to light mode' : 'Switch to dark mode',
            onPressed: widget.onToggleTheme,
            icon: Icon(isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded),
          ),
          TextButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AboutScreen()),
              );
            },
            icon: const Icon(Icons.info_outline, size: 18),
            label: const Text('About'),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 740;

                  final personalIdCard = Card(
                    elevation: 0,
                    color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                      side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.25)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.badge_rounded, color: colorScheme.primary),
                              const SizedBox(width: 8),
                              Text(
                                'Your Personal ID',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              SelectableText(
                                widget.personalId,
                                style: theme.textTheme.headlineLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 5,
                                  color: colorScheme.onPrimaryContainer,
                                ),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _copyPersonalId,
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                label: const Text('Copy'),
                              ),
                            ],
                          ),
                          if (kIsWeb) ...[
                            const SizedBox(height: 12),
                            if (_webPushActive)
                              Row(
                                children: [
                                  const Icon(
                                    Icons.notifications_active_rounded,
                                    size: 18,
                                    color: Colors.green,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Background alerts active',
                                      style: theme.textTheme.labelLarge?.copyWith(
                                        color: Colors.green,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            else if (WebPushService.isIosBrowserNotInstalled)
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: colorScheme.surface.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.ios_share_rounded,
                                      size: 18,
                                      color: colorScheme.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'iPhone: Tap Share → Add to Home Screen to enable background alerts.',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else if (WebPushService.isSupported)
                              OutlinedButton.icon(
                                onPressed: _enablingWebPush ? null : _handleEnableWebPush,
                                icon: const Icon(Icons.notifications_outlined, size: 18),
                                label: Text(
                                  _enablingWebPush
                                      ? 'Enabling Alerts...'
                                      : 'Enable Background Alerts',
                                ),
                              ),
                          ],
                          if (kIsWeb && widget.initialRoomId != null) ...[
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: () => _enterCallRoom(
                                widget.initialRoomId!,
                                isVideoCall: widget.initialIsVideoCall,
                              ),
                              icon: const Icon(Icons.link_rounded),
                              label: Text('Join Invite Room ${widget.initialRoomId}'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );

                  final connectCard = Card(
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                      side: BorderSide(color: colorScheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'New Message or Call',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _targetIdController,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.done,
                            maxLength: 6,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            onChanged: (_) {
                              if (_validationError != null) {
                                setState(() => _validationError = null);
                              }
                            },
                            decoration: InputDecoration(
                              labelText: 'Recipient Personal ID',
                              hintText: 'e.g. 482910',
                              prefixIcon: const Icon(Icons.dialpad_rounded),
                              counterText: '',
                              errorText: _validationError,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: _handleOpenChatFromInput,
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(vertical: 14),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: const Icon(Icons.chat_rounded, size: 18),
                                  label: const Text('Chat'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () =>
                                      _handleStartCallFromInput(isVideo: false),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(vertical: 14),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: const Icon(Icons.call_rounded, size: 18),
                                  label: const Text('Voice'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: () =>
                                      _handleStartCallFromInput(isVideo: true),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(vertical: 14),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: const Icon(Icons.videocam_rounded, size: 18),
                                  label: const Text('Video'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );

                  final recentChatsCard = Card(
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                      side: BorderSide(color: colorScheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                            child: Row(
                              children: [
                                Icon(Icons.chat_bubble_rounded,
                                    size: 20, color: colorScheme.primary),
                                const SizedBox(width: 8),
                                Text(
                                  'Recent Chats',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Divider(),
                          if (conversations.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Center(
                                child: Text(
                                  'No conversations yet. Enter a Personal ID above to chat or call.',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            )
                          else
                            ListView.separated(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: conversations.length,
                              separatorBuilder: (_, __) => const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final conv = conversations[index];
                                return ListTile(
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                  leading: CircleAvatar(
                                    backgroundColor: colorScheme.primaryContainer,
                                    child: Icon(
                                      Icons.person_rounded,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                  title: Row(
                                    children: [
                                      Text(
                                        'ID ${conv.peerId}',
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        _formatShortTime(conv.lastTimestampMs),
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      if (conv.unreadCount > 0) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: colorScheme.primary,
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: Text(
                                            '${conv.unreadCount}',
                                            style: TextStyle(
                                              color: colorScheme.onPrimary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  subtitle: Text(
                                    conv.lastMessage,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Voice Call',
                                        icon: const Icon(Icons.call_rounded, size: 20),
                                        onPressed: () =>
                                            _startCallTo(conv.peerId, isVideo: false),
                                      ),
                                      IconButton(
                                        tooltip: 'Video Call',
                                        icon: const Icon(Icons.videocam_rounded, size: 20),
                                        onPressed: () =>
                                            _startCallTo(conv.peerId, isVideo: true),
                                      ),
                                    ],
                                  ),
                                  onTap: () => _openChat(conv.peerId),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  );

                  if (isWide) {
                    return Column(
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 5, child: personalIdCard),
                            const SizedBox(width: 20),
                            Expanded(flex: 5, child: connectCard),
                          ],
                        ),
                        const SizedBox(height: 20),
                        recentChatsCard,
                      ],
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      personalIdCard,
                      const SizedBox(height: 16),
                      connectCard,
                      const SizedBox(height: 16),
                      recentChatsCard,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
