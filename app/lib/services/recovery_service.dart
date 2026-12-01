import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'e2ee_crypto.dart';
import 'e2ee_service.dart';
import 'recovery_crypto.dart';
import 'signaling_service.dart';
import 'user_identity_service.dart';

/// Account backup and recovery with a recovery code.
///
/// Without a backup, losing the app's data (reinstalling, a new phone, or the
/// browser clearing site data) means losing the Personal ID for good.
class RecoveryService {
  RecoveryService._();

  static final RecoveryService instance = RecoveryService._();

  static const String _codeKey = 'zymo_recovery_code_v1';
  static const String _remindedKey = 'zymo_recovery_reminded_at_v1';

  /// Bumped when a backup is created, so settings can refresh.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// The recovery code saved on this device, if a backup exists.
  Future<String?> savedCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_codeKey);
  }

  /// Creates a new recovery code and stores the encrypted backup on the
  /// server. Replaces any earlier code. Returns the code, or throws a
  /// [RecoveryError] with a message for the user.
  Future<String> createBackup(String personalId) async {
    final code = RecoveryCrypto.newCode();
    final normalized = RecoveryCrypto.normalize(code)!;
    final data = RecoveryData(
      deviceId: await UserIdentityService.getOrCreateDeviceId(),
      identitySeedB64: await E2eeService.instance.exportSeedB64(),
    );
    final error = await SignalingService.instance.setRecovery(
      authHash: await RecoveryCrypto.authHash(normalized, personalId),
      blob: await RecoveryCrypto.sealBackup(normalized, personalId, data),
    );
    switch (error) {
      case null:
        break;
      case 'RATE_LIMITED':
        throw const RecoveryError('Too many attempts. Please try again later.');
      default:
        throw const RecoveryError('Not connected. Check your internet and try again.');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_codeKey, code);
    changes.value++;
    return code;
  }

  /// Restores [personalId] on this device from its recovery code.
  /// Throws a [RecoveryError] with a message for the user.
  Future<void> recover(String personalId, String codeInput) async {
    final normalized = RecoveryCrypto.normalize(codeInput);
    if (normalized == null) {
      throw const RecoveryError(
          'A recovery code has 24 letters and numbers, like ABCD-EFGH-JKMN-PQRS-TUVW-XYZ2.');
    }
    final res = await SignalingService.instance.recoverAccount(
      personalId: personalId,
      authToken: await RecoveryCrypto.authToken(normalized, personalId),
    );
    if (res.blob == null) {
      switch (res.error) {
        case 'RATE_LIMITED':
          throw const RecoveryError('Too many attempts. Please wait an hour and try again.');
        case 'NETWORK':
          throw const RecoveryError('Not connected. Check your internet and try again.');
        default:
          throw const RecoveryError('That ID and recovery code do not match.');
      }
    }
    final RecoveryData data;
    try {
      data = await RecoveryCrypto.openBackup(normalized, personalId, res.blob!);
    } on E2eeException {
      throw const RecoveryError('The backup could not be opened with this code.');
    }
    await UserIdentityService.setDeviceId(data.deviceId);
    await E2eeService.instance.restoreIdentity(data.identitySeedB64);
    await UserIdentityService.savePersonalId(personalId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_codeKey, RecoveryCrypto.format(normalized));
    changes.value++;
  }

  /// True at most once a week while no backup exists, to remind the user.
  Future<bool> shouldRemind() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_codeKey) != null) return false;
    final last = prefs.getInt(_remindedKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - last < const Duration(days: 7).inMilliseconds) return false;
    await prefs.setInt(_remindedKey, now);
    return true;
  }
}

class RecoveryError implements Exception {
  const RecoveryError(this.message);
  final String message;

  @override
  String toString() => message;
}
