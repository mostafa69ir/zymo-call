import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../services/push_callkit_service.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/user_identity_service.dart';
import '../services/web_push_service.dart';
import 'call_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.personalId,
    this.initialRoomId,
    this.initialCallerId,
    this.initialCallUuid,
    this.autoJoinFromNotification = false,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final String personalId;
  final String? initialRoomId;
  final String? initialCallerId;
  final String? initialCallUuid;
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
  final Random _random = Random.secure();
  final Uuid _uuid = const Uuid();

  bool _isRegistered = false;
  String? _validationError;
  bool _webPushActive = false;
  bool _enablingWebPush = false;
  bool _handledAutoJoin = false;

  // Track active outgoing ringing call
  String? _outgoingTargetId;
  String? _outgoingRoomId;
  String? _outgoingCallUuid;
  bool _isOutgoingDialogOpen = false;

  // Track active incoming call dialog (shown in-app on Web, Android, Chromebook & iOS)
  String? _incomingCallUuid;
  bool _isIncomingDialogOpen = false;
  Timer? _incomingRingTimeout;

  @override
  void initState() {
    super.initState();
    _setupSignalingAndPush();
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
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _enterCallRoom(
              widget.initialRoomId!,
              peerPersonalId: widget.initialCallerId,
            );
          }
        });
      }
    };

    _signaling.onIncomingCall = (data) {
      final callerId = data['callerId']?.toString() ?? 'Unknown';
      final roomId = data['roomId']?.toString() ?? '';
      final callUuid = data['callUuid']?.toString() ?? _uuid.v4();
      if (roomId.isEmpty) return;

      // Always show the in-app incoming call dialog when the app is open
      // (essential on Chromebook where system notifications auto-hide after a few seconds)
      _showIncomingCallDialog(
        callerId: callerId,
        roomId: roomId,
        callUuid: callUuid,
      );

      if (!kIsWeb) {
        PushCallKitService.showNativeIncomingCall(
          callUuid: callUuid,
          callerId: callerId,
          roomId: roomId,
        );
      }
    };

    _signaling.onCallAccepted = (data) {
      final roomId = data['roomId']?.toString() ?? _outgoingRoomId;
      final targetId = data['targetId']?.toString() ?? _outgoingTargetId;
      _dismissOutgoingDialog();
      if (roomId != null && roomId.isNotEmpty && mounted) {
        _enterCallRoom(roomId, peerPersonalId: targetId);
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

    _registerWithServer(
      fcmToken: _pushCallKit.fcmToken,
      apnsVoipToken: _pushCallKit.apnsVoipToken,
    );

    if (kIsWeb) {
      _syncExistingWebPush();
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
      _showSnackBar('Background call notifications enabled!');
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
      fcmToken: fcmToken,
      apnsVoipToken: apnsVoipToken,
      webPushSubscription: webPushSubscription,
      platform: _pushCallKit.platformName,
    );
  }

  @override
  void dispose() {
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

  void _handleStartCall() {
    final targetId = _targetIdController.text.trim();
    if (!UserIdentityService.isValidPersonalId(targetId)) {
      setState(() {
        _validationError = 'Enter a valid 4 to 6 digit Recipient Personal ID.';
      });
      return;
    }
    if (targetId == widget.personalId) {
      setState(() {
        _validationError = 'You cannot call your own Personal ID.';
      });
      return;
    }

    setState(() => _validationError = null);

    final roomId = (100000 + _random.nextInt(900000)).toString();
    final callUuid = _uuid.v4();

    _outgoingTargetId = targetId;
    _outgoingRoomId = roomId;
    _outgoingCallUuid = callUuid;

    _signaling.callUser(
      callerId: widget.personalId,
      targetId: targetId,
      roomId: roomId,
      callUuid: callUuid,
    );

    _showOutgoingRingingDialog(targetId, roomId, callUuid);
  }

  void _showOutgoingRingingDialog(String targetId, String roomId, String callUuid) {
    _isOutgoingDialogOpen = true;
    RingtoneService.setKeepScreenOn(true);
    RingtoneService.startOutgoingRingback();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(Icons.ring_volume_rounded, size: 40, color: colorScheme.primary),
          title: Text('Calling ID $targetId'),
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
  }) {
    if (_isIncomingDialogOpen || !mounted) return;
    _isIncomingDialogOpen = true;
    _incomingCallUuid = callUuid;
    RingtoneService.setKeepScreenOn(true);
    RingtoneService.startIncomingRingtone();

    // Auto-stop ringtone and dismiss after 30 seconds so audio never gets stuck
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
          icon: Icon(Icons.video_call_rounded, size: 42, color: colorScheme.primary),
          title: const Text('Incoming Video Call'),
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
                );
                _enterCallRoom(roomId, peerPersonalId: callerId);
              },
              icon: const Icon(Icons.videocam_rounded),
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

  void _enterCallRoom(String roomId, {String? peerPersonalId}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CallScreen(
          roomId: roomId,
          peerPersonalId: peerPersonalId,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_rounded, color: colorScheme.primary),
            const SizedBox(width: 8),
            const Text('Zymo Call'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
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
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 720;

                  final personalIdCard = Card(
                    elevation: 0,
                    color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.25)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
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
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              SelectableText(
                                widget.personalId,
                                style: theme.textTheme.displaySmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 6,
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
                          const SizedBox(height: 12),
                          Text(
                            kIsWeb
                                ? 'Share this permanent ID. Enable background alerts to receive call notifications even when this app is closed.'
                                : 'Share this permanent ID. Incoming calls will ring your phone even when the app is closed.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (kIsWeb) ...[
                            const SizedBox(height: 14),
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
                                      'Background call alerts active',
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
                                        'iPhone: Tap Share → Add to Home Screen, then open from Home Screen to enable background call alerts.',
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
                                      : 'Enable Background Call Alerts',
                                ),
                              ),
                          ],
                          if (kIsWeb && widget.initialRoomId != null) ...[
                            const SizedBox(height: 16),
                            OutlinedButton.icon(
                              onPressed: () => _enterCallRoom(widget.initialRoomId!),
                              icon: const Icon(Icons.link_rounded),
                              label: Text('Join Invite Room ${widget.initialRoomId}'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );

                  final callCard = Card(
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: BorderSide(color: colorScheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Make a Direct Call',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Enter the recipient\'s 4 to 6 digit Personal ID to ring their device.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 20),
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
                            onSubmitted: (_) => _handleStartCall(),
                            decoration: InputDecoration(
                              labelText: 'Recipient Personal ID',
                              hintText: 'e.g. 482910',
                              prefixIcon: const Icon(Icons.dialpad_rounded),
                              counterText: '',
                              errorText: _validationError,
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: _handleStartCall,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.videocam_rounded),
                            label: const Text(
                              'Call',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );

                  if (isWide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 5, child: personalIdCard),
                        const SizedBox(width: 28),
                        Expanded(flex: 5, child: callCard),
                      ],
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      personalIdCard,
                      const SizedBox(height: 20),
                      callCard,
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
