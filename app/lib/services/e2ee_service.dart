import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'e2ee_crypto.dart';

enum KeyPinStatus { firstSeen, matches, changed }

/// Holds this device's identity key and the pinned keys of contacts.
///
/// Trust model: the first key seen for a Personal ID is pinned ("trust on
/// first use"). Because accounts are bound to one device, a contact's key
/// should never change afterwards; a different key means someone (for example
/// a compromised server) is trying to impersonate them, so we refuse it.
class E2eeService {
  E2eeService._();

  static final E2eeService instance = E2eeService._();

  static const String _identityKey = 'zymo_e2ee_identity_v1';
  static const String _pinsKey = 'zymo_e2ee_pins_v1';

  SimpleKeyPair? _identity;
  String? _publicKeyB64;
  Map<String, String>? _pins;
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
    return pinned == keyB64 ? KeyPinStatus.matches : KeyPinStatus.changed;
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
