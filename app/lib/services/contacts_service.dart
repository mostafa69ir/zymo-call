import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:shared_preferences/shared_preferences.dart';

import 'group_service.dart';
import 'profile_service.dart';

class ContactEntry {
  const ContactEntry({
    required this.personalId,
    required this.name,
    required this.createdAtMs,
  });

  final String personalId;
  final String name;
  final int createdAtMs;

  Map<String, dynamic> toJson() => {
        'personalId': personalId,
        'name': name,
        'createdAtMs': createdAtMs,
      };

  factory ContactEntry.fromJson(Map<String, dynamic> json) {
    return ContactEntry(
      personalId: json['personalId']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// Persists saved Personal ID contacts locally via SharedPreferences.
class ContactsService {
  ContactsService._();

  static final ContactsService instance = ContactsService._();

  static const String _storageKey = 'zymo_contacts_v1';

  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  final Map<String, ContactEntry> _contacts = {};
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        for (final item in decoded.whereType<Map>()) {
          final entry = ContactEntry.fromJson(Map<String, dynamic>.from(item));
          if (entry.personalId.isNotEmpty && entry.name.isNotEmpty) {
            _contacts[entry.personalId] = entry;
          }
        }
      }
    } catch (e) {
      debugPrint('[Contacts] Failed to load contacts: $e');
    }
    changes.value++;
  }

  List<ContactEntry> getAll() {
    final list = _contacts.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  ContactEntry? getById(String personalId) => _contacts[personalId.trim()];

  bool hasContact(String personalId) => _contacts.containsKey(personalId.trim());

  /// Returns saved contact name if present, otherwise `ID <personalId>`.
  /// The name to show: my own name for this contact, else the name they gave
  /// themselves in their profile, else their ID (like WhatsApp).
  String displayNameFor(String personalId) {
    if (GroupService.isGroupKey(personalId)) {
      return GroupService.instance.nameForKey(personalId) ?? 'Group';
    }
    final entry = _contacts[personalId.trim()];
    if (entry != null && entry.name.trim().isNotEmpty) {
      return entry.name.trim();
    }
    return ProfileService.instance.nameOf(personalId.trim()) ?? 'ID $personalId';
  }

  /// Returns avatar initials (1-2 characters from contact name, or first 2 digits of ID).
  String avatarLabelFor(String personalId) {
    final entry = _contacts[personalId.trim()];
    final name = (entry != null && entry.name.trim().isNotEmpty)
        ? entry.name.trim()
        : ProfileService.instance.nameOf(personalId.trim());
    if (name != null && name.isNotEmpty) {
      final parts = name.split(RegExp(r'\s+'));
      if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
        return '${parts[0].characters.first}${parts[1].characters.first}'.toUpperCase();
      }
      return name.characters.first.toUpperCase();
    }
    return personalId.length >= 2 ? personalId.substring(0, 2) : personalId;
  }

  Future<void> saveContact({
    required String personalId,
    required String name,
  }) async {
    await ensureLoaded();
    final cleanId = personalId.trim();
    final cleanName = name.trim();
    if (cleanId.isEmpty || cleanName.isEmpty) return;

    _contacts[cleanId] = ContactEntry(
      personalId: cleanId,
      name: cleanName,
      createdAtMs: _contacts[cleanId]?.createdAtMs ??
          DateTime.now().millisecondsSinceEpoch,
    );
    await _persist();
    changes.value++;
  }

  Future<void> deleteContact(String personalId) async {
    await ensureLoaded();
    if (_contacts.remove(personalId.trim()) != null) {
      await _persist();
      changes.value++;
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = _contacts.values.map((c) => c.toJson()).toList();
      await prefs.setString(_storageKey, jsonEncode(encoded));
    } catch (e) {
      debugPrint('[Contacts] Failed to persist contacts: $e');
    }
  }
}
