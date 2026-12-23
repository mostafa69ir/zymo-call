import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'signaling_service.dart';

/// A group chat. The server knows its name and members; messages stay
/// end-to-end encrypted (one sealed copy per member).
class ZymoGroup {
  const ZymoGroup({
    required this.id,
    required this.name,
    required this.members,
    required this.admins,
    this.createdBy,
  });

  final String id;
  final String name;
  final List<String> members;
  final List<String> admins;
  final String? createdBy;

  /// Key of this group's chat in chat storage (direct chats use the Personal ID).
  String get key => GroupService.keyFor(id);

  bool isAdmin(String personalId) => admins.contains(personalId);
  bool hasMember(String personalId) => members.contains(personalId);

  static ZymoGroup? fromMap(Map<String, dynamic> m) {
    final id = '${m['id'] ?? ''}';
    if (!GroupService.isGroupId(id)) return null;
    List<String> ids(Object? v) => v is List ? v.map((e) => '$e').toList() : <String>[];
    return ZymoGroup(
      id: id,
      name: '${m['name'] ?? 'Group'}',
      members: ids(m['members']),
      admins: ids(m['admins']),
      createdBy: m['createdBy']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'members': members,
        'admins': admins,
        if (createdBy != null) 'createdBy': createdBy,
      };
}

class GroupService {
  GroupService._();
  static final GroupService instance = GroupService._();

  static const String _prefsKey = 'zymo_groups_v1';
  static const String _leftKey = 'zymo_groups_left_v1';
  static const String _prefix = 'g:';
  static final RegExp _idPattern = RegExp(r'^g[0-9a-f]{16}$');

  static bool isGroupId(String id) => _idPattern.hasMatch(id);
  static bool isGroupKey(String key) => key.startsWith(_prefix);
  static String keyFor(String groupId) => '$_prefix$groupId';
  static String? idFromKey(String key) => isGroupKey(key) ? key.substring(_prefix.length) : null;

  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  final Map<String, ZymoGroup> _groups = {};

  /// Groups I was in but left or was removed from (their chats stay, read-only).
  final Map<String, String> _left = {};

  bool _loaded = false;
  StreamSubscription<Map<String, dynamic>>? _sub;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        for (final item in (jsonDecode(raw) as List)) {
          final g = ZymoGroup.fromMap(Map<String, dynamic>.from(item as Map));
          if (g != null) _groups[g.id] = g;
        }
      }
      final left = prefs.getString(_leftKey);
      if (left != null) _left.addAll(Map<String, String>.from(jsonDecode(left) as Map));
    } catch (_) {}
    _sub ??= SignalingService.instance.groupEvents.stream.listen(_apply);
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_groups.values.map((g) => g.toMap()).toList()));
      await prefs.setString(_leftKey, jsonEncode(_left));
    } catch (_) {}
  }

  List<ZymoGroup> get all => _groups.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  ZymoGroup? byId(String? id) => id == null ? null : _groups[id];
  ZymoGroup? byKey(String key) => byId(idFromKey(key));

  /// Name of a group chat, also for groups I already left.
  String? nameForKey(String key) {
    final id = idFromKey(key);
    if (id == null) return null;
    return _groups[id]?.name ?? _left[id];
  }

  bool hasLeft(String groupId) => !_groups.containsKey(groupId) && _left.containsKey(groupId);

  void _apply(Map<String, dynamic> data) {
    final g = ZymoGroup.fromMap(data);
    if (g == null) return;
    if (data['removed'] == true) {
      _groups.remove(g.id);
      _left[g.id] = g.name;
    } else {
      _groups[g.id] = g;
      _left.remove(g.id);
    }
    _persist();
    changes.value++;
  }

  /// Gets all my groups from the server (after connecting).
  Future<void> refresh() async {
    await ensureLoaded();
    final res = await SignalingService.instance.groupRequest('get-groups', {});
    if (res == null || res['ok'] != true || res['groups'] is! List) return;
    final fresh = <String, ZymoGroup>{};
    for (final item in res['groups'] as List) {
      if (item is! Map) continue;
      final g = ZymoGroup.fromMap(Map<String, dynamic>.from(item));
      if (g != null) fresh[g.id] = g;
    }
    // Groups that disappeared while I was away: I left or was removed.
    for (final old in _groups.values) {
      if (!fresh.containsKey(old.id)) _left[old.id] = old.name;
    }
    _groups
      ..clear()
      ..addAll(fresh);
    for (final id in fresh.keys) {
      _left.remove(id);
    }
    await _persist();
    changes.value++;
  }

  static String _message(Object? code) {
    switch ('$code') {
      case 'NAME_REQUIRED':
        return 'Give the group a name.';
      case 'MEMBERS_REQUIRED':
        return 'Add at least one other person (an existing Zymo Call ID).';
      case 'NOT_ADMIN':
        return 'Only group admins can do that.';
      case 'GROUP_FULL':
        return 'A group can have up to 64 members.';
      case 'TOO_MANY_GROUPS':
        return 'You are in too many groups.';
      case 'RATE_LIMITED':
        return 'Too many changes. Please wait a moment.';
      case 'LAST_ADMIN':
        return 'The group needs at least one admin.';
      case 'NOT_FOUND':
      case 'NOT_A_MEMBER':
        return 'You are not in this group any more.';
      default:
        return 'Something went wrong ($code). Please try again.';
    }
  }

  Future<({ZymoGroup? group, String? error})> create(String name, List<String> members) async {
    final res = await SignalingService.instance
        .groupRequest('create-group', {'name': name, 'members': members});
    if (res == null) return (group: null, error: 'Not connected. Check your internet and try again.');
    if (res['ok'] != true || res['group'] is! Map) return (group: null, error: _message(res['error']));
    final g = ZymoGroup.fromMap(Map<String, dynamic>.from(res['group'] as Map));
    if (g != null) {
      _groups[g.id] = g;
      await _persist();
      changes.value++;
    }
    return (group: g, error: null);
  }

  Future<String?> _simple(String event, Map<String, dynamic> data) async {
    final res = await SignalingService.instance.groupRequest(event, data);
    if (res == null) return 'Not connected. Check your internet and try again.';
    if (res['ok'] != true) return _message(res['error']);
    if (res['group'] is Map) _apply(Map<String, dynamic>.from(res['group'] as Map));
    return null;
  }

  Future<String?> rename(String groupId, String name) =>
      _simple('update-group', {'groupId': groupId, 'name': name});

  Future<String?> setAdmin(String groupId, String personalId, bool admin) =>
      _simple('set-group-admin', {'groupId': groupId, 'id': personalId, 'admin': admin});

  Future<String?> removeMember(String groupId, String personalId) =>
      _simple('remove-group-member', {'groupId': groupId, 'id': personalId});

  /// Returns an error, or the IDs that don't exist (empty when all were added).
  Future<({String? error, List<String> notFound})> addMembers(String groupId, List<String> ids) async {
    final res = await SignalingService.instance
        .groupRequest('add-group-members', {'groupId': groupId, 'ids': ids});
    if (res == null) return (error: 'Not connected. Check your internet and try again.', notFound: <String>[]);
    if (res['ok'] != true) return (error: _message(res['error']), notFound: <String>[]);
    if (res['group'] is Map) _apply(Map<String, dynamic>.from(res['group'] as Map));
    final nf = res['notFound'] is List ? (res['notFound'] as List).map((e) => '$e').toList() : <String>[];
    return (error: null, notFound: nf);
  }
}
