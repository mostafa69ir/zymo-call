import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'e2ee_crypto.dart';

enum KeyPinStatus { firstSeen, matches, changed }

/// Holds this device's identity key and the pinned keys of contacts.
///
/// Trust model: the first key seen for a Personal ID is pinned ("trust on
/// first use"). Because accounts are bound to one device, a contact's key
/// should rarely change afterwards. A different key is never trusted silently:
/// it is kept as "pending", messages sealed with it are held, and the user is
/// asked to compare the new security code before accepting it.
class E2eeService {
  E2eeService._();

  static final E2eeService instance = E2eeService._();

  static const String _identityKey = 'zymo_e2ee_identity_v1';
  static const String _pinsKey = 'zymo_e2ee_pins_v1';
  static const String _pendingKey = 'zymo_e2ee_pending_v1';
  static const String _heldKey = 'zymo_e2ee_held_v1';

  /// Most messages kept per contact while their new key waits for review.
  static const int maxHeldPerContact = 50;

  /// Bumped whenever a contact's key starts or stops waiting for review.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  SimpleKeyPair? _identity;
  String? _publicKeyB64;
  Map<String, String>? _pins;
  final Map<String, String> _pending = {};
  final Map<String, List<Map<String, dynamic>>> _held = {};
  Future<void>? _loading;

  /// This device's public identity key (base64), creating it on first use.
  Future<String> ensureIdentity() async {
    await _load();
    return _publicKeyB64!;
  }

  Future<SimpleKeyPair> get identity async {
    await _load();
    return _identity!;
  }

  Future<void> _load() => _loading ??= _doLoad();

  /// The identity seed (base64), for the encrypted account recovery backup.
  Future<String> exportSeedB64() async {
    await _load();
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_identityKey)!;
  }

  /// Replaces this device's identity with one restored from a recovery backup.
  /// Pinned contact keys are kept.
  Future<void> restoreIdentity(String seedB64) async {
    if (base64Decode(seedB64).length != 32) throw ArgumentError('Invalid identity seed');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_identityKey, seedB64);
    _identity = null;
    _publicKeyB64 = null;
    _loading = null;
    await _load();
  }

  Future<void> _doLoad() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_identityKey);
    List<int>? seed;
    if (stored != null) {
      try {
        final decoded = base64Decode(stored);
        if (decoded.length == 32) seed = decoded;
      } catch (_) {}
    }
    if (seed == null) {
      final created = await E2eeCrypto.newIdentity();
      seed = created.seed;
      await prefs.setString(_identityKey, base64Encode(seed));
    }
    _identity = await E2eeCrypto.keyPairFromSeed(seed);
    _publicKeyB64 = await E2eeCrypto.publicKeyB64Of(_identity!);

    final pinsRaw = prefs.getString(_pinsKey);
    final pins = <String, String>{};
    if (pinsRaw != null) {
      try {
        final decoded = jsonDecode(pinsRaw);
        if (decoded is Map) {
          decoded.forEach((k, v) => pins['$k'] = '$v');
        }
      } catch (_) {}
    }
    _pins = pins;

    try {
      final raw = prefs.getString(_pendingKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) decoded.forEach((k, v) => _pending['$k'] = '$v');
      }
    } catch (_) {}
    try {
      final raw = prefs.getString(_heldKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is List) {
              _held['$k'] = [
                for (final m in v)
                  if (m is Map) Map<String, dynamic>.from(m),
              ];
            }
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _savePending() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pendingKey, jsonEncode(_pending));
    await prefs.setString(_heldKey, jsonEncode(_held));
  }

  /// Compares [keyB64] with the pinned key for [personalId], pinning it if new.
  Future<KeyPinStatus> checkAndPin(String personalId, String keyB64) async {
    await _load();
    final pinned = _pins![personalId];
    if (pinned == null) {
      _pins![personalId] = keyB64;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pinsKey, jsonEncode(_pins));
      return KeyPinStatus.firstSeen;
    }
    if (pinned == keyB64) {
      // The original key is back (for example a stale key was served briefly).
      if (_pending.containsKey(personalId)) {
        _pending.remove(personalId);
        await _savePending();
        changes.value++;
      }
      return KeyPinStatus.matches;
    }
    return KeyPinStatus.changed;
  }

  /// The new, not yet accepted key a contact is presenting, if any.
  Future<String?> pendingKeyFor(String personalId) async {
    await _load();
    return _pending[personalId];
  }

  /// Records that [personalId] now presents [keyB64] instead of the pinned key.
  /// Returns true if this is a new warning (not seen for this key before).
  Future<bool> markPending(String personalId, String keyB64) async {
    await _load();
    if (_pending[personalId] == keyB64) return false;
    _pending[personalId] = keyB64;
    // Messages held for an older unaccepted key can never be opened with this one.
    _held.remove(personalId);
    await _savePending();
    changes.value++;
    return true;
  }

  /// Keeps an incoming message from [personalId] that was sealed with their
  /// new key, so it can be opened if the user accepts that key.
  /// Returns true if this is a new warning for this contact.
  Future<bool> holdMessage(String personalId, String keyB64, Map<String, dynamic> data) async {
    final isNew = await markPending(personalId, keyB64);
    final list = _held.putIfAbsent(personalId, () => []);
    final id = '${data['id'] ?? ''}';
    if (!list.any((m) => '${m['id'] ?? ''}' == id)) {
      list.add(data);
      if (list.length > maxHeldPerContact) list.removeRange(0, list.length - maxHeldPerContact);
      await _savePending();
    }
    return isNew;
  }

  /// Trusts the pending key for [personalId] and returns the messages that
  /// were held while it waited, so they can now be decrypted.
  Future<List<Map<String, dynamic>>> acceptPendingKey(String personalId) async {
    await _load();
    final key = _pending.remove(personalId);
    final held = _held.remove(personalId) ?? const [];
    if (key != null) _pins![personalId] = key;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pinsKey, jsonEncode(_pins));
    await _savePending();
    changes.value++;
    return key == null ? const [] : held;
  }

  /// The pinned key for a contact, if any.
  Future<String?> pinnedKeyFor(String personalId) async {
    await _load();
    return _pins![personalId];
  }

  /// Accepts a contact's new key after the user has verified it in person.
  Future<void> replacePin(String personalId, String keyB64) async {
    await _load();
    _pins![personalId] = keyB64;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pinsKey, jsonEncode(_pins));
  }
}
