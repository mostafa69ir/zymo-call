import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'e2ee_crypto.dart';

/// What a recovery backup holds: enough to become the same account again.
class RecoveryData {
  const RecoveryData({required this.deviceId, required this.identitySeedB64});

  /// The secret device ID the server uses to recognise the account's owner.
  final String deviceId;

  /// The end-to-end encryption identity seed, so contacts see the same security code.
  final String identitySeedB64;
}

/// Account recovery codes.
///
/// A recovery code is 24 characters from a 31-letter alphabet (~119 bits),
/// shown as `ABCD-EFGH-...`. From the code and the Personal ID the app derives:
/// - an **auth token**: the server stores only its SHA-256 and releases the
///   backup to whoever presents the token;
/// - an **encryption key**: the backup (device ID + identity seed) is sealed
///   with AES-256-GCM on the device, so the server can't open it.
class RecoveryCrypto {
  RecoveryCrypto._();

  /// 31 characters: no I, L, O, 0 or 1, so the code is easy to read and type.
  /// 24 of them give about 119 bits of randomness.
  static const String alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  static const int codeLength = 24;
  static const String _label = 'zymo-recovery-v1';

  static final AesGcm _aes = AesGcm.with256bits();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  /// A new random recovery code, formatted in groups of four.
  static String newCode() {
    final rnd = Random.secure();
    final chars = List.generate(codeLength, (_) => alphabet[rnd.nextInt(alphabet.length)]);
    return format(chars.join());
  }

  /// Uppercases and drops spaces and dashes.
  /// Returns null if the result isn't a well-formed code.
  static String? normalize(String input) {
    final cleaned = input.toUpperCase().replaceAll(RegExp(r'[\s\-_.]'), '');
    if (cleaned.length != codeLength) return null;
    for (final c in cleaned.split('')) {
      if (!alphabet.contains(c)) return null;
    }
    return cleaned;
  }

  static String format(String normalized) => [
        for (var i = 0; i < normalized.length; i += 4) normalized.substring(i, i + 4),
      ].join('-');

  static Future<List<int>> _derive(String normalizedCode, String personalId, String purpose) async {
    final key = await _hkdf.deriveKey(
      secretKey: SecretKey(utf8.encode(normalizedCode)),
      nonce: utf8.encode(_label),
      info: utf8.encode('$purpose|$personalId'),
    );
    return key.extractBytes();
  }

  /// Token proving knowledge of the code (sent only when recovering).
  static Future<String> authToken(String normalizedCode, String personalId) async =>
      base64Encode(await _derive(normalizedCode, personalId, 'auth'));

  /// SHA-256 of [authToken], which is all the server stores.
  static Future<String> authHash(String normalizedCode, String personalId) async {
    final token = await _derive(normalizedCode, personalId, 'auth');
    final digest = await Sha256().hash(token);
    return base64Encode(digest.bytes);
  }

  /// Encrypts the backup for the server.
  static Future<Map<String, dynamic>> sealBackup(
    String normalizedCode,
    String personalId,
    RecoveryData data,
  ) async {
    final key = SecretKey(await _derive(normalizedCode, personalId, 'enc'));
    final clear = utf8.encode(jsonEncode({'d': data.deviceId, 's': data.identitySeedB64}));
    final box = await _aes.encrypt(
      clear,
      secretKey: key,
      nonce: _aes.newNonce(),
      aad: utf8.encode('$_label|$personalId'),
    );
    return {
      'v': 1,
      'n': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'tag': base64Encode(box.mac.bytes),
    };
  }

  /// Decrypts a backup returned by the server.
  static Future<RecoveryData> openBackup(
    String normalizedCode,
    String personalId,
    Map<String, dynamic> blob,
  ) async {
    try {
      final key = SecretKey(await _derive(normalizedCode, personalId, 'enc'));
      final box = SecretBox(
        base64Decode('${blob['ct']}'),
        nonce: base64Decode('${blob['n']}'),
        mac: Mac(base64Decode('${blob['tag']}')),
      );
      final clear = await _aes.decrypt(
        box,
        secretKey: key,
        aad: utf8.encode('$_label|$personalId'),
      );
      final json = jsonDecode(utf8.decode(clear));
      final deviceId = '${json['d'] ?? ''}';
      final seed = '${json['s'] ?? ''}';
      if (deviceId.isEmpty || base64Decode(seed).length != 32) {
        throw const E2eeException('BAD_ENVELOPE');
      }
      return RecoveryData(deviceId: deviceId, identitySeedB64: seed);
    } on E2eeException {
      rethrow;
    } catch (_) {
      throw const E2eeException('DECRYPT_FAILED');
    }
  }
}
