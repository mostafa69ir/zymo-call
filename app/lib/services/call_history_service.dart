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

    // A missed incoming call also shows in the chat with that person, like
    // WhatsApp ("📞 Missed voice call 09:01"), and counts as unread there.
    if (missed && !isOutgoing) {
      await ChatStorageService.instance.addMessage(
        ChatMessage(
          id: 'call-$id',
          fromId: peerId.trim(),
          toId: '',
          text: isVideo ? '📹 Missed video call' : '📞 Missed voice call',
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
        // Only used to tell incoming from outgoing: this one is incoming.
        myPersonalId: '',
      );
    }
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
