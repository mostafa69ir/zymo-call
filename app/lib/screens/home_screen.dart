import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../services/chat_storage_service.dart';
import '../services/contacts_service.dart';
import '../services/push_callkit_service.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/user_identity_service.dart';
import '../services/web_push_service.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_logo.dart';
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
  final ContactsService _contacts = ContactsService.instance;
  final Random _random = Random.secure();
  final Uuid _uuid = const Uuid();

  int _activeTabIndex = 0; // 0 = Chats, 1 = Contacts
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
    _contacts.changes.addListener(_onChatUpdated);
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
        final senderLabel = _contacts.displayNameFor(msg.fromId);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('$senderLabel: ${msg.text}'),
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
    _contacts.changes.removeListener(_onChatUpdated);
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

  Future<void> _showContactDialog({
    String? initialId,
    String? initialName,
    bool lockId = false,
  }) async {
    final idController = TextEditingController(text: initialId ?? '');
    final nameController = TextEditingController(text: initialName ?? '');
    String? errorMsg;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(initialName != null ? 'Edit Contact' : 'Add Contact'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: nameController,
                      autofocus: true,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Name',
                        hintText: 'e.g. Ali, Sara',
                        prefixIcon: Icon(Icons.person_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: idController,
                      enabled: !lockId,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: 'Personal ID (4–6 digits)',
                        hintText: 'e.g. 196900',
                        prefixIcon: const Icon(Icons.tag_rounded),
                        counterText: '',
                        errorText: errorMsg,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.emerald,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () async {
                    final id = idController.text.trim();
                    final name = nameController.text.trim();
                    if (name.isEmpty) {
                      setDialogState(() => errorMsg = 'Please enter a contact name.');
                      return;
                    }
                    if (!UserIdentityService.isValidPersonalId(id)) {
                      setDialogState(() => errorMsg = 'Personal ID must be 4 to 6 digits.');
                      return;
                    }
                    if (id == widget.personalId) {
                      setDialogState(() => errorMsg = 'You cannot add your own Personal ID.');
                      return;
                    }
                    await _contacts.saveContact(personalId: id, name: name);
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop();
                    }
                    _showSnackBar('Saved $name (ID $id) to Contacts.');
                  },
                  child: const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );

    idController.dispose();
    nameController.dispose();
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
    final targetLabel = _contacts.displayNameFor(targetId);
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
          title: Text('${isVideo ? 'Video' : 'Voice'} Calling $targetLabel'),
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
            '${_contacts.displayNameFor(callerId)} is calling you.',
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
        titleSpacing: 16,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ZymoLogo(size: 32),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Zymo Call',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    letterSpacing: -0.3,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: _isRegistered ? AppTheme.emerald : Colors.amber,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _isRegistered ? 'Online' : 'Connecting...',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: _isRegistered ? AppTheme.emerald : Colors.amber.shade700,
                        fontWeight: FontWeight.w600,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: isDark ? 'Light mode' : 'Dark mode',
            onPressed: widget.onToggleTheme,
            icon: Icon(isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
          ),
          TextButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AboutScreen()),
              );
            },
            style: TextButton.styleFrom(
              foregroundColor: colorScheme.onSurface,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            icon: const Icon(Icons.info_outline, size: 18),
            label: const Text('About'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 760;

                  // Compact WhatsApp-style Identity + Quick Connect panel
                  final identityBanner = Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(9),
                                decoration: BoxDecoration(
                                  color: AppTheme.emerald.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Icon(
                                  Icons.tag_rounded,
                                  color: AppTheme.emerald,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Your Personal ID',
                                      style: theme.textTheme.labelMedium?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    SelectableText(
                                      widget.personalId,
                                      style: theme.textTheme.headlineSmall?.copyWith(
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 4,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _copyPersonalId,
                                style: FilledButton.styleFrom(
                                  backgroundColor:
                                      AppTheme.emerald.withValues(alpha: 0.14),
                                  foregroundColor: AppTheme.emerald,
                                ),
                                icon: const Icon(Icons.copy_rounded, size: 17),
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
                                    size: 16,
                                    color: AppTheme.emerald,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Background alerts active',
                                    style: theme.textTheme.labelMedium?.copyWith(
                                      color: AppTheme.emerald,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              )
                            else if (WebPushService.isIosBrowserNotInstalled)
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.ios_share_rounded,
                                      size: 17,
                                      color: AppTheme.emerald,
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
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppTheme.emerald,
                                  side: BorderSide(
                                    color: AppTheme.emerald.withValues(alpha: 0.45),
                                  ),
                                ),
                                icon: const Icon(Icons.notifications_outlined, size: 17),
                                label: Text(
                                  _enablingWebPush
                                      ? 'Enabling Alerts...'
                                      : 'Enable Background Alerts',
                                ),
                              ),
                          ],
                          if (kIsWeb && widget.initialRoomId != null) ...[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: () => _enterCallRoom(
                                widget.initialRoomId!,
                                isVideoCall: widget.initialIsVideoCall,
                              ),
                              icon: const Icon(Icons.link_rounded, size: 18),
                              label: Text('Join Invite Room ${widget.initialRoomId}'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );

                  final connectCard = Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'New Chat or Call',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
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
                              hintText: 'Personal ID',
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: IconButton(
                                tooltip: 'Save to Contacts',
                                icon: const Icon(Icons.person_add_alt_1_outlined),
                                onPressed: () {
                                  final typed = _targetIdController.text.trim();
                                  _showContactDialog(
                                    initialId: typed.isNotEmpty ? typed : null,
                                  );
                                },
                              ),
                              counterText: '',
                              errorText: _validationError,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: _handleOpenChatFromInput,
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                                  label: const Text('Chat'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () =>
                                      _handleStartCallFromInput(isVideo: false),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    backgroundColor:
                                        AppTheme.emerald.withValues(alpha: 0.14),
                                    foregroundColor: AppTheme.emerald,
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
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    backgroundColor: AppTheme.emerald,
                                    foregroundColor: Colors.white,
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

                  final contactList = _contacts.getAll();

                  final chatsCard = Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: SegmentedButton<int>(
                                  segments: [
                                    ButtonSegment<int>(
                                      value: 0,
                                      label: Text(
                                        'Chats (${conversations.length})',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    ButtonSegment<int>(
                                      value: 1,
                                      label: Text(
                                        'Contacts (${contactList.length})',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                  selected: {_activeTabIndex},
                                  showSelectedIcon: false,
                                  onSelectionChanged: (sel) {
                                    setState(() => _activeTabIndex = sel.first);
                                  },
                                ),
                              ),
                              if (_activeTabIndex == 1) ...[
                                const SizedBox(width: 8),
                                IconButton.filledTonal(
                                  tooltip: 'Add Contact',
                                  onPressed: () => _showContactDialog(),
                                  style: IconButton.styleFrom(
                                    backgroundColor:
                                        AppTheme.emerald.withValues(alpha: 0.16),
                                    foregroundColor: AppTheme.emerald,
                                  ),
                                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 20),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Divider(height: 1),
                          if (_activeTabIndex == 0) ...[
                            if (conversations.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 34),
                                child: Center(
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.forum_outlined,
                                        size: 38,
                                        color: colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.5),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        'No conversations yet',
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Enter a Personal ID or pick a contact to start chatting.',
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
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
                                  final avatarColor = AppTheme.avatarColorFor(conv.peerId);
                                  final displayName = _contacts.displayNameFor(conv.peerId);
                                  return ListTile(
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                      vertical: 4,
                                    ),
                                    leading: CircleAvatar(
                                      radius: 22,
                                      backgroundColor: avatarColor.withValues(alpha: 0.16),
                                      child: Text(
                                        _contacts.avatarLabelFor(conv.peerId),
                                        style: TextStyle(
                                          color: avatarColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    title: Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            displayName,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 15,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          _formatShortTime(conv.lastTimestampMs),
                                          style: theme.textTheme.labelSmall?.copyWith(
                                            color: conv.unreadCount > 0
                                                ? AppTheme.emerald
                                                : colorScheme.onSurfaceVariant,
                                            fontWeight: conv.unreadCount > 0
                                                ? FontWeight.w700
                                                : FontWeight.normal,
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
                                              color: AppTheme.emerald,
                                              borderRadius: BorderRadius.circular(12),
                                            ),
                                            child: Text(
                                              '${conv.unreadCount}',
                                              style: const TextStyle(
                                                color: Colors.white,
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
                                      style: TextStyle(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: 'Voice Call',
                                          icon: const Icon(Icons.call_outlined, size: 20),
                                          color: AppTheme.emerald,
                                          onPressed: () =>
                                              _startCallTo(conv.peerId, isVideo: false),
                                        ),
                                        IconButton(
                                          tooltip: 'Video Call',
                                          icon: const Icon(Icons.videocam_outlined, size: 20),
                                          color: AppTheme.emerald,
                                          onPressed: () =>
                                              _startCallTo(conv.peerId, isVideo: true),
                                        ),
                                      ],
                                    ),
                                    onTap: () => _openChat(conv.peerId),
                                  );
                                },
                              ),
                          ] else ...[
                            if (contactList.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 34),
                                child: Center(
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.people_outline_rounded,
                                        size: 38,
                                        color: colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.5),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        'No contacts saved yet',
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Save friends with their Personal ID for one-tap chat and calling.',
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 14),
                                      FilledButton.icon(
                                        onPressed: () => _showContactDialog(),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: AppTheme.emerald,
                                          foregroundColor: Colors.white,
                                        ),
                                        icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                                        label: const Text('Add Contact'),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              ListView.separated(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: contactList.length,
                                separatorBuilder: (_, __) => const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  final contact = contactList[index];
                                  final avatarColor =
                                      AppTheme.avatarColorFor(contact.personalId);
                                  return ListTile(
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                      vertical: 4,
                                    ),
                                    leading: CircleAvatar(
                                      radius: 22,
                                      backgroundColor: avatarColor.withValues(alpha: 0.16),
                                      child: Text(
                                        _contacts.avatarLabelFor(contact.personalId),
                                        style: TextStyle(
                                          color: avatarColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    title: Text(
                                      contact.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                    ),
                                    subtitle: Text(
                                      'ID ${contact.personalId}',
                                      style: TextStyle(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: 'Voice Call',
                                          icon: const Icon(Icons.call_outlined, size: 20),
                                          color: AppTheme.emerald,
                                          onPressed: () => _startCallTo(
                                            contact.personalId,
                                            isVideo: false,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Video Call',
                                          icon: const Icon(Icons.videocam_outlined, size: 20),
                                          color: AppTheme.emerald,
                                          onPressed: () => _startCallTo(
                                            contact.personalId,
                                            isVideo: true,
                                          ),
                                        ),
                                        PopupMenuButton<String>(
                                          icon: const Icon(Icons.more_vert_rounded, size: 20),
                                          onSelected: (action) async {
                                            if (action == 'edit') {
                                              await _showContactDialog(
                                                initialId: contact.personalId,
                                                initialName: contact.name,
                                                lockId: true,
                                              );
                                            } else if (action == 'delete') {
                                              await _contacts.deleteContact(contact.personalId);
                                              _showSnackBar('Removed ${contact.name} from Contacts.');
                                            }
                                          },
                                          itemBuilder: (_) => const [
                                            PopupMenuItem(
                                              value: 'edit',
                                              child: Text('Edit name'),
                                            ),
                                            PopupMenuItem(
                                              value: 'delete',
                                              child: Text('Delete'),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                    onTap: () => _openChat(contact.personalId),
                                  );
                                },
                              ),
                          ],
                        ],
                      ),
                    ),
                  );

                  if (isWide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 4,
                          child: Column(
                            children: [
                              identityBanner,
                              const SizedBox(height: 16),
                              connectCard,
                            ],
                          ),
                        ),
                        const SizedBox(width: 20),
                        Expanded(flex: 6, child: chatsCard),
                      ],
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      identityBanner,
                      const SizedBox(height: 14),
                      connectCard,
                      const SizedBox(height: 14),
                      chatsCard,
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
