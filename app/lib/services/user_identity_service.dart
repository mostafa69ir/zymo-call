import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// Persists and validates the user's permanent 4-to-6 digit Personal ID
/// along with a unique device identifier to prevent duplicate ID hijacking.
class UserIdentityService {
  UserIdentityService._();

  static const String _personalIdKey = 'zymo_personal_id';
  static const String _deviceIdKey = 'zymo_device_id';
  static final RegExp personalIdRegex = RegExp(r'^\d{4,6}$');
  static final Random _random = Random.secure();
  static const Uuid _uuid = Uuid();

  static bool isValidPersonalId(String value) => personalIdRegex.hasMatch(value.trim());

  static String generateSuggestedId({int digits = 6}) {
    final min = pow(10, digits - 1).toInt();
    final max = pow(10, digits).toInt() - min;
    return (min + _random.nextInt(max)).toString();
  }

  static Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey)?.trim();
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final created = _uuid.v4();
    await prefs.setString(_deviceIdKey, created);
    return created;
  }

  /// Restores the device ID from an account recovery backup.
  static Future<void> setDeviceId(String deviceId) async {
    final clean = deviceId.trim();
    if (!RegExp(r'^[A-Za-z0-9-]{16,128}$').hasMatch(clean)) {
      throw ArgumentError('Invalid device ID.');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_deviceIdKey, clean);
  }

  static Future<String?> getPersonalId() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_personalIdKey)?.trim();
    if (stored != null && isValidPersonalId(stored)) {
      return stored;
    }
    return null;
  }

  static Future<void> savePersonalId(String personalId) async {
    final clean = personalId.trim();
    if (!isValidPersonalId(clean)) {
      throw ArgumentError('Personal ID must be 4 to 6 digits.');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_personalIdKey, clean);
  }
}
