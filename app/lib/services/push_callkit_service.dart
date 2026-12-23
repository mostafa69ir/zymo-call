import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/entities/android_params.dart';
import 'package:flutter_callkit_incoming/entities/call_event.dart';
import 'package:flutter_callkit_incoming/entities/call_kit_params.dart';
import 'package:flutter_callkit_incoming/entities/ios_params.dart';
import 'package:flutter_callkit_incoming/entities/notification_params.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:uuid/uuid.dart';

import 'message_notifications.dart';

class IncomingCallPayload {
  const IncomingCallPayload({
    required this.callUuid,
    required this.callerId,
    required this.roomId,
    this.isVideo = true,
  });

  final String callUuid;
  final String callerId;
  final String roomId;
  final bool isVideo;
}

/// Top-level background FCM handler for Android/iOS when the app is
/// backgrounded or terminated. Triggers native full-screen CallKit UI.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (kIsWeb) return;

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (e) {
    debugPrint('[Push/BG] Firebase init skipped: $e');
  }

  final data = message.data;
  final type = data['type']?.toString() ?? '';
  final callUuid = data['callUuid']?.toString() ?? const Uuid().v4();
  final callerId = data['callerId']?.toString() ?? 'Unknown';
  final roomId = data['roomId']?.toString() ?? '';
  final isVideo = data['callType']?.toString() != 'audio';

  if (type == 'incoming_call' && roomId.isNotEmpty) {
    await PushCallKitService.showNativeIncomingCall(
      callUuid: callUuid,
      callerId: callerId,
      roomId: roomId,
      isVideo: isVideo,
    );
  } else if (type == 'call_cancelled' && callUuid.isNotEmpty) {
    await FlutterCallkitIncoming.endCall(callUuid);
  } else if (type == 'chat_message') {
    // The app shows it itself: sender, text and a Reply box.
    await MessageNotifications.showFromPush(Map<String, dynamic>.from(data));
  }
}

/// Manages FCM (Android), APNs VoIP PushKit (iOS), and native CallKit UI.
/// Completely no-ops on Flutter Web (`kIsWeb`) so web builds stay clean.
class PushCallKitService {
  PushCallKitService._();

  static final PushCallKitService instance = PushCallKitService._();

  String? _fcmToken;
  String? _apnsVoipToken;
  bool _initialized = false;

  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _foregroundMsgSub;
  StreamSubscription<CallEvent?>? _callkitEventSub;

  void Function(String? fcmToken, String? apnsVoipToken)? onTokensUpdated;
  void Function(IncomingCallPayload payload)? onCallAccepted;
  void Function(IncomingCallPayload payload)? onCallDeclined;
  VoidCallback? onCallDismissedFromNative;

  String? get fcmToken => _fcmToken;
  String? get apnsVoipToken => _apnsVoipToken;

  String get platformName {
    if (kIsWeb) return 'web';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => 'ios',
      TargetPlatform.macOS => 'macos',
      TargetPlatform.windows => 'windows',
      TargetPlatform.linux => 'linux',
      TargetPlatform.fuchsia => 'fuchsia',
    };
  }

  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    _initialized = true;

    _listenToCallKitEvents();
    await _initFirebaseMessaging();
    await _fetchIosVoipToken();
  }

  Future<void> _initFirebaseMessaging() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      _fcmToken = await messaging.getToken();
      debugPrint('[Push/FCM] Token acquired: ${_fcmToken != null}');
      onTokensUpdated?.call(_fcmToken, _apnsVoipToken);

      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) {
        _fcmToken = newToken;
        onTokensUpdated?.call(_fcmToken, _apnsVoipToken);
      });

      _foregroundMsgSub = FirebaseMessaging.onMessage.listen((message) {
        final data = message.data;
        final type = data['type']?.toString() ?? '';
        final callUuid = data['callUuid']?.toString() ?? const Uuid().v4();
        final callerId = data['callerId']?.toString() ?? 'Unknown';
        final roomId = data['roomId']?.toString() ?? '';

        if (type == 'incoming_call' && roomId.isNotEmpty) {
          showNativeIncomingCall(
            callUuid: callUuid,
            callerId: callerId,
            roomId: roomId,
          );
        } else if (type == 'call_cancelled' && callUuid.isNotEmpty) {
          endCall(callUuid);
        }
      });
    } catch (e) {
      // Graceful fallback when google-services.json / GoogleService-Info.plist is not yet configured
      debugPrint('[Push/FCM] Firebase not configured yet (app will still work via Socket.io): $e');
    }
  }

  Future<void> _fetchIosVoipToken() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      final token = await FlutterCallkitIncoming.getDevicePushTokenVoIP();
      if (token != null && token.toString().isNotEmpty) {
        _apnsVoipToken = token.toString();
        debugPrint('[Push/APNs] VoIP token acquired.');
        onTokensUpdated?.call(_fcmToken, _apnsVoipToken);
      }
    } catch (e) {
      debugPrint('[Push/APNs] Could not fetch VoIP token: $e');
    }
  }

  void _listenToCallKitEvents() {
    if (kIsWeb) return;

    _callkitEventSub = FlutterCallkitIncoming.onEvent.listen((CallEvent? event) {
      if (event == null) return;

      final body = event.body is Map ? Map<String, dynamic>.from(event.body as Map) : <String, dynamic>{};
      final extra = body['extra'] is Map ? Map<String, dynamic>.from(body['extra'] as Map) : <String, dynamic>{};

      final callUuid = body['id']?.toString() ?? extra['callUuid']?.toString() ?? '';
      final callerId = extra['callerId']?.toString() ?? body['handle']?.toString() ?? '';
      final roomId = extra['roomId']?.toString() ?? '';
      final isVideo = extra['callType']?.toString() != 'audio';

      final payload = IncomingCallPayload(
        callUuid: callUuid,
        callerId: callerId,
        roomId: roomId,
        isVideo: isVideo,
      );

      switch (event.event) {
        case Event.actionCallAccept:
          onCallDismissedFromNative?.call();
          if (roomId.isNotEmpty) {
            onCallAccepted?.call(payload);
          }
        case Event.actionCallDecline:
        case Event.actionCallTimeout:
          onCallDismissedFromNative?.call();
          if (roomId.isNotEmpty) {
            onCallDeclined?.call(payload);
          }
        case Event.actionCallEnded:
          onCallDismissedFromNative?.call();
        case Event.actionDidUpdateDevicePushTokenVoip:
          final voipToken = body['deviceTokenVoIP']?.toString();
          if (voipToken != null && voipToken.isNotEmpty) {
            _apnsVoipToken = voipToken;
            onTokensUpdated?.call(_fcmToken, _apnsVoipToken);
          }
        default:
          break;
      }
    });
  }

  /// Checks if the app was launched from a terminated state by tapping Accept on CallKit.
  Future<IncomingCallPayload?> checkPendingAcceptedCall() async {
    if (kIsWeb) return null;
    try {
      final calls = await FlutterCallkitIncoming.activeCalls();
      if (calls is List && calls.isNotEmpty) {
        final first = Map<String, dynamic>.from(calls.first as Map);
        final extra = first['extra'] is Map
            ? Map<String, dynamic>.from(first['extra'] as Map)
            : <String, dynamic>{};
        final roomId = extra['roomId']?.toString() ?? '';
        final callerId = extra['callerId']?.toString() ?? first['handle']?.toString() ?? '';
        final callUuid = first['id']?.toString() ?? '';
        final isVideo = extra['callType']?.toString() != 'audio';
        if (roomId.isNotEmpty) {
          return IncomingCallPayload(
            callUuid: callUuid,
            callerId: callerId,
            roomId: roomId,
            isVideo: isVideo,
          );
        }
      }
    } catch (e) {
      debugPrint('[CallKit] Error checking active calls: $e');
    }
    return null;
  }

  /// Displays native full-screen incoming call ring UI on Android and iOS CallKit.
  static Future<void> showNativeIncomingCall({
    required String callUuid,
    required String callerId,
    required String roomId,
    bool isVideo = true,
  }) async {
    if (kIsWeb) return;

    final params = CallKitParams(
      id: callUuid,
      nameCaller: 'ID $callerId',
      appName: 'Zymo Call',
      handle: callerId,
      type: isVideo ? 1 : 0, // 1 = Video call, 0 = Audio call
      duration: 30000,
      textAccept: 'Accept',
      textDecline: 'Decline',
      missedCallNotification: NotificationParams(
        showNotification: true,
        isShowCallback: false,
        subtitle: isVideo ? 'Missed video call' : 'Missed voice call',
      ),
      extra: <String, dynamic>{
        'callUuid': callUuid,
        'callerId': callerId,
        'roomId': roomId,
        'callType': isVideo ? 'video' : 'audio',
      },
      android: const AndroidParams(
        isCustomNotification: true,
        isShowLogo: false,
        // The phone's own ringtone (the one picked in its sound settings).
        ringtonePath: 'system_ringtone_default',
        backgroundColor: '#0B141A',
        actionColor: '#00A884',
        textColor: '#FFFFFF',
        incomingCallNotificationChannelName: 'Incoming Video Calls',
        missedCallNotificationChannelName: 'Missed Calls',
        isShowFullLockedScreen: true,
      ),
      ios: IOSParams(
        iconName: 'AppIcon',
        handleType: 'generic',
        supportsVideo: isVideo,
        maximumCallGroups: 1,
        maximumCallsPerCallGroup: 1,
        audioSessionMode: isVideo ? 'videoChat' : 'voiceChat',
        audioSessionActive: true,
        supportsDTMF: false,
        supportsHolding: false,
        supportsGrouping: false,
        supportsUngrouping: false,
        ringtonePath: 'system_ringtone_default',
      ),
    );

    await FlutterCallkitIncoming.showCallkitIncoming(params);
  }

  Future<void> endCall(String callUuid) async {
    if (kIsWeb || callUuid.isEmpty) return;
    try {
      await FlutterCallkitIncoming.endCall(callUuid);
    } catch (e) {
      debugPrint('[CallKit] endCall error: $e');
    }
  }

  Future<void> endAllCalls() async {
    if (kIsWeb) return;
    try {
      await FlutterCallkitIncoming.endAllCalls();
    } catch (e) {
      debugPrint('[CallKit] endAllCalls error: $e');
    }
  }

  void dispose() {
    _tokenRefreshSub?.cancel();
    _foregroundMsgSub?.cancel();
    _callkitEventSub?.cancel();
  }
}
