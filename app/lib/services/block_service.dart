import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'signaling_service.dart';

/// People I blocked (like WhatsApp): their messages, calls, typing and
/// "online" don't reach me, and they see only one tick. Enforced by the
/// server; kept here too so the app can show it and drop anything that slips
/// through.
class BlockService {
  BlockService._();
  static final BlockService instance = BlockService._();

  static const String _prefsKey = 'zymo_blocked_v1';

  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  final Set<String> _blocked = {};
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) _blocked.addAll((jsonDecode(raw) as List).map((e) => '$e'));
    } catch (_) {}
  }

  bool isBlocked(String personalId) => _blocked.contains(personalId);
  List<String> get all => _blocked.toList()..sort();

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_blocked.toList()));
    } catch (_) {}
    changes.value++;
  }

  /// Gets the list from the server (after connecting).
  Future<void> refresh() async {
    await ensureLoaded();
    final res = await SignalingService.instance.request('get-blocked', {});
    if (res == null || res['ok'] != true || res['blocked'] is! List) return;
    _blocked
      ..clear()
      ..addAll((res['blocked'] as List).map((e) => '$e'));
    await _save();
  }

  /// Blocks or unblocks; returns an error message, or null.
  Future<String?> setBlocked(String personalId, bool blocked) async {
    final res = await SignalingService.instance.request('set-blocked', {'id': personalId, 'blocked': blocked});
    if (res == null) return 'Not connected. Check your internet and try again.';
    if (res['ok'] != true) return 'Could not ${blocked ? 'block' : 'unblock'} (${res['error']}).';
    if (blocked) {
      _blocked.add(personalId);
    } else {
      _blocked.remove(personalId);
    }
    await _save();
    return null;
  }
}
