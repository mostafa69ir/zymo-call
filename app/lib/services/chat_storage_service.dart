import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    if (text.trim().isNotEmpty) return text;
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
  });

  final String peerId;
  final String lastMessage;
  final int lastTimestampMs;
  final int unreadCount;
  final String lastFromId;
}

/// Persists direct & in-call chat history locally per peer Personal ID.
class ChatStorageService {
  ChatStorageService._();

  static final ChatStorageService instance = ChatStorageService._();

  static const String _storageKey = 'zymo_chat_history_v1';
  static const String _unreadKey = 'zymo_chat_unread_v1';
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
        ),
      );
    }
    summaries.sort((a, b) => b.lastTimestampMs.compareTo(a.lastTimestampMs));
    return summaries;
  }

  Future<bool> addMessage(
    ChatMessage message, {
    required String myPersonalId,
  }) async {
    await ensureLoaded();
    final isIncoming = message.fromId != myPersonalId;
    final peerId = isIncoming ? message.fromId : message.toId;
    if (peerId.isEmpty) return false;

    final list = _conversations.putIfAbsent(peerId, () => <ChatMessage>[]);
    if (list.any((m) => m.id == message.id)) {
      return false;
    }

    list.add(message);
    if (list.length > _maxMessagesPerPeer) {
      list.removeRange(0, list.length - _maxMessagesPerPeer);
    }

    if (isIncoming && _activeOpenPeerId != peerId) {
      _unreadCounts[peerId] = (_unreadCounts[peerId] ?? 0) + 1;
    }

    await _persist();
    changes.value++;
    return true;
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
