import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_storage_service.dart';

class CallLogEntry {
  const CallLogEntry({
    required this.id,
    required this.peerId,
    required this.isOutgoing,
    required this.isVideo,
    required this.missed,
    required this.timestampMs,
  });

  final String id;
  final String peerId;
  final bool isOutgoing;
  final bool isVideo;
  final bool missed;
  final int timestampMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'peerId': peerId,
        'isOutgoing': isOutgoing,
        'isVideo': isVideo,
        'missed': missed,
        'timestampMs': timestampMs,
      };

  factory CallLogEntry.fromJson(Map<String, dynamic> json) {
    return CallLogEntry(
      id: json['id']?.toString() ?? '',
      peerId: json['peerId']?.toString() ?? '',
      isOutgoing: json['isOutgoing'] == true,
      isVideo: json['isVideo'] != false,
      missed: json['missed'] == true,
      timestampMs: (json['timestampMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// Persists recent voice and video call history locally for the WhatsApp-style Calls tab.
class CallHistoryService {
  CallHistoryService._();

  static final CallHistoryService instance = CallHistoryService._();

  static const String _storageKey = 'zymo_call_history_v1';
  static const int _maxEntries = 100;

  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// The Personal ID of this device's user, so outgoing calls go into the
  /// chat as "mine". Set by the home screen.
  String myPersonalId = '';

  /// Call room -> the call's line in the chat, filled in (duration, "No
  /// answer") when the call ends.
  final Map<String, _ChatCallLine> _openCallLines = {};
  final List<CallLogEntry> _entries = [];
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        _entries
          ..clear()
          ..addAll(
            decoded
                .whereType<Map>()
                .map((m) => CallLogEntry.fromJson(Map<String, dynamic>.from(m))),
          );
      }
    } catch (e) {
      debugPrint('[CallHistory] Failed to load call logs: $e');
    }
    changes.value++;
  }

  List<CallLogEntry> getAll() => List.unmodifiable(_entries);

  Future<void> addLog({
    required String id,
    required String peerId,
    required bool isOutgoing,
    required bool isVideo,
    bool missed = false,
    bool declined = false,
    String? roomId,
  }) async {
    await ensureLoaded();
    if (peerId.trim().isEmpty) return;

    _entries.insert(
      0,
      CallLogEntry(
        id: id,
        peerId: peerId.trim(),
        isOutgoing: isOutgoing,
        isVideo: isVideo,
        missed: missed,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (_entries.length > _maxEntries) {
      _entries.removeRange(_maxEntries, _entries.length);
    }
    await _persist();
    changes.value++;

    // Every call also shows in the chat with that person, like WhatsApp
    // ("📞 Voice call 09:01"). Only a missed incoming call counts as unread.
    final peer = peerId.trim();
    final kindLabel = isVideo ? 'video call' : 'voice call';
    final icon = isVideo ? '📹' : '📞';
    final String text;
    if (isOutgoing) {
      text = '$icon Outgoing $kindLabel';
    } else if (declined) {
      text = '$icon Declined $kindLabel';
    } else if (missed) {
      text = '$icon Missed $kindLabel';
    } else {
      text = '$icon Incoming $kindLabel';
    }
    if (isOutgoing && myPersonalId.isEmpty) return;
    final messageId = 'call-$id';
    await ChatStorageService.instance.addMessage(
      ChatMessage(
        id: messageId,
        fromId: isOutgoing ? myPersonalId : peer,
        toId: isOutgoing ? peer : myPersonalId,
        text: text,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
      myPersonalId: myPersonalId,
      countUnread: missed && !declined && !isOutgoing,
    );
    if (roomId != null && roomId.isNotEmpty && !missed && !declined) {
      _openCallLines[roomId] = _ChatCallLine(
        peerId: peer,
        messageId: messageId,
        text: text,
        isOutgoing: isOutgoing,
      );
    }
  }

  /// The call in [roomId] is over: add its length to its line in the chat
  /// ("📞 Outgoing voice call · 2:31"), or [note] / "No answer" if it never
  /// connected.
  Future<void> callEnded(String? roomId, {int seconds = 0, String? note}) async {
    if (roomId == null || roomId.isEmpty) return;
    final line = _openCallLines.remove(roomId);
    if (line == null) return;
    String suffix;
    if (seconds > 0) {
      final h = seconds ~/ 3600;
      final m = (seconds % 3600) ~/ 60;
      final s = (seconds % 60).toString().padLeft(2, '0');
      suffix = h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
    } else {
      suffix = note ?? (line.isOutgoing ? 'No answer' : '');
    }
    if (suffix.isEmpty) return;
    await ChatStorageService.instance.updateMessage(
      line.peerId,
      line.messageId,
      (m) => m.copyWith(text: '${line.text} · $suffix'),
    );
  }

  Future<void> clearAll() async {
    _entries.clear();
    await _persist();
    changes.value++;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey,
        jsonEncode(_entries.map((e) => e.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('[CallHistory] Failed to persist call logs: $e');
    }
  }
}

class _ChatCallLine {
  const _ChatCallLine({
    required this.peerId,
    required this.messageId,
    required this.text,
    required this.isOutgoing,
  });

  final String peerId;
  final String messageId;
  final String text;
  final bool isOutgoing;
}
