import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../config/app_info.dart';
import '../services/call_history_service.dart';
import '../services/chat_storage_service.dart';
import '../services/contacts_service.dart';
import '../services/e2ee_service.dart';
import '../services/keep_alive_service.dart';
import '../services/lock_screen_call_permission.dart';
import '../services/logout_service.dart';
import '../services/native_update_service.dart';
import '../services/block_service.dart';
import '../services/group_service.dart';
import '../services/terms_service.dart';
import '../services/message_notifications.dart';
import '../services/profile_service.dart';
import '../services/push_callkit_service.dart';
import '../services/recovery_service.dart';
import '../services/secure_messaging.dart';
import '../services/ringtone_service.dart';
import '../services/signaling_service.dart';
import '../services/update_checker.dart';
import '../services/user_identity_service.dart';
import '../services/web_push_service.dart';
import '../theme/app_theme.dart';
import '../widgets/recovery_code_dialog.dart';
import '../widgets/link_widgets.dart';
import '../widgets/no_browser_menu.dart';
import '../widgets/zymo_avatar.dart';
import '../widgets/zymo_logo.dart';
import 'about_screen.dart';
import 'blocked_screen.dart';
import 'new_group_screen.dart';
import 'profile_screen.dart';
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

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  final SignalingService _signaling = SignalingService.instance;
  final PushCallKitService _pushCallKit = PushCallKitService.instance;
  final ChatStorageService _chatStorage = ChatStorageService.instance;
  final ContactsService _contacts = ContactsService.instance;
  final CallHistoryService _callHistory = CallHistoryService.instance;
  final Random _random = Random.secure();
  final Uuid _uuid = const Uuid();

  int _navIndex = 0; // 0 = Chats, 1 = Calls, 2 = Contacts, 3 = Settings
  String _searchQuery = '';

  /// Chat list filter chip: 'all', 'unread' or 'favorites'.
  String _chatFilter = 'all';
  String? _selectedDesktopChatPeerId;

  String? _deviceId;
  bool _isRegistered = false;
  String? _registerError;

  // Account recovery
  final RecoveryService _recovery = RecoveryService.instance;
  String? _recoveryCode;
  bool _creatingBackup = false;
  bool _checkedBackupReminder = false;
  bool _webPushActive = false;
  bool _enablingWebPush = false;
  bool _handledAutoJoin = false;
  bool _handledInitialChat = false;

  // Outgoing call state
  String? _outgoingTargetId;
  String? _outgoingRoomId;
  bool _outgoingIsVideo = true;
  bool _isOutgoingDialogOpen = false;
  UpdateChecker? _updateChecker;
  bool _enteringCallFromDialog = false;

  // Incoming call dialog state
  String? _incomingCallUuid;
  bool _incomingIsVideo = true;
  // The call dialogs' own routes, so closing one never pops another screen
  // or dialog that happens to be on top (and never leaves it stuck).
  Route<dynamic>? _incomingDialogRoute;
  Route<dynamic>? _outgoingDialogRoute;
  // Calls that already ended (cancelled, missed, declined, answered): a late
  // duplicate "incoming call" for one of them is ignored.
  final Set<String> _endedCallUuids = <String>{};
  bool _isIncomingDialogOpen = false;
  Timer? _incomingRingTimeout;

  @override
  void initState() {
    super.initState();
    _callHistory.myPersonalId = widget.personalId;
    _chatStorage.changes.addListener(_refresh);
    _contacts.changes.addListener(_refresh);
    ProfileService.instance.changes.addListener(_refresh);
    GroupService.instance.changes.addListener(_refresh);
    WidgetsBinding.instance.addObserver(this);
    MessageNotifications.openChatRequest.addListener(_onNotificationOpen);
    // Opened by tapping a message notification before this screen existed.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (kIsWeb) WebPushService.clearBadge('start');
      _onNotificationOpen();
      await TermsService.askIfNeeded(context);
      if (mounted) await LockScreenCallPermission.askIfNeeded(context);
    });
    _signaling.onAccountDeleted = () => LogoutService.wipeAndRestart();
    _callHistory.changes.addListener(_refresh);
    _recovery.changes.addListener(_loadRecoveryCode);
    _loadRecoveryCode();
    _setupSignalingAndPush();
    _updateChecker = UpdateChecker(
      onUpdateAvailable: _showUpdateAvailable,
      onNativeUpdateAvailable: _showNativeUpdateAvailable,
    )..start();

    if (widget.initialChatPeerId != null && !_handledInitialChat) {
      _handledInitialChat = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _openChat(widget.initialChatPeerId!);
        }
      });
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _loadRecoveryCode() async {
    final code = await _recovery.savedCode();
    if (mounted) setState(() => _recoveryCode = code);
  }

  /// Once per app start, and at most weekly, nudge users without a backup.
  Future<void> _maybeRemindBackup() async {
    if (_checkedBackupReminder) return;
    _checkedBackupReminder = true;
    if (!await _recovery.shouldRemind() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
            'Protect your ID: create a recovery code so you can get your account back on a new phone.'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: 'Set up', onPressed: _createBackup),
      ),
    );
  }

  Future<void> _createBackup() async {
    if (_creatingBackup) return;
    setState(() => _creatingBackup = true);
    try {
      final code = await _recovery.createBackup(widget.personalId);
      if (!mounted) return;
      await showRecoveryCodeDialog(
        context,
        personalId: widget.personalId,
        code: code,
        requireConfirm: true,
      );
    } on RecoveryError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), behavior: SnackBarBehavior.floating),
      );
    } finally {
      if (mounted) setState(() => _creatingBackup = false);
    }
  }

  Future<void> _openRecoverySettings() async {
    final code = _recoveryCode;
    if (code == null) return _createBackup();
    await showRecoveryCodeDialog(
      context,
      personalId: widget.personalId,
      code: code,
      onCreateNew: () async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Create a new recovery code?'),
            content: const Text('Your current recovery code will stop working.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Create new code'),
              ),
            ],
          ),
        );
        if (confirmed == true) await _createBackup();
      },
    );
  }

  /// Android: stay connected in the background so calls ring without Google
  /// push (blocked in Iran). Asks once to lift the phone's battery limit.
  Future<void> _startKeepAlive() async {
    if (!KeepAliveService.isSupported) return;
    // Android 13+: the incoming-call screen and "Ready for calls" need it.
    await Permission.notification.request();
    await KeepAliveService.start();
    if (!await KeepAliveService.shouldAskBatteryExemption() || !mounted) return;
    final allow = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Get calls in the background'),
        content: const Text(
          'To ring when Zymo Call is closed, the phone must not put it to sleep. '
          'On the next screen, choose "Allow".\n\n'
          'برای اینکه وقتی Zymo Call بسته است تماس زنگ بخورد، گوشی نباید آن را به خواب ببرد. '
          'در صفحه‌ی بعد «Allow» را بزنید.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (allow == true) {
      await KeepAliveService.askBatteryExemption();
    } else {
      await KeepAliveService.skipBatteryExemption();
    }
  }

  void _setupSignalingAndPush() {
    _signaling.onConnected = () {
      if (mounted) setState(() {});
    };

    _signaling.onDisconnected = () {
      if (mounted) setState(() => _isRegistered = false);
    };

    _signaling.onRegisterError = (error) {
      if (mounted) setState(() => _registerError = error);
    };

    _signaling.onUserRegistered = (_) {
      if (!mounted) return;
      setState(() {
        _isRegistered = true;
        _registerError = null;
      });
      _maybeRemindBackup();
      _startKeepAlive();
      GroupService.instance.refresh();
      BlockService.instance.refresh();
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
          _callHistory.addLog(
            id: widget.initialCallUuid ?? _uuid.v4(),
            peerId: widget.initialCallerId!,
            isOutgoing: false,
            isVideo: widget.initialIsVideoCall,
            roomId: widget.initialRoomId,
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

    _signaling.onReceipt = (data) {
      final fromId = data['fromId']?.toString() ?? '';
      final type = data['type']?.toString() ?? '';
      final ids = (data['ids'] is List)
          ? (data['ids'] as List).map((e) => '$e').toList()
          : const <String>[];
      if (fromId.isEmpty || ids.isEmpty) return;
      _chatStorage.applyReceipt(fromId, ids, type);
    };

    _signaling.onNewMessage = (data) async {
      final msg = await SecureMessaging.receive(data, myId: widget.personalId);
      if (msg == null) return;
      // Someone I blocked (the server already stops these; this is a backup).
      if (msg.groupId == null && BlockService.instance.isBlocked(msg.fromId)) return;
      final added = await _chatStorage.addMessage(
        msg,
        myPersonalId: widget.personalId,
      );
      // Second grey tick on the sender's side: it reached this device.
      // (Group messages have no receipts.)
      if (added && msg.fromId != widget.personalId && msg.groupId == null) {
        _signaling.sendReceipt(msg.fromId, [msg.id], 'delivered');
      }
      if (!added || !mounted) return;

      final chatKey = msg.chatKey(widget.personalId);
      // App in the background with its connection still alive (Android keeps
      // it running): no push is sent, so show the notification here.
      if (msg.fromId != widget.personalId &&
          msg.kind == null &&
          _appLifecycle != AppLifecycleState.resumed &&
          MessageNotifications.supported) {
        MessageNotifications.showIncoming(
          chatKey: chatKey,
          sender: _contacts.displayNameFor(msg.fromId),
          text: msg.previewText,
          myId: widget.personalId,
        );
        return;
      }
      if (msg.fromId != widget.personalId &&
          _chatStorage.activeOpenPeerId != chatKey) {
        final senderLabel = msg.groupId == null
            ? _contacts.displayNameFor(msg.fromId)
            : '${_contacts.displayNameFor(msg.fromId)} @ ${_contacts.displayNameFor(chatKey)}';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('$senderLabel: ${msg.previewText}'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              action: SnackBarAction(
                label: 'Open',
                onPressed: () => _openChat(chatKey),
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
      _enteringCallFromDialog = true;
      _dismissOutgoingDialog(keepScreenAwake: true);
      if (roomId != null && roomId.isNotEmpty && mounted) {
        _enterCallRoom(roomId, peerPersonalId: targetId, isVideoCall: isVideo);
      }
    };

    _signaling.onCallRejected = (data) {
      final targetId = data['targetId']?.toString() ?? _outgoingTargetId ?? 'User';
      _callHistory.callEnded(data['roomId']?.toString() ?? _outgoingRoomId, note: 'Declined');
      _dismissOutgoingDialog();
      _showSnackBar('${_contacts.displayNameFor(targetId)} declined the call.');
    };

    _signaling.onCallCancelled = (data) {
      RingtoneService.stop();
      final callUuid = data['callUuid']?.toString() ?? '';
      final callerId = data['callerId']?.toString() ?? '';
      if (!kIsWeb && callUuid.isNotEmpty) {
        _pushCallKit.endCall(callUuid);
      }
      if (callUuid.isNotEmpty) _endedCallUuids.add(callUuid);
      if (_isIncomingDialogOpen &&
          (callUuid.isEmpty || callUuid == _incomingCallUuid)) {
        if (callerId.isNotEmpty) {
          _callHistory.addLog(
            id: callUuid.isNotEmpty ? callUuid : _uuid.v4(),
            peerId: callerId,
            isOutgoing: false,
            isVideo: _incomingIsVideo,
            missed: true,
          );
          // Rang while the app was in the background: leave a notification
          // (and the dot on the app icon), like a missed phone call.
          if (_appLifecycle != AppLifecycleState.resumed && MessageNotifications.supported) {
            MessageNotifications.showMissedCall(
              chatKey: callerId,
              callerName: _contacts.displayNameFor(callerId),
              isVideo: _incomingIsVideo,
            );
          }
        }
        _dismissIncomingDialog();
        _showSnackBar('Missed call.');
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
    // End-to-end encryption key; its public half is registered with the server.
    final identityKey = await E2eeService.instance.ensureIdentity();
    _signaling.setIdentityKey(identityKey);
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
    _chatStorage.changes.removeListener(_refresh);
    _contacts.changes.removeListener(_refresh);
    ProfileService.instance.changes.removeListener(_refresh);
    GroupService.instance.changes.removeListener(_refresh);
    WidgetsBinding.instance.removeObserver(this);
    MessageNotifications.openChatRequest.removeListener(_onNotificationOpen);
    _callHistory.changes.removeListener(_refresh);
    _recovery.changes.removeListener(_loadRecoveryCode);
    _incomingRingTimeout?.cancel();
    RingtoneService.stop();
    RingtoneService.setKeepScreenOn(false);
    _searchController.dispose();
    _updateChecker?.dispose();
    super.dispose();
  }

  void _showUpdateAvailable(int latestBuild) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('A new version of Zymo Call is available.'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 30),
          action: SnackBarAction(
            label: 'Update',
            onPressed: () => UpdateChecker.applyUpdate(),
          ),
        ),
      );
  }

  /// Returns false when now is not a good moment (another screen or a call
  /// dialog is open); the checker will try again later.
  bool _showNativeUpdateAvailable(NativeRelease release) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (_isIncomingDialogOpen || _isOutgoingDialogOpen || (route != null && !route.isCurrent)) {
      return false;
    }
    final newVersion = release.version.isNotEmpty ? release.version : 'build ${release.build}';
    final message = StringBuffer(
      'Zymo Call $newVersion is available. You have ${AppInfo.fullVersion}.',
    );
    if (release.notes.isNotEmpty) {
      message
        ..write('\n\n')
        ..write(release.notes);
    }
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Update available'),
        content: Text(message.toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              NativeUpdateService.openDownload(release.url);
            },
            child: const Text('Download'),
          ),
        ],
      ),
    );
    return true;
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
    _showSnackBar('Your Personal ID (${widget.personalId}) copied');
  }

  bool get _isWideLayout => MediaQuery.of(context).size.width >= 820;

  /// Side rail instead of the bottom bar: any window wider than a phone
  /// (desktop, tablet, browser), like WhatsApp Desktop.
  bool get _showRail => MediaQuery.of(context).size.width >= 600;

  void _onNotificationOpen() {
    final key = MessageNotifications.openChatRequest.value;
    if (key == null || !mounted) return;
    MessageNotifications.openChatRequest.value = null;
    _openChat(key);
  }

  @override
  AppLifecycleState _appLifecycle = AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appLifecycle = state;
    // Replies sent from notifications while the app was in the background.
    if (state == AppLifecycleState.resumed) MessageNotifications.drainOutbox();
    // Web: a hidden page (iPhone home-screen app in the background) is frozen,
    // so the server must ring it and announce messages by push instead.
    if (kIsWeb && state == AppLifecycleState.resumed) WebPushService.clearBadge('resumed');
    if (kIsWeb) {
      _signaling.setAppState(
        foreground: state == AppLifecycleState.resumed || state == AppLifecycleState.inactive,
      );
    }
  }

  void _openChat(String peerId) {
    // Any window with the side rail keeps it: the chat opens beside it (next
    // to the list when wide, in place of the list when narrower).
    if (_showRail) {
      if (_navIndex != 0) _navIndex = 0;
      setState(() => _selectedDesktopChatPeerId = peerId);
      _chatStorage.markRead(peerId);
      return;
    }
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

  void _startCallTo(String targetId, {required bool isVideo}) {
    if (targetId == widget.personalId) {
      _showSnackBar('You cannot call your own Personal ID.');
      return;
    }

    final roomId = (100000 + _random.nextInt(900000)).toString();
    final callUuid = _uuid.v4();

    _outgoingTargetId = targetId;
    _outgoingRoomId = roomId;
    _outgoingIsVideo = isVideo;

    _callHistory.addLog(
      id: callUuid,
      peerId: targetId,
      isOutgoing: true,
      isVideo: isVideo,
      roomId: roomId,
    );

    _signaling.callUser(
      callerId: widget.personalId,
      targetId: targetId,
      roomId: roomId,
      callUuid: callUuid,
      callType: isVideo ? 'video' : 'audio',
    );

    _showOutgoingRingingDialog(targetId, roomId, callUuid, isVideo: isVideo);
  }

  Future<void> _showNewChatOrCallSheet({bool focusCall = false}) async {
    final idController = TextEditingController();
    String? errorMsg;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) {
        final contacts = _contacts.getAll();
        return StatefulBuilder(
          builder: (context, setSheetState) {
            void runAction(void Function(String id) action) {
              final id = idController.text.trim();
              if (!UserIdentityService.isValidPersonalId(id)) {
                setSheetState(() => errorMsg = 'Enter a valid 4 to 6 digit Personal ID.');
                return;
              }
              if (id == widget.personalId) {
                setSheetState(() => errorMsg = 'You cannot enter your own Personal ID.');
                return;
              }
              Navigator.of(sheetContext).pop();
              action(id);
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                16,
                20,
                MediaQuery.of(sheetContext).viewInsets.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.outlineVariant,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    focusCall ? 'New Call' : 'New Chat',
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (!focusCall) ...[
                    const SizedBox(height: 6),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(
                        backgroundColor: AppTheme.brandAccent,
                        child: Icon(Icons.group_add_rounded, color: Colors.white),
                      ),
                      title: const Text('New group', style: TextStyle(fontWeight: FontWeight.w600)),
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        final group = await Navigator.of(this.context).push<ZymoGroup>(
                          MaterialPageRoute(builder: (_) => NewGroupScreen(myPersonalId: widget.personalId)),
                        );
                        if (group != null && mounted) _openChat(group.key);
                      },
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextField(
                    controller: idController,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) {
                      if (errorMsg != null) setSheetState(() => errorMsg = null);
                    },
                    decoration: InputDecoration(
                      hintText: 'Enter Personal ID (4–6 digits)',
                      prefixIcon: const Icon(Icons.dialpad_rounded),
                      counterText: '',
                      errorText: errorMsg,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (!focusCall) ...[
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => runAction(_openChat),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.brandAccent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.chat_rounded, size: 18),
                            label: const Text('Chat'),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: () =>
                              runAction((id) => _startCallTo(id, isVideo: false)),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.emerald.withValues(alpha: 0.16),
                            foregroundColor: AppTheme.emerald,
                            padding: const EdgeInsets.symmetric(vertical: 13),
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
                              runAction((id) => _startCallTo(id, isVideo: true)),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.emerald,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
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
                  if (contacts.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text(
                      'Contacts',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: contacts.length,
                        itemBuilder: (context, index) {
                          final c = contacts[index];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: ZymoAvatar(personalId: c.personalId),
                            title: Text(c.name,
                                style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text('ID ${c.personalId}'),
                            trailing: focusCall
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.call_outlined,
                                            color: AppTheme.emerald),
                                        onPressed: () {
                                          Navigator.of(sheetContext).pop();
                                          _startCallTo(c.personalId, isVideo: false);
                                        },
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.videocam_outlined,
                                            color: AppTheme.emerald),
                                        onPressed: () {
                                          Navigator.of(sheetContext).pop();
                                          _startCallTo(c.personalId, isVideo: true);
                                        },
                                      ),
                                    ],
                                  )
                                : null,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              if (focusCall) {
                                _startCallTo(c.personalId, isVideo: true);
                              } else {
                                _openChat(c.personalId);
                              }
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );

    idController.dispose();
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
              title: Text(initialName != null ? 'Edit Contact' : 'New Contact'),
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
                        labelText: 'Personal ID',
                        hintText: '4 to 6 digits',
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
                    backgroundColor: AppTheme.brandAccent,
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
                    _showSnackBar('Saved $name to Contacts');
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

    _pushCallDialog(
      onRoute: (route) => _outgoingDialogRoute = route,
      builder: (dialogContext) {
        return AlertDialog(
          icon: Icon(
            isVideo ? Icons.videocam_rounded : Icons.call_rounded,
            size: 40,
            color: AppTheme.brandAccent,
          ),
          title: Text('${isVideo ? 'Video' : 'Voice'} Calling $targetLabel'),
          content: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(height: 8),
              CircularProgressIndicator(color: AppTheme.brandAccent),
              SizedBox(height: 16),
              Text('Ringing...', textAlign: TextAlign.center),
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
                _callHistory.callEnded(roomId, note: 'Cancelled');
                _dismissOutgoingDialog();
              },
              icon: const Icon(Icons.call_end_rounded),
              label: const Text('Cancel'),
            ),
          ],
        );
      },
    ).then((_) {
      _isOutgoingDialogOpen = false;
      _outgoingDialogRoute = null;
      RingtoneService.stop();
      if (!_enteringCallFromDialog) {
        RingtoneService.setKeepScreenOn(false);
      }
      _enteringCallFromDialog = false;
    });
  }

  /// Shows a call dialog and hands its route over right away. showDialog
  /// would only let us see the route once it is drawn, and nothing is drawn
  /// while the app is in the background: a call cancelled meanwhile could not
  /// close it, and it showed up, dead, when the app came back.
  Future<void> _pushCallDialog({
    required void Function(Route<dynamic> route) onRoute,
    required WidgetBuilder builder,
  }) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      builder: builder,
      barrierDismissible: false,
      barrierColor: Theme.of(context).dialogTheme.barrierColor ?? Colors.black54,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
    );
    onRoute(route);
    return navigator.push<void>(route);
  }

  /// Closes [route] wherever it is in the stack: pop when it is on top,
  /// otherwise remove it without touching the routes above it.
  void _closeDialogRoute(Route<dynamic>? route) {
    if (route == null || !route.isActive) return;
    final navigator = route.navigator;
    if (navigator == null) return;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  void _dismissOutgoingDialog({bool keepScreenAwake = false}) {
    RingtoneService.stop();
    if (!keepScreenAwake) {
      RingtoneService.setKeepScreenOn(false);
    }
    _isOutgoingDialogOpen = false;
    final route = _outgoingDialogRoute;
    _outgoingDialogRoute = null;
    if (mounted) _closeDialogRoute(route);
    _outgoingTargetId = null;
    _outgoingRoomId = null;
  }

  void _showIncomingCallDialog({
    required String callerId,
    required String roomId,
    required String callUuid,
    required bool isVideo,
  }) {
    if (_endedCallUuids.contains(callUuid)) return; // late duplicate of an ended call
    if (_isIncomingDialogOpen || !mounted) return;
    _isIncomingDialogOpen = true;
    _incomingCallUuid = callUuid;
    _incomingIsVideo = isVideo;
    RingtoneService.setKeepScreenOn(true);
    RingtoneService.startIncomingRingtone();

    _incomingRingTimeout?.cancel();
    _incomingRingTimeout = Timer(const Duration(seconds: 30), () {
      if (!kIsWeb) {
        _pushCallKit.endCall(callUuid);
      }
      _callHistory.addLog(
        id: callUuid,
        peerId: callerId,
        isOutgoing: false,
        isVideo: isVideo,
        missed: true,
      );
      _dismissIncomingDialog();
    });

    _pushCallDialog(
      onRoute: (route) => _incomingDialogRoute = route,
      builder: (dialogContext) {
        return AlertDialog(
          icon: Icon(
            isVideo ? Icons.video_call_rounded : Icons.phone_in_talk_rounded,
            size: 42,
            color: AppTheme.brandAccent,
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
                _callHistory.addLog(
                  id: callUuid,
                  peerId: callerId,
                  isOutgoing: false,
                  isVideo: isVideo,
                  missed: true,
                  declined: true,
                );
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
                backgroundColor: AppTheme.brandAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                if (!kIsWeb) {
                  _pushCallKit.endCall(callUuid);
                }
                _enteringCallFromDialog = true;
                _dismissIncomingDialog(keepScreenAwake: true);
                _callHistory.addLog(
                  id: callUuid,
                  peerId: callerId,
                  isOutgoing: false,
                  isVideo: isVideo,
                  roomId: roomId,
                );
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
      _incomingDialogRoute = null;
      _endedCallUuids.add(callUuid);
      _incomingCallUuid = null;
      RingtoneService.stop();
      if (!_enteringCallFromDialog) {
        RingtoneService.setKeepScreenOn(false);
      }
      _enteringCallFromDialog = false;
    });
  }

  void _dismissIncomingDialog({bool keepScreenAwake = false}) {
    _incomingRingTimeout?.cancel();
    RingtoneService.stop();
    if (!keepScreenAwake) {
      RingtoneService.setKeepScreenOn(false);
    }
    final uuid = _incomingCallUuid;
    if (uuid != null) _endedCallUuids.add(uuid);
    _isIncomingDialogOpen = false;
    _incomingCallUuid = null;
    final route = _incomingDialogRoute;
    _incomingDialogRoute = null;
    if (mounted) _closeDialogRoute(route);
  }

  void _enterCallRoom(
    String roomId, {
    String? peerPersonalId,
    bool isVideoCall = true,
  }) {
    if (CallScreen.isOpenFor(roomId)) return; // already in this call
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
    final now = DateTime.now();
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    // Like WhatsApp: today → time, yesterday → "Yesterday", this week → the
    // day's name, older → the date.
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final daysAgo = today.difference(day).inDays;
    if (daysAgo <= 0) return '$h:$m';
    if (daysAgo == 1) return 'Yesterday';
    if (daysAgo < 7) {
      const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      return names[dt.weekday - 1];
    }
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  // ===========================================================================
  // WhatsApp-style UI Builders
  // ===========================================================================

  Widget _buildSearchBar(bool isDark) {
    final query = _searchQuery.trim();
    final isNumericDirectId =
        UserIdentityService.isValidPersonalId(query) && query != widget.personalId;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              hintText: 'Search or enter Personal ID',
              prefixIcon: const Icon(Icons.search_rounded, size: 21),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 19),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
            ),
          ),
        ),
        if (isNumericDirectId)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.brandAccent.withValues(alpha: isDark ? 0.14 : 0.10),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(Icons.person_search_rounded, color: AppTheme.emerald, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _contacts.displayNameFor(query),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        'ID $query',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Save Contact',
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 20),
                  color: AppTheme.emerald,
                  onPressed: () => _showContactDialog(initialId: query),
                ),
                IconButton(
                  tooltip: 'Chat',
                  icon: const Icon(Icons.chat_rounded, size: 20),
                  color: AppTheme.emerald,
                  onPressed: () => _openChat(query),
                ),
                IconButton(
                  tooltip: 'Voice Call',
                  icon: const Icon(Icons.call_rounded, size: 20),
                  color: AppTheme.emerald,
                  onPressed: () => _startCallTo(query, isVideo: false),
                ),
                IconButton(
                  tooltip: 'Video Call',
                  icon: const Icon(Icons.videocam_rounded, size: 20),
                  color: AppTheme.emerald,
                  onPressed: () => _startCallTo(query, isVideo: true),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildChatsTab(bool isDark) {
    final everything = _chatStorage.getSummaries();
    final all = switch (_chatFilter) {
      'unread' => everything.where((c) => c.unreadCount > 0).toList(),
      'favorites' => everything.where((c) => c.favorite).toList(),
      _ => everything,
    };
    final q = _searchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? all
        : all.where((c) {
            final name = _contacts.displayNameFor(c.peerId).toLowerCase();
            return name.contains(q) ||
                c.peerId.contains(q) ||
                c.lastMessage.toLowerCase().contains(q);
          }).toList();

    final secondaryColor =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;

    Widget chip(String value, String label) {
      final selected = _chatFilter == value;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          shape: const StadiumBorder(),
          selectedColor: AppTheme.brandAccent.withValues(alpha: 0.22),
          labelStyle: TextStyle(
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            color: selected ? (isDark ? Colors.white : AppTheme.emeraldDark) : secondaryColor,
          ),
          onSelected: (_) => setState(() => _chatFilter = value),
        ),
      );
    }

    return Column(
      children: [
        _buildSearchBar(isDark),
        // Filter chips, like WhatsApp: All / Unread / Favourites.
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              chip('all', 'All'),
              chip('unread', 'Unread'),
              chip('favorites', 'Favorites'),
            ],
          ),
          ),
        ),
        if (kIsWeb && widget.initialRoomId != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              tileColor: AppTheme.brandAccent.withValues(alpha: 0.14),
              leading: const Icon(Icons.link_rounded, color: AppTheme.emerald),
              title: Text('Join Invite Room ${widget.initialRoomId}'),
              trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
              onTap: () => _enterCallRoom(
                widget.initialRoomId!,
                isVideoCall: widget.initialIsVideoCall,
              ),
            ),
          ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 52,
                          color: secondaryColor.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          q.isNotEmpty
                              ? 'No matching chats'
                              : _chatFilter == 'unread'
                                  ? 'No unread chats'
                                  : _chatFilter == 'favorites'
                                      ? 'No favorites yet'
                                      : 'No chats yet',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _chatFilter == 'favorites'
                              ? 'Long-press a chat and choose "Add to favorites".'
                              : 'Tap the new chat button or type a Personal ID in Search to start chatting.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: secondaryColor, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final conv = filtered[index];
                    final displayName = _contacts.displayNameFor(conv.peerId);
                    final isSelected =
                        _isWideLayout && _selectedDesktopChatPeerId == conv.peerId;
                    final fromMe = conv.lastFromId == widget.personalId;

                    return NoBrowserMenu(
                      child: InkWell(
                      onTap: () => _openChat(conv.peerId),
                      onLongPress: () => _showChatActions(conv),
                      // Right-click (computer): a small menu at the mouse.
                      onSecondaryTapDown: (d) => _showChatActions(conv, at: d.globalPosition),
                      child: Container(
                        color: isSelected
                            ? (isDark
                                ? AppTheme.darkElevated
                                : const Color(0xFFEEF3F4))
                            : Colors.transparent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        child: Row(
                          children: [
                            ZymoAvatar(personalId: conv.peerId, radius: 25),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 16,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        _formatShortTime(conv.lastTimestampMs),
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: conv.unreadCount > 0
                                              ? AppTheme.brandAccent
                                              : secondaryColor,
                                          fontWeight: conv.unreadCount > 0
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      if (fromMe &&
                                          !conv.lastMessage.startsWith('🚫') &&
                                          !conv.lastMessage.startsWith('📞') &&
                                          !conv.lastMessage.startsWith('📹')) ...[
                                        Icon(
                                          conv.lastStatus == 'sent'
                                              ? Icons.done_rounded
                                              : Icons.done_all_rounded,
                                          size: 16,
                                          color: conv.lastStatus == 'read'
                                              ? const Color(0xFF53BDEB)
                                              : secondaryColor,
                                        ),
                                        const SizedBox(width: 4),
                                      ],
                                      Expanded(
                                        child: Text(
                                          // In groups: "Sara: hello", like WhatsApp.
                                          GroupService.isGroupKey(conv.peerId) &&
                                                  !fromMe &&
                                                  conv.lastFromId.isNotEmpty
                                              ? '${_contacts.displayNameFor(conv.lastFromId)}: ${conv.lastMessage}'
                                              : conv.lastMessage,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: secondaryColor,
                                          ),
                                        ),
                                      ),
                                      if (conv.pinned) ...[
                                        const SizedBox(width: 6),
                                        Icon(Icons.push_pin_outlined, size: 17, color: secondaryColor),
                                      ],
                                      if (conv.unreadCount > 0) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          constraints: const BoxConstraints(
                                            minWidth: 21,
                                            minHeight: 21,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppTheme.brandAccent,
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          alignment: Alignment.center,
                                          child: Text(
                                            '${conv.unreadCount}',
                                            style: TextStyle(
                                              color: isDark
                                                  ? AppTheme.darkScaffold
                                                  : Colors.white,
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// Long-press (or right-click) a chat: pin, favourite, read state, delete.
  Future<void> _showChatActions(ConversationSummary conv, {Offset? at}) async {
    final name = _contacts.displayNameFor(conv.peerId);
    final action = at != null
        ? await _chatActionsMenu(conv, at)
        : await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            ListTile(
              leading: Icon(conv.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
              title: Text(conv.pinned ? 'Unpin chat' : 'Pin chat'),
              onTap: () => Navigator.of(sheetContext).pop('pin'),
            ),
            ListTile(
              leading: Icon(conv.favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded),
              title: Text(conv.favorite ? 'Remove from favorites' : 'Add to favorites'),
              onTap: () => Navigator.of(sheetContext).pop('favorite'),
            ),
            ListTile(
              leading: Icon(conv.unreadCount > 0 ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined),
              title: Text(conv.unreadCount > 0 ? 'Mark as read' : 'Mark as unread'),
              onTap: () => Navigator.of(sheetContext).pop('read'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
              title: const Text('Delete chat', style: TextStyle(color: Colors.redAccent)),
              onTap: () => Navigator.of(sheetContext).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'open':
        _openChat(conv.peerId);
      case 'pin':
        final ok = await _chatStorage.setPinned(conv.peerId, !conv.pinned);
        if (!ok) _showSnackBar('You can only pin up to 3 chats.');
      case 'favorite':
        await _chatStorage.setFavorite(conv.peerId, !conv.favorite);
      case 'read':
        conv.unreadCount > 0
            ? await _chatStorage.markRead(conv.peerId)
            : await _chatStorage.markUnread(conv.peerId);
      case 'delete':
        final confirm = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('Delete chat with $name?'),
            content: const Text('Messages in this chat will be deleted from this device.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Delete chat'),
              ),
            ],
          ),
        );
        if (confirm == true) {
          if (_selectedDesktopChatPeerId == conv.peerId) {
            setState(() => _selectedDesktopChatPeerId = null);
          }
          await _chatStorage.deleteConversation(conv.peerId);
        }
    }
  }

  /// Right-click menu next to the mouse (computers), like WhatsApp Desktop.
  Future<String?> _chatActionsMenu(ConversationSummary conv, Offset at) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    PopupMenuItem<String> item(String value, IconData icon, String text, {Color? color}) => PopupMenuItem(
          value: value,
          height: 40,
          child: Row(
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 12),
              Text(text, style: TextStyle(color: color)),
            ],
          ),
        );
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        item('open', Icons.chat_outlined, 'Open chat'),
        item('pin', conv.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            conv.pinned ? 'Unpin chat' : 'Pin chat'),
        item('favorite', conv.favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            conv.favorite ? 'Remove from favorites' : 'Add to favorites'),
        item('read', conv.unreadCount > 0 ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined,
            conv.unreadCount > 0 ? 'Mark as read' : 'Mark as unread'),
        const PopupMenuDivider(),
        item('delete', Icons.delete_outline_rounded, 'Delete chat', color: Colors.redAccent),
      ],
    );
  }

  Widget _buildCallsTab(bool isDark) {
    final logs = _callHistory.getAll();
    final secondaryColor =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;

    if (logs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.call_outlined,
                size: 52,
                color: secondaryColor.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 14),
              const Text(
                'No recent calls',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                'Tap the call button below to start a voice or video call.',
                textAlign: TextAlign.center,
                style: TextStyle(color: secondaryColor, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      itemCount: logs.length,
      itemBuilder: (context, index) {
        final log = logs[index];
        final displayName = _contacts.displayNameFor(log.peerId);
        final arrowIcon = log.isOutgoing
            ? Icons.call_made_rounded
            : Icons.call_received_rounded;
        final arrowColor = log.missed ? Colors.redAccent : AppTheme.brandAccent;

        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          leading: ZymoAvatar(personalId: log.peerId, radius: 24),
          title: Text(
            displayName,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 16,
              color: log.missed ? Colors.redAccent : null,
            ),
          ),
          subtitle: Row(
            children: [
              Icon(arrowIcon, size: 15, color: arrowColor),
              const SizedBox(width: 5),
              Text(
                _formatShortTime(log.timestampMs),
                style: TextStyle(color: secondaryColor, fontSize: 13),
              ),
            ],
          ),
          trailing: IconButton(
            tooltip: log.isVideo ? 'Video Call' : 'Voice Call',
            icon: Icon(
              log.isVideo ? Icons.videocam_outlined : Icons.call_outlined,
              color: AppTheme.brandAccent,
            ),
            onPressed: () => _startCallTo(log.peerId, isVideo: log.isVideo),
          ),
          onTap: () => _openChat(log.peerId),
        );
      },
    );
  }

  Widget _buildContactsTab(bool isDark) {
    final all = _contacts.getAll();
    final q = _searchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? all
        : all.where((c) {
            return c.name.toLowerCase().contains(q) || c.personalId.contains(q);
          }).toList();
    final secondaryColor =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;

    return Column(
      children: [
        _buildSearchBar(isDark),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.people_outline_rounded,
                          size: 52,
                          color: secondaryColor.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          q.isEmpty ? 'No contacts yet' : 'No matching contacts',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Tap the button below to save a friend\'s Personal ID.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: secondaryColor, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final contact = filtered[index];
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      leading: ZymoAvatar(personalId: contact.personalId, radius: 24),
                      title: Text(
                        contact.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      subtitle: Text(
                        'ID ${contact.personalId}',
                        style: TextStyle(color: secondaryColor, fontSize: 13),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Voice Call',
                            icon: const Icon(
                              Icons.call_outlined,
                              color: AppTheme.brandAccent,
                              size: 21,
                            ),
                            onPressed: () =>
                                _startCallTo(contact.personalId, isVideo: false),
                          ),
                          IconButton(
                            tooltip: 'Video Call',
                            icon: const Icon(
                              Icons.videocam_outlined,
                              color: AppTheme.brandAccent,
                              size: 21,
                            ),
                            onPressed: () =>
                                _startCallTo(contact.personalId, isVideo: true),
                          ),
                          PopupMenuButton<String>(
                            icon: Icon(Icons.more_vert_rounded,
                                size: 20, color: secondaryColor),
                            onSelected: (action) async {
                              if (action == 'edit') {
                                await _showContactDialog(
                                  initialId: contact.personalId,
                                  initialName: contact.name,
                                  lockId: true,
                                );
                              } else if (action == 'delete') {
                                await _contacts.deleteContact(contact.personalId);
                                _showSnackBar('Removed ${contact.name}');
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'edit', child: Text('Edit name')),
                              PopupMenuItem(value: 'delete', child: Text('Delete')),
                            ],
                          ),
                        ],
                      ),
                      onTap: () => _openChat(contact.personalId),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSettingsTab(bool isDark) {
    final secondaryColor =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        // Profile row: photo, name, "about" and ID; tap to edit (like WhatsApp).
        Builder(builder: (context) {
          final me = ProfileService.instance.profileOf(widget.personalId);
          final myName = ProfileService.instance.nameOf(widget.personalId);
          final about = (me?.about ?? '').trim();
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            leading: ZymoAvatar(personalId: widget.personalId, radius: 28),
            title: Text(
              myName ?? 'Add your name',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: myName == null ? AppTheme.brandAccent : null,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (about.isNotEmpty)
                  Text(about, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: secondaryColor)),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: _isRegistered ? AppTheme.brandAccent : Colors.amber,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                      _isRegistered
                          ? 'ID ${widget.personalId} • Online'
                          : _registerError != null
                              ? 'ID ${widget.personalId} • Not connected: $_registerError'
                              : 'ID ${widget.personalId} • Connecting...',
                      style: TextStyle(color: secondaryColor),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: IconButton(
              tooltip: 'Copy Personal ID',
              icon: const Icon(Icons.copy_rounded, color: AppTheme.brandAccent),
              onPressed: _copyPersonalId,
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => ProfileScreen(personalId: widget.personalId)),
            ),
          );
        }),
        const Divider(),
        ListTile(
          leading: Icon(
            _recoveryCode == null ? Icons.key_off_outlined : Icons.key_rounded,
            color: _recoveryCode == null ? Colors.orange : secondaryColor,
          ),
          title: const Text('Account recovery'),
          subtitle: Text(
            _creatingBackup
                ? 'Creating recovery code...'
                : _recoveryCode == null
                    ? 'Not set up. Tap to create a recovery code'
                    : 'Recovery code saved. Tap to view',
            style: TextStyle(
              color: _recoveryCode == null ? Colors.orange.shade700 : secondaryColor,
            ),
          ),
          onTap: _creatingBackup ? null : _openRecoverySettings,
        ),
        ListTile(
          leading: Icon(
            isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            color: secondaryColor,
          ),
          title: const Text('Theme'),
          subtitle: Text(
            isDark ? 'Dark mode' : 'Light mode',
            style: TextStyle(color: secondaryColor),
          ),
          onTap: widget.onToggleTheme,
        ),
        if (kIsWeb)
          ListTile(
            leading: Icon(
              _webPushActive
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_outlined,
              color: _webPushActive ? AppTheme.brandAccent : secondaryColor,
            ),
            title: const Text('Background Call Alerts'),
            subtitle: Text(
              _webPushActive
                  ? 'Enabled for this browser'
                  : (WebPushService.isIosBrowserNotInstalled
                      ? 'On iPhone: Share → Add to Home Screen first'
                      : 'Tap to enable push notifications'),
              style: TextStyle(color: secondaryColor),
            ),
            onTap: _webPushActive || _enablingWebPush || !WebPushService.isSupported
                ? null
                : _handleEnableWebPush,
          ),
        ListTile(
          leading: Icon(Icons.info_outline_rounded, color: secondaryColor),
          title: const Text('About Zymo Call'),
          subtitle: Text(
            'Version ${AppInfo.version} • ${AppInfo.developerNameEn}',
            style: TextStyle(color: secondaryColor),
          ),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AboutScreen()),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.logout_rounded, color: Colors.redAccent),
          title: const Text('Log out', style: TextStyle(color: Colors.redAccent)),
          subtitle: Text(
            'Use another ID on this device',
            style: TextStyle(color: secondaryColor),
          ),
          onTap: _loggingOut ? null : _confirmLogout,
        ),
        const Divider(),
        ListTile(
          leading: Icon(Icons.block_rounded, color: secondaryColor),
          title: const Text('Blocked contacts'),
          subtitle: Text(
            BlockService.instance.all.isEmpty ? 'None' : '${BlockService.instance.all.length}',
            style: TextStyle(color: secondaryColor),
          ),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const BlockedScreen()),
          ),
        ),
        ListTile(
          leading: Icon(Icons.description_outlined, color: secondaryColor),
          title: const Text('Terms of Use'),
          onTap: () => openLink(AppInfo.termsUrl),
        ),
        ListTile(
          leading: Icon(Icons.privacy_tip_outlined, color: secondaryColor),
          title: const Text('Privacy Policy'),
          onTap: () => openLink(AppInfo.privacyUrl),
        ),
        ListTile(
          leading: const Icon(Icons.delete_forever_rounded, color: Colors.redAccent),
          title: const Text('Delete my account', style: TextStyle(color: Colors.redAccent)),
          subtitle: Text(
            'Delete ID ${widget.personalId} and its data from the server',
            style: TextStyle(color: secondaryColor),
          ),
          onTap: _loggingOut ? null : _confirmDeleteAccount,
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  /// Deletes this ID for good (Google Play requires an in-app way): the server
  /// forgets the ID, profile, photo, group memberships and waiting messages,
  /// then this device is wiped like a log out.
  Future<void> _confirmDeleteAccount() async {
    final id = widget.personalId;
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Delete your account?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This permanently deletes ID $id from Zymo Call: your profile name and photo, '
                'your group memberships and messages waiting for you. Chats on this device are '
                'deleted too. Anyone can take the ID $id afterwards. This cannot be undone.',
              ),
              const SizedBox(height: 14),
              Text('Type $id to confirm:'),
              TextField(
                controller: controller,
                keyboardType: TextInputType.number,
                autofocus: true,
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: controller.text.trim() == id ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Delete account'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (ok != true || !mounted) return;
    setState(() => _loggingOut = true);
    final res = await _signaling.request('delete-account', {'confirm': id});
    if (!mounted) return;
    if (res?['ok'] != true) {
      setState(() => _loggingOut = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('Could not delete the account. Check your internet and try again.'),
      ));
      return;
    }
    await LogoutService.wipeAndRestart();
  }

  bool _loggingOut = false;

  /// Log out so another ID can be used here. Without a recovery code the ID
  /// could never be used again, so one is made first if there is none.
  Future<void> _confirmLogout() async {
    if (_recoveryCode == null) {
      final create = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Create a recovery code first'),
          content: Text(
            'Without a recovery code you can never use ID ${widget.personalId} again '
            'after logging out. Create one and write it down.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Create recovery code'),
            ),
          ],
        ),
      );
      if (create != true || !mounted) return;
      await _createBackup();
      if (!mounted || _recoveryCode == null) return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Log out of ID ${widget.personalId}?'),
        content: const Text(
          'Chats, contacts and call history on this device will be deleted, '
          'and calls to this ID will no longer ring here.\n\n'
          'To use this ID again later, choose "restore with recovery code" '
          'and enter your ID and recovery code.',
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop(false);
              await _openRecoverySettings();
            },
            child: const Text('Show recovery code'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _loggingOut = true);
    await LogoutService.logout();
  }

  Widget _buildDesktopPlaceholder(bool isDark) {
    final secondaryColor =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;

    return Container(
      color: isDark ? AppTheme.darkCard : const Color(0xFFF7F8FA),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(36),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ZymoLogo(size: 84, withShadow: true),
                const SizedBox(height: 24),
                const Text(
                  'Zymo Call',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                Text(
                  'Send messages and make crystal-clear voice & video calls across iPhone, Android, and Web.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: secondaryColor, fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: 24),
                InkWell(
                  onTap: _copyPersonalId,
                  borderRadius: BorderRadius.circular(24),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      color: AppTheme.brandAccent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Your Personal ID: ${widget.personalId}',
                          style: const TextStyle(
                            color: AppTheme.emerald,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Icon(Icons.copy_rounded,
                            size: 16, color: AppTheme.emerald),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 36),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.lock_outline_rounded, size: 14, color: secondaryColor),
                    const SizedBox(width: 6),
                    Text(
                      'Peer-to-peer WebRTC • ${AppInfo.fullVersion}',
                      style: TextStyle(fontSize: 12, color: secondaryColor),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeftPane(bool isDark) {
    final totalUnread = _chatStorage.totalUnreadCount;
    final titles = ['Zymo Call', 'Calls', 'Contacts', 'Settings'];

    Widget? fab;
    if (_navIndex == 0) {
      fab = FloatingActionButton(
        tooltip: 'New Chat',
        onPressed: () => _showNewChatOrCallSheet(focusCall: false),
        child: const Icon(Icons.add_comment_rounded),
      );
    } else if (_navIndex == 1) {
      fab = FloatingActionButton(
        tooltip: 'New Call',
        onPressed: () => _showNewChatOrCallSheet(focusCall: true),
        child: const Icon(Icons.add_call),
      );
    } else if (_navIndex == 2) {
      fab = FloatingActionButton(
        tooltip: 'New Contact',
        onPressed: () => _showContactDialog(),
        child: const Icon(Icons.person_add_alt_1_rounded),
      );
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              titles[_navIndex],
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 22,
                color: _navIndex == 0 && !isDark
                    ? AppTheme.emeraldDark
                    : null,
              ),
            ),
            if (_navIndex == 0) ...[
              const SizedBox(width: 8),
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _isRegistered ? AppTheme.brandAccent : Colors.amber,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
        actions: [
          // Wide screens: "new chat / call / contact" sits in the header (the
          // side rail replaces the bottom bar and its round button).
          if (_showRail && fab != null)
            IconButton(
              tooltip: fab is FloatingActionButton ? fab.tooltip : null,
              onPressed: fab is FloatingActionButton ? fab.onPressed : null,
              icon: Icon(
                _navIndex == 1
                    ? Icons.add_call
                    : _navIndex == 2
                        ? Icons.person_add_alt_1_rounded
                        : Icons.add_comment_outlined,
                size: 22,
              ),
            ),
          if (_navIndex == 0)
            IconButton(
              tooltip: 'Copy My ID (${widget.personalId})',
              onPressed: _copyPersonalId,
              icon: const Icon(Icons.qr_code_rounded, size: 22),
            ),
          if (_navIndex == 1 && _callHistory.getAll().isNotEmpty)
            IconButton(
              tooltip: 'Clear call log',
              onPressed: () => _callHistory.clearAll(),
              icon: const Icon(Icons.delete_sweep_outlined, size: 22),
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'copy_id') {
                _copyPersonalId();
              } else if (value == 'theme') {
                widget.onToggleTheme();
              } else if (value == 'about') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AboutScreen()),
                );
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'copy_id',
                child: Text('Copy My ID (${widget.personalId})'),
              ),
              PopupMenuItem(
                value: 'theme',
                child: Text(isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode'),
              ),
              const PopupMenuItem(
                value: 'about',
                child: Text('About Zymo Call'),
              ),
            ],
          ),
        ],
      ),
      body: IndexedStack(
        index: _navIndex,
        children: [
          _buildChatsTab(isDark),
          _buildCallsTab(isDark),
          _buildContactsTab(isDark),
          _buildSettingsTab(isDark),
        ],
      ),
      floatingActionButton: _showRail ? null : fab,
      bottomNavigationBar: _showRail ? null : Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: isDark ? AppTheme.darkBorder : AppTheme.lightBorder,
            ),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _navIndex,
          onDestinationSelected: (i) => setState(() => _navIndex = i),
          destinations: [
            NavigationDestination(
              icon: Badge(
                isLabelVisible: totalUnread > 0,
                backgroundColor: AppTheme.brandAccent,
                label: Text('$totalUnread'),
                child: const Icon(Icons.chat_outlined),
              ),
              selectedIcon: Badge(
                isLabelVisible: totalUnread > 0,
                backgroundColor: AppTheme.brandAccent,
                label: Text('$totalUnread'),
                child: const Icon(Icons.chat_rounded),
              ),
              label: 'Chats',
            ),
            const NavigationDestination(
              icon: Icon(Icons.call_outlined),
              selectedIcon: Icon(Icons.call_rounded),
              label: 'Calls',
            ),
            const NavigationDestination(
              icon: Icon(Icons.people_outline_rounded),
              selectedIcon: Icon(Icons.people_rounded),
              label: 'Contacts',
            ),
            const NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings_rounded),
              label: 'Settings',
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (!_showRail) {
      return _buildLeftPane(isDark);
    }

    // Desktop / wide window: side rail + chat list + open chat.
    final totalUnread = _chatStorage.totalUnreadCount;
    final borderColor = isDark ? AppTheme.darkBorder : AppTheme.lightBorder;
    Widget railIcon(IconData icon, {int badge = 0}) => Badge(
          isLabelVisible: badge > 0,
          backgroundColor: AppTheme.brandAccent,
          label: Text('$badge'),
          child: Icon(icon),
        );

    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _navIndex,
            onDestinationSelected: (i) => setState(() => _navIndex = i),
            labelType: NavigationRailLabelType.none,
            minWidth: 64,
            groupAlignment: -1,
            backgroundColor: isDark ? AppTheme.darkCard : AppTheme.lightSearchFill,
            indicatorColor: AppTheme.brandAccent.withValues(alpha: 0.22),
            destinations: [
              NavigationRailDestination(
                icon: railIcon(Icons.chat_outlined, badge: totalUnread),
                selectedIcon: railIcon(Icons.chat_rounded, badge: totalUnread),
                label: const Text('Chats'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.call_outlined),
                selectedIcon: Icon(Icons.call_rounded),
                label: Text('Calls'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.people_outline_rounded),
                selectedIcon: Icon(Icons.people_rounded),
                label: Text('Contacts'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings_rounded),
                label: Text('Settings'),
              ),
            ],
          ),
          VerticalDivider(width: 1, thickness: 1, color: borderColor),
          // Medium window: rail + list, or rail + the open chat (with a back
          // arrow to the list).
          if (!_isWideLayout)
            Expanded(
              child: _selectedDesktopChatPeerId != null && _navIndex == 0
                  ? ChatScreen(
                      key: ValueKey('medium-$_selectedDesktopChatPeerId'),
                      myPersonalId: widget.personalId,
                      peerPersonalId: _selectedDesktopChatPeerId!,
                      embedded: true,
                      onBack: () => setState(() => _selectedDesktopChatPeerId = null),
                      onStartCall: (targetId, {required bool isVideo}) {
                        _startCallTo(targetId, isVideo: isVideo);
                      },
                    )
                  : _buildLeftPane(isDark),
            ),
          if (_isWideLayout)
            SizedBox(
              width: 400,
              child: _buildLeftPane(isDark),
            ),
          if (_isWideLayout)
            VerticalDivider(
            width: 1,
            thickness: 1,
            color: isDark ? AppTheme.darkBorder : AppTheme.lightBorder,
          ),
          if (_isWideLayout)
          Expanded(
            child: _selectedDesktopChatPeerId != null
                ? ChatScreen(
                    key: ValueKey(_selectedDesktopChatPeerId),
                    myPersonalId: widget.personalId,
                    peerPersonalId: _selectedDesktopChatPeerId!,
                    embedded: true,
                    onStartCall: (targetId, {required bool isVideo}) {
                      _startCallTo(targetId, isVideo: isVideo);
                    },
                  )
                : _buildDesktopPlaceholder(isDark),
          ),
        ],
      ),
    );
  }
}
