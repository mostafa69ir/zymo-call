import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'chat_storage_service.dart';
import 'contacts_service.dart';
import 'group_service.dart';
import 'profile_service.dart';
import 'secure_messaging.dart';
import 'signaling_service.dart';
import 'user_identity_service.dart';

/// Android message notifications made by the app itself (like WhatsApp):
/// sender, text, and a Reply box that sends without opening the app.
///
/// The push carries the sealed message; it is opened on the phone with the
/// keys saved there. A reply is sealed the same way and sent over HTTPS, then
/// saved in an "outbox" that the app adds to the chat when it next opens.
class MessageNotifications {
  MessageNotifications._();

  static final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static const String _channelId = 'zymo_messages';
  static const String _linesKey = 'zymo_notif_lines_v1';
  static const String _outboxKey = 'zymo_bg_outbox_v1';
  static const String _replyAction = 'reply';
  static const String _readAction = 'read';

  /// A chat the user asked to open from a notification (the app listens).
  static final ValueNotifier<String?> openChatRequest = ValueNotifier<String?>(null);

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static int _idFor(String chatKey) => chatKey.hashCode & 0x7fffffff;

  /// Sets up the plugin. In the app's main isolate also checks whether the app
  /// was opened by tapping a notification.
  static Future<void> init({bool background = false}) async {
    if (!supported || _ready) return;
    _ready = true;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_stat_notification'),
      ),
      onDidReceiveNotificationResponse: _onResponse,
      onDidReceiveBackgroundNotificationResponse: messageNotificationBackgroundResponse,
    );
    if (background) return;
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && response != null) {
        await _onResponse(response);
      }
    } catch (_) {}
  }

  // --- Showing ------------------------------------------------------------------

  /// Called from the push handler (app closed or in the background).
  static Future<void> showFromPush(Map<String, dynamic> data) async {
    if (!supported) return;
    await init(background: true);
    final myId = await UserIdentityService.getPersonalId();
    if (myId == null) return;
    await Future.wait([
      ContactsService.instance.ensureLoaded(),
      ProfileService.instance.ensureLoaded(),
      GroupService.instance.ensureLoaded(),
    ]);

    final fromId = '${data['fromId'] ?? ''}';
    if (fromId.isEmpty || fromId == myId) return;
    final msg = data['enc'] != null ? await SecureMessaging.openPushedMessage(data, myId: myId) : null;

    // Reactions, deletes and receipts don't need a notification.
    if (msg != null && msg.kind != null) return;

    final groupId = msg?.groupId ?? (GroupService.isGroupId('${data['groupId'] ?? ''}') ? '${data['groupId']}' : null);
    final chatKey = groupId != null ? GroupService.keyFor(groupId) : fromId;
    final sender = ContactsService.instance.displayNameFor(fromId);
    final text = msg?.previewText ?? 'New message';
    await _addLine(chatKey, sender, text);
    await _show(chatKey, myId: myId);
  }

  /// Called by the running app when a message arrives over its live
  /// connection while the app is in the background (no push comes then).
  static Future<void> showIncoming({
    required String chatKey,
    required String sender,
    required String text,
    required String myId,
  }) async {
    if (!supported) return;
    await init();
    await _addLine(chatKey, sender, text);
    await _show(chatKey, myId: myId);
  }

  /// "Missed call" notification for a call that rang while the app was in
  /// the background and was not answered (also puts the dot on the app icon).
  static Future<void> showMissedCall({
    required String chatKey,
    required String callerName,
    required bool isVideo,
    int count = 1,
  }) async {
    if (!supported) return;
    await init();
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'zymo_missed_calls',
        'Missed calls',
        channelDescription: 'Calls you did not answer',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        category: AndroidNotificationCategory.missedCall,
        autoCancel: true,
        number: count,
      ),
    );
    await _plugin.show(
      id: ('missed:$chatKey').hashCode & 0x7fffffff,
      title: isVideo ? 'Missed video call' : 'Missed voice call',
      body: callerName,
      notificationDetails: details,
      payload: jsonEncode({'chat': chatKey}),
    );
  }

  static Future<List<Map<String, dynamic>>> _lines(String chatKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final all = _readMap(prefs.getString(_linesKey));
    final list = all[chatKey];
    return list is List ? list.map((e) => Map<String, dynamic>.from(e as Map)).toList() : <Map<String, dynamic>>[];
  }

  static Map<String, dynamic> _readMap(String? raw) {
    if (raw == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<void> _addLine(String chatKey, String sender, String text, {bool mine = false}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final all = _readMap(prefs.getString(_linesKey));
    final list = (all[chatKey] is List) ? List<dynamic>.from(all[chatKey] as List) : <dynamic>[];
    list.add({'s': sender, 't': text, 'at': DateTime.now().millisecondsSinceEpoch, if (mine) 'me': true});
    while (list.length > 7) {
      list.removeAt(0);
    }
    all[chatKey] = list;
    await prefs.setString(_linesKey, jsonEncode(all));
  }

  static Future<void> _show(String chatKey, {required String myId}) async {
    final lines = await _lines(chatKey);
    if (lines.isEmpty) return;
    final isGroup = GroupService.isGroupKey(chatKey);
    final title = ContactsService.instance.displayNameFor(chatKey);
    const me = Person(name: 'You', key: 'me');
    final style = MessagingStyleInformation(
      me,
      conversationTitle: isGroup ? title : null,
      groupConversation: isGroup,
      messages: [
        for (final l in lines)
          Message(
            '${l['t']}',
            DateTime.fromMillisecondsSinceEpoch((l['at'] as num).toInt()),
            l['me'] == true ? null : Person(name: '${l['s']}', key: '${l['s']}'),
          ),
      ],
    );
    final details = AndroidNotificationDetails(
      _channelId,
      'Messages',
      channelDescription: 'New chat messages',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.message,
      styleInformation: style,
      actions: const [
        AndroidNotificationAction(
          _replyAction,
          'Reply',
          inputs: [AndroidNotificationActionInput(label: 'Message')],
          showsUserInterface: false,
          cancelNotification: false,
          semanticAction: SemanticAction.reply,
        ),
        AndroidNotificationAction(
          _readAction,
          'Mark as read',
          showsUserInterface: false,
          semanticAction: SemanticAction.markAsRead,
        ),
      ],
    );
    await _plugin.show(
      id: _idFor(chatKey),
      title: title,
      body: '${lines.last['t']}',
      notificationDetails: NotificationDetails(android: details),
      payload: jsonEncode({'chat': chatKey, 'me': myId}),
    );
  }

  /// Removes a chat's notification (when the chat is opened in the app).
  static Future<void> clearFor(String chatKey) async {
    if (!supported) return;
    try {
      await init();
      await _plugin.cancel(id: _idFor(chatKey));
      await _plugin.cancel(id: ('missed:$chatKey').hashCode & 0x7fffffff);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final all = _readMap(prefs.getString(_linesKey));
      if (all.remove(chatKey) != null) await prefs.setString(_linesKey, jsonEncode(all));
    } catch (_) {}
  }

  // --- Tapping and replying ---------------------------------------------------------

  static Future<void> _onResponse(NotificationResponse response) async {
    final payload = _readMap(response.payload);
    final chatKey = payload['chat']?.toString();
    if (chatKey == null || chatKey.isEmpty) return;
    if (response.actionId == _replyAction) {
      await handleReply(chatKey, response.input ?? '');
      // In the open app, put it in the chat right away.
      await drainOutbox();
    } else if (response.actionId == _readAction) {
      await clearFor(chatKey);
    } else {
      openChatRequest.value = chatKey;
    }
  }

  /// Seals and sends a reply typed into the notification.
  static Future<void> handleReply(String chatKey, String text) async {
    final body = text.trim();
    if (body.isEmpty) return;
    try {
      await _sendReply(chatKey, body);
    } catch (e) {
      debugPrint('[Notifications] reply failed: $e');
      final myId = await UserIdentityService.getPersonalId();
      if (myId == null) return;
      await _addLine(chatKey, 'You', '⚠️ Not sent. Open the app to send it.', mine: true);
      await _show(chatKey, myId: myId);
    }
  }

  static Future<void> _sendReply(String chatKey, String body) async {
    await init(background: true);
    final myId = await UserIdentityService.getPersonalId();
    if (myId == null) return;
    await GroupService.instance.ensureLoaded();
    final groupId = GroupService.idFromKey(chatKey);
    final msg = ChatMessage(
      id: const Uuid().v4(),
      fromId: myId,
      toId: chatKey,
      groupId: groupId,
      text: body,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    final error = await SecureMessaging.sendWithoutSocket(msg, await SignalingService.instance.authHeaders());
    if (error != null) {
      await _addLine(chatKey, 'You', '⚠️ $error', mine: true);
      await _show(chatKey, myId: myId);
      return;
    }
    // Saved for the app, which adds it to the chat when it opens.
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final outbox = prefs.getStringList(_outboxKey) ?? <String>[];
    outbox.add(jsonEncode(msg.copyWith(status: 'sent').toJson()));
    await prefs.setStringList(_outboxKey, outbox);
    // Like WhatsApp: the reply shows in the notification, then it goes quiet.
    await _addLine(chatKey, 'You', body, mine: true);
    await _show(chatKey, myId: myId);
  }

  /// Adds replies sent from notifications to the chats (main app only).
  static Future<void> drainOutbox() async {
    if (!supported) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final outbox = prefs.getStringList(_outboxKey) ?? const <String>[];
      if (outbox.isEmpty) return;
      await prefs.remove(_outboxKey);
      final myId = await UserIdentityService.getPersonalId();
      if (myId == null) return;
      for (final raw in outbox) {
        try {
          final msg = ChatMessage.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
          await ChatStorageService.instance.addMessage(msg, myPersonalId: myId);
        } catch (_) {}
      }
    } catch (_) {}
  }
}

/// Reply / "Mark as read" pressed while the app is closed (own isolate).
@pragma('vm:entry-point')
Future<void> messageNotificationBackgroundResponse(NotificationResponse response) async {
  // This runs in its own isolate: plugins (secure key storage, preferences,
  // notifications) must be registered here first, or every call fails.
  DartPluginRegistrant.ensureInitialized();
  try {
    final payload = jsonDecode(response.payload ?? '{}') as Map<String, dynamic>;
    final chatKey = payload['chat']?.toString();
    if (chatKey == null || chatKey.isEmpty) return;
    if (response.actionId == MessageNotifications._replyAction) {
      await MessageNotifications.handleReply(chatKey, response.input ?? '');
    } else if (response.actionId == MessageNotifications._readAction) {
      await MessageNotifications.clearFor(chatKey);
    }
  } catch (e) {
    debugPrint('[Notifications/BG] $e');
    try {
      final payload = jsonDecode(response.payload ?? '{}') as Map<String, dynamic>;
      final chatKey = payload['chat']?.toString();
      final myId = await UserIdentityService.getPersonalId();
      if (chatKey != null && myId != null && response.actionId == MessageNotifications._replyAction) {
        await MessageNotifications._addLine(chatKey, 'You', '⚠️ Not sent. Open the app to send it.', mine: true);
        await MessageNotifications._show(chatKey, myId: myId);
      }
    } catch (_) {}
  }
}
