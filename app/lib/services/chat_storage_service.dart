import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'group_service.dart';
import 'link_preview_service.dart';

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.fromId,
    required this.toId,
    required this.text,
    required this.timestampMs,
    this.attachmentUrl,
    this.attachmentName,
    this.attachmentMime,
    this.attachmentSize,
    this.attachmentKey,
    this.attachmentNonce,
    this.mediaKind,
    this.durationMs,
    this.status,
    this.replyToId,
    this.replyToText,
    this.replyToFromId,
    this.linkPreview,
    this.groupId,
    this.reactions = const {},
    this.deleted = false,
    this.forwarded = false,
    this.readAcked = false,
    this.kind,
    this.targetId,
    this.value,
  });

  final String id;
  final String fromId;
  final String toId;
  final String text;
  final int timestampMs;
  final String? attachmentUrl;
  final String? attachmentName;
  final String? attachmentMime;
  final int? attachmentSize;

  /// AES-256-GCM key / nonce (base64) of an end-to-end encrypted attachment.
  /// Stored only on this device; the server only has the encrypted file.
  final String? attachmentKey;
  final String? attachmentNonce;

  /// 'voice' (voice message) or 'video_note' (round video message); null for
  /// ordinary photos and files. [durationMs] is the recording's length.
  final String? mediaKind;
  final int? durationMs;

  bool get isVoice => mediaKind == 'voice' && isEncryptedAttachment;
  bool get isVideoNote => mediaKind == 'video_note' && isEncryptedAttachment;

  /// My own messages: 'sent' (server has it), 'delivered' (reached their
  /// device) or 'read' (they opened the chat). Null for incoming messages and
  /// for messages saved before receipts existed.
  final String? status;

  /// The message this one replies to (a copy of its text for the quote).
  final String? replyToId;
  final String? replyToText;
  final String? replyToFromId;

  /// Title / picture of the first link, filled in by the sender's app.
  final LinkPreviewData? linkPreview;

  /// Set for messages of a group chat (the group's ID).
  final String? groupId;

  /// Key of the chat this message belongs to: the group, or the other person.
  String chatKey(String myPersonalId) {
    if (groupId != null) return GroupService.keyFor(groupId!);
    return fromId != myPersonalId ? fromId : toId;
  }

  /// Emoji reactions, by the Personal ID that reacted.
  final Map<String, String> reactions;

  /// "This message was deleted" (deleted for everyone by its sender).
  final bool deleted;
  final bool forwarded;

  /// Incoming messages: a read receipt was already sent for it.
  final bool readAcked;

  /// Control messages that change another message instead of showing:
  /// 'reaction' (value = emoji, empty to remove) or 'delete'. Never stored.
  final String? kind;
  final String? targetId;
  final String? value;

  bool get isControl => kind != null;
  bool get hasReply => replyToId != null && replyToId!.isNotEmpty;

  ChatMessage copyWith({
    String? status,
    Map<String, String>? reactions,
    bool? deleted,
    bool? readAcked,
    String? text,
  }) {
    final isDeleted = deleted ?? this.deleted;
    return ChatMessage(
      id: id,
      fromId: fromId,
      toId: toId,
      text: isDeleted ? '' : (text ?? this.text),
      timestampMs: timestampMs,
      attachmentUrl: isDeleted ? null : attachmentUrl,
      attachmentName: isDeleted ? null : attachmentName,
      attachmentMime: isDeleted ? null : attachmentMime,
      attachmentSize: isDeleted ? null : attachmentSize,
      attachmentKey: isDeleted ? null : attachmentKey,
      attachmentNonce: isDeleted ? null : attachmentNonce,
      mediaKind: isDeleted ? null : mediaKind,
      durationMs: isDeleted ? null : durationMs,
      status: status ?? this.status,
      replyToId: isDeleted ? null : replyToId,
      replyToText: isDeleted ? null : replyToText,
      replyToFromId: isDeleted ? null : replyToFromId,
      linkPreview: isDeleted ? null : linkPreview,
      groupId: groupId,
      reactions: isDeleted ? const {} : (reactions ?? this.reactions),
      deleted: isDeleted,
      forwarded: forwarded,
      readAcked: readAcked ?? this.readAcked,
    );
  }

  bool get isEncryptedAttachment =>
      hasAttachment && attachmentKey != null && attachmentNonce != null;

  bool get hasAttachment =>
      attachmentUrl != null && attachmentUrl!.isNotEmpty;

  bool get isImageAttachment {
    if (!hasAttachment) return false;
    final mime = (attachmentMime ?? '').toLowerCase();
    if (mime.startsWith('image/')) return true;
    final name = (attachmentName ?? attachmentUrl ?? '').toLowerCase();
    return name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png') ||
        name.endsWith('.webp') ||
        name.endsWith('.gif');
  }

  String get previewText {
    if (deleted) return '🚫 This message was deleted';
    if (text.trim().isNotEmpty) return text;
    if (mediaKind == 'voice' && hasAttachment) return '🎤 Voice message';
    if (mediaKind == 'video_note' && hasAttachment) return '🎥 Video message';
    if (isImageAttachment) return '📷 Photo';
    if (hasAttachment) return '📎 ${attachmentName ?? 'File'}';
    return '';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'fromId': fromId,
        'toId': toId,
        'text': text,
        'timestampMs': timestampMs,
        if (attachmentUrl != null) 'attachmentUrl': attachmentUrl,
        if (attachmentName != null) 'attachmentName': attachmentName,
        if (attachmentMime != null) 'attachmentMime': attachmentMime,
        if (attachmentSize != null) 'attachmentSize': attachmentSize,
        if (attachmentKey != null) 'attachmentKey': attachmentKey,
        if (attachmentNonce != null) 'attachmentNonce': attachmentNonce,
        if (mediaKind != null) 'mediaKind': mediaKind,
        if (durationMs != null) 'durationMs': durationMs,
        if (status != null) 'status': status,
        if (replyToId != null) 'replyToId': replyToId,
        if (replyToText != null) 'replyToText': replyToText,
        if (replyToFromId != null) 'replyToFromId': replyToFromId,
        if (linkPreview != null) 'linkPreview': linkPreview!.toMap(),
        if (groupId != null) 'groupId': groupId,
        if (reactions.isNotEmpty) 'reactions': reactions,
        if (deleted) 'deleted': true,
        if (forwarded) 'forwarded': true,
        if (readAcked) 'readAcked': true,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: json['id']?.toString() ?? '',
      fromId: json['fromId']?.toString() ?? '',
      toId: json['toId']?.toString() ?? '',
      text: json['text']?.toString() ?? '',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      attachmentUrl: json['attachmentUrl']?.toString(),
      attachmentName: json['attachmentName']?.toString(),
      attachmentMime: json['attachmentMime']?.toString(),
      attachmentSize: (json['attachmentSize'] as num?)?.toInt(),
      attachmentKey: json['attachmentKey']?.toString(),
      attachmentNonce: json['attachmentNonce']?.toString(),
      mediaKind: json['mediaKind']?.toString(),
      durationMs: (json['durationMs'] as num?)?.toInt(),
      status: json['status']?.toString(),
      replyToId: json['replyToId']?.toString(),
      replyToText: json['replyToText']?.toString(),
      replyToFromId: json['replyToFromId']?.toString(),
      groupId: GroupService.isGroupId('${json['groupId'] ?? ''}') ? '${json['groupId']}' : null,
      linkPreview: json['linkPreview'] is Map
          ? LinkPreviewData.fromMap(Map<String, dynamic>.from(json['linkPreview'] as Map))
          : null,
      reactions: json['reactions'] is Map
          ? Map<String, dynamic>.from(json['reactions'] as Map)
              .map((k, v) => MapEntry(k, '$v'))
          : const {},
      deleted: json['deleted'] == true,
      forwarded: json['forwarded'] == true,
      readAcked: json['readAcked'] == true,
    );
  }
}

class ConversationSummary {
  const ConversationSummary({
    required this.peerId,
    required this.lastMessage,
    required this.lastTimestampMs,
    required this.unreadCount,
    required this.lastFromId,
    this.lastStatus,
    this.pinned = false,
    this.favorite = false,
  });

  final String peerId;
  final String lastMessage;
  final int lastTimestampMs;
  final int unreadCount;
  final String lastFromId;
  final String? lastStatus;
  final bool pinned;
  final bool favorite;
}

/// Persists direct & in-call chat history locally per peer Personal ID.
class ChatStorageService {
  ChatStorageService._();

  static final ChatStorageService instance = ChatStorageService._();

  static const String _storageKey = 'zymo_chat_history_v1';
  static const String _unreadKey = 'zymo_chat_unread_v1';
  static const String _pinsKey = 'zymo_chat_pins_v1';
  static const String _favoritesKey = 'zymo_chat_favorites_v1';

  /// Pinned chats (at the top of the list) and favourites (the Favourites
  /// filter), like WhatsApp. Kept on this device only.
  final List<String> _pinned = [];
  final Set<String> _favorites = {};
  static const int _maxMessagesPerPeer = 250;

  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final Map<String, List<ChatMessage>> _conversations = {};
  final Map<String, int> _unreadCounts = {};
  bool _loaded = false;
  String? _activeOpenPeerId;

  String? get activeOpenPeerId => _activeOpenPeerId;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final list = (entry.value as List)
              .whereType<Map>()
              .map((m) => ChatMessage.fromJson(Map<String, dynamic>.from(m)))
              .toList();
          _conversations[entry.key] = list;
        }
      }

      _pinned
        ..clear()
        ..addAll(prefs.getStringList(_pinsKey) ?? const []);
      _favorites
        ..clear()
        ..addAll(prefs.getStringList(_favoritesKey) ?? const []);

      final rawUnread = prefs.getString(_unreadKey);
      if (rawUnread != null && rawUnread.isNotEmpty) {
        final decoded = jsonDecode(rawUnread) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          _unreadCounts[entry.key] = (entry.value as num?)?.toInt() ?? 0;
        }
      }
    } catch (e) {
      debugPrint('[ChatStorage] Failed to load chat history: $e');
    }
    changes.value++;
  }

  void setActivePeer(String? peerId) {
    _activeOpenPeerId = peerId;
    if (peerId != null) {
      markRead(peerId);
    }
  }

  List<ChatMessage> messagesFor(String peerId) {
    return List.unmodifiable(_conversations[peerId] ?? const []);
  }

  int unreadCountFor(String peerId) => _unreadCounts[peerId] ?? 0;

  int get totalUnreadCount =>
      _unreadCounts.values.fold(0, (sum, count) => sum + count);

  List<ConversationSummary> getSummaries() {
    final summaries = <ConversationSummary>[];
    for (final entry in _conversations.entries) {
      final msgs = entry.value;
      if (msgs.isEmpty) continue;
      final last = msgs.last;
      summaries.add(
        ConversationSummary(
          peerId: entry.key,
          lastMessage: last.previewText,
          lastTimestampMs: last.timestampMs,
          unreadCount: _unreadCounts[entry.key] ?? 0,
          lastFromId: last.fromId,
          lastStatus: last.status,
          pinned: _pinned.contains(entry.key),
          favorite: _favorites.contains(entry.key),
        ),
      );
    }
    // Pinned chats first (in pin order), then the newest.
    summaries.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (a.pinned) return _pinned.indexOf(a.peerId).compareTo(_pinned.indexOf(b.peerId));
      return b.lastTimestampMs.compareTo(a.lastTimestampMs);
    });
    return summaries;
  }

  Future<bool> addMessage(
    ChatMessage message, {
    required String myPersonalId,
    bool countUnread = true,
  }) async {
    await ensureLoaded();
    final isIncoming = message.fromId != myPersonalId;
    final peerId = message.chatKey(myPersonalId);
    if (peerId.isEmpty) return false;

    // Reactions and "delete for everyone" change an earlier message.
    if (message.isControl) {
      await _applyControl(peerId, message);
      return false;
    }

    final list = _conversations.putIfAbsent(peerId, () => <ChatMessage>[]);
    if (list.any((m) => m.id == message.id)) {
      return false;
    }

    list.add(message);
    if (list.length > _maxMessagesPerPeer) {
      list.removeRange(0, list.length - _maxMessagesPerPeer);
    }

    if (isIncoming && countUnread && _activeOpenPeerId != peerId) {
      _unreadCounts[peerId] = (_unreadCounts[peerId] ?? 0) + 1;
    }

    await _persist();
    changes.value++;
    return true;
  }

  Future<void> _applyControl(String peerId, ChatMessage control) async {
    final target = control.targetId;
    if (target == null || target.isEmpty) return;
    switch (control.kind) {
      case 'reaction':
        await updateMessage(peerId, target, (m) {
          final r = Map<String, String>.from(m.reactions);
          final emoji = control.value ?? '';
          if (emoji.isEmpty) {
            r.remove(control.fromId);
          } else {
            r[control.fromId] = emoji;
          }
          return m.copyWith(reactions: r);
        });
      case 'delete':
        // Only the sender of a message can delete it for everyone.
        await updateMessage(peerId, target,
            (m) => m.fromId == control.fromId ? m.copyWith(deleted: true) : m);
    }
  }

  /// Changes one message of the chat with [peerId]. Returns false if not found.
  Future<bool> updateMessage(
    String peerId,
    String messageId,
    ChatMessage Function(ChatMessage) change,
  ) async {
    await ensureLoaded();
    final list = _conversations[peerId];
    if (list == null) return false;
    final i = list.indexWhere((m) => m.id == messageId);
    if (i < 0) return false;
    list[i] = change(list[i]);
    await _persist();
    changes.value++;
    return true;
  }

  /// Receipts from [peerId] for my messages: 'delivered' or 'read'.
  /// A status never goes back ('read' stays 'read').
  Future<void> applyReceipt(String peerId, List<String> ids, String type) async {
    await ensureLoaded();
    final list = _conversations[peerId];
    if (list == null || ids.isEmpty) return;
    const rank = {'sent': 1, 'delivered': 2, 'read': 3};
    var changed = false;
    for (var i = 0; i < list.length; i++) {
      final m = list[i];
      if (!ids.contains(m.id)) continue;
      if ((rank[type] ?? 0) > (rank[m.status] ?? 0)) {
        list[i] = m.copyWith(status: type);
        changed = true;
      }
    }
    if (!changed) return;
    await _persist();
    changes.value++;
  }

  /// Incoming messages from [peerId] that have no read receipt yet; marks
  /// them as acknowledged and returns their ids.
  Future<List<String>> takeUnackedIncoming(String peerId) async {
    await ensureLoaded();
    final list = _conversations[peerId];
    if (list == null) return const [];
    final ids = <String>[];
    for (var i = 0; i < list.length; i++) {
      final m = list[i];
      if (m.fromId != peerId || m.readAcked || m.id.startsWith('call-')) continue;
      ids.add(m.id);
      list[i] = m.copyWith(readAcked: true);
    }
    if (ids.isNotEmpty) await _persist();
    return ids;
  }

  /// "Delete for me": removes the message from this device only.
  Future<void> deleteLocal(String peerId, String messageId) async {
    await ensureLoaded();
    final list = _conversations[peerId];
    if (list == null) return;
    list.removeWhere((m) => m.id == messageId);
    await _persist();
    changes.value++;
  }

  bool isPinned(String peerId) => _pinned.contains(peerId);
  bool isFavorite(String peerId) => _favorites.contains(peerId);

  /// Pins or unpins a chat. Like WhatsApp, at most 3 chats can be pinned;
  /// returns false when that limit stops it.
  Future<bool> setPinned(String peerId, bool pinned) async {
    await ensureLoaded();
    if (pinned) {
      if (_pinned.contains(peerId)) return true;
      if (_pinned.length >= 3) return false;
      _pinned.insert(0, peerId);
    } else {
      _pinned.remove(peerId);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_pinsKey, _pinned);
    changes.value++;
    return true;
  }

  Future<void> setFavorite(String peerId, bool favorite) async {
    await ensureLoaded();
    favorite ? _favorites.add(peerId) : _favorites.remove(peerId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_favoritesKey, _favorites.toList());
    changes.value++;
  }

  /// Marks a chat unread again ("Mark as unread").
  Future<void> markUnread(String peerId) async {
    await ensureLoaded();
    if ((_unreadCounts[peerId] ?? 0) > 0) return;
    _unreadCounts[peerId] = 1;
    await _persist();
    changes.value++;
  }

  /// "Delete chat": removes the whole conversation from this device.
  Future<void> deleteConversation(String peerId) async {
    await ensureLoaded();
    _conversations.remove(peerId);
    _unreadCounts.remove(peerId);
    _pinned.remove(peerId);
    _favorites.remove(peerId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_pinsKey, _pinned);
    await prefs.setStringList(_favoritesKey, _favorites.toList());
    await _persist();
    changes.value++;
  }

  Future<void> markRead(String peerId) async {
    if ((_unreadCounts[peerId] ?? 0) == 0) return;
    _unreadCounts[peerId] = 0;
    await _persist();
    changes.value++;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = <String, dynamic>{};
      for (final entry in _conversations.entries) {
        encoded[entry.key] = entry.value.map((m) => m.toJson()).toList();
      }
      await prefs.setString(_storageKey, jsonEncode(encoded));
      await prefs.setString(_unreadKey, jsonEncode(_unreadCounts));
    } catch (e) {
      debugPrint('[ChatStorage] Failed to persist chat history: $e');
    }
  }
}
