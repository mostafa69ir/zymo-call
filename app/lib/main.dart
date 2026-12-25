import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/call_screen.dart';
import 'screens/home_screen.dart';
import 'screens/setup_id_screen.dart';
import 'services/call_history_service.dart';
import 'services/chat_storage_service.dart';
import 'services/contacts_service.dart';
import 'services/push_callkit_service.dart';
import 'services/ringtone_service.dart';
import 'services/block_service.dart';
import 'services/group_service.dart';
import 'services/message_notifications.dart';
import 'services/profile_service.dart';
import 'services/signaling_service.dart';
import 'services/user_identity_service.dart';
import 'theme/app_theme.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Web: the app has its own right-click menus (chats, messages; text boxes
  // get Flutter's Cut / Copy / Paste), so the browser's menu (Back, Reload,
  // Save as…) is switched off everywhere, like WhatsApp Web.
  if (kIsWeb) {
    try {
      await BrowserContextMenu.disableContextMenu();
    } catch (_) {}
  }
  await ChatStorageService.instance.ensureLoaded();
  await ContactsService.instance.ensureLoaded();
  await ProfileService.instance.ensureLoaded();
  await GroupService.instance.ensureLoaded();
  await BlockService.instance.ensureLoaded();
  await CallHistoryService.instance.ensureLoaded();
  if (!kIsWeb) {
    await PushCallKitService.instance.initialize();
    await MessageNotifications.init();
    await MessageNotifications.drainOutbox();
  }
  runApp(const ZymoCallApp());
}

class ZymoCallApp extends StatefulWidget {
  const ZymoCallApp({super.key});

  @override
  State<ZymoCallApp> createState() => _ZymoCallAppState();
}

class _ZymoCallAppState extends State<ZymoCallApp> {
  ThemeMode _themeMode = ThemeMode.system;
  String? _personalId;
  bool _loadingIdentity = true;

  String? get _initialRoomId {
    if (!kIsWeb) return null;
    final room = Uri.base.queryParameters['room']?.trim();
    if (room == null || room.isEmpty) return null;
    final digitsOnly = room.replaceAll(RegExp(r'[^0-9]'), '');
    return digitsOnly.length == 6 ? digitsOnly : null;
  }

  String? get _initialCallerId {
    if (!kIsWeb) return null;
    final caller = Uri.base.queryParameters['caller']?.trim();
    if (caller == null || caller.isEmpty) return null;
    return caller;
  }

  String? get _initialCallUuid {
    if (!kIsWeb) return null;
    final uuid = Uri.base.queryParameters['callUuid']?.trim();
    return (uuid != null && uuid.isNotEmpty) ? uuid : null;
  }

  bool get _initialIsVideoCall {
    if (!kIsWeb) return true;
    return Uri.base.queryParameters['callType'] != 'audio';
  }

  String? get _initialChatPeerId {
    if (!kIsWeb) return null;
    final peer = Uri.base.queryParameters['chat']?.trim();
    return (peer != null && UserIdentityService.isValidPersonalId(peer)) ? peer : null;
  }

  bool get _autoJoinFromNotification {
    if (!kIsWeb) return false;
    return Uri.base.queryParameters['autojoin'] == '1';
  }

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final savedId = await UserIdentityService.getPersonalId();
    if (!mounted) return;

    setState(() {
      _personalId = savedId;
      _loadingIdentity = false;
    });

    if (!kIsWeb) {
      _wireGlobalCallKitHandlers();

      final pendingCall = await PushCallKitService.instance.checkPendingAcceptedCall();
      if (pendingCall != null && savedId != null) {
        _acceptAndJoinCall(pendingCall, savedId);
      }
    }
  }

  void _wireGlobalCallKitHandlers() {
    PushCallKitService.instance.onCallAccepted = (payload) {
      RingtoneService.stop();
      final myId = _personalId ?? SignalingService.instance.registeredPersonalId;
      if (myId != null) {
        _acceptAndJoinCall(payload, myId);
      }
    };

    PushCallKitService.instance.onCallDeclined = (payload) {
      RingtoneService.stop();
      final myId = _personalId ?? SignalingService.instance.registeredPersonalId ?? '';
      SignalingService.instance.rejectCall(
        callerId: payload.callerId,
        targetId: myId,
        roomId: payload.roomId,
        callUuid: payload.callUuid,
      );
    };
  }

  // Accepting from the call notification can arrive twice (the event, and
  // again as an "active call" when the tap relaunches the app).
  final Set<String> _acceptedRooms = <String>{};

  void _acceptAndJoinCall(IncomingCallPayload payload, String myPersonalId) {
    if (!_acceptedRooms.add(payload.roomId) || CallScreen.isOpenFor(payload.roomId)) return;
    SignalingService.instance.acceptCall(
      callerId: payload.callerId,
      targetId: myPersonalId,
      roomId: payload.roomId,
      callUuid: payload.callUuid,
      callType: payload.isVideo ? 'video' : 'audio',
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (CallScreen.isOpenFor(payload.roomId)) return;
      rootNavigatorKey.currentState?.push(
        MaterialPageRoute(
          builder: (_) => CallScreen(
            roomId: payload.roomId,
            peerPersonalId: payload.callerId,
            isVideoCall: payload.isVideo,
          ),
        ),
      );
    });
  }

  void _toggleThemeMode() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget homeWidget;
    if (_loadingIdentity) {
      homeWidget = const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    } else if (_personalId == null) {
      homeWidget = SetupIdScreen(
        onPersonalIdSaved: (newId) {
          setState(() => _personalId = newId);
        },
      );
    } else {
      homeWidget = HomeScreen(
        personalId: _personalId!,
        initialRoomId: _initialRoomId,
        initialCallerId: _initialCallerId,
        initialCallUuid: _initialCallUuid,
        initialIsVideoCall: _initialIsVideoCall,
        initialChatPeerId: _initialChatPeerId,
        autoJoinFromNotification: _autoJoinFromNotification,
        themeMode: _themeMode,
        onToggleTheme: _toggleThemeMode,
      );
    }

    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: 'Zymo Call',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: homeWidget,
    );
  }
}
