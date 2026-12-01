import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Thrown when a message or file can't be decrypted or verified.
class E2eeException implements Exception {
  const E2eeException(this.code, [this.message = '']);

  /// One of: DECRYPT_FAILED, BAD_ENVELOPE, ID_MISMATCH.
  final String code;
  final String message;

  @override
  String toString() => 'E2eeException($code${message.isEmpty ? '' : ': $message'})';
}

/// An encrypted attachment: upload [data]; send [keyB64] / [nonceB64]
/// inside the encrypted message so only the recipient can open it.
class EncryptedFile {
  const EncryptedFile({required this.data, required this.keyB64, required this.nonceB64});

  /// Ciphertext followed by the 16-byte AES-GCM tag.
  final Uint8List data;
  final String keyB64;
  final String nonceB64;
}

/// Zymo Call end-to-end encryption, protocol version 1.
///
/// Every device has a long-term X25519 identity key pair. For each message the
/// sender makes a fresh ephemeral X25519 key pair and derives the message key:
///
///   ikm = X25519(eph, recipientIdentity) || X25519(senderIdentity, recipientIdentity)
///   key = HKDF-SHA256(ikm, salt = "zymo-e2ee-v1", info = "msg|<fromId>|<toId>|<epk>")
///
/// The payload (JSON) is sealed with AES-256-GCM using a random 12-byte nonce
/// and AAD = "zymo-e2ee-v1|<fromId>|<toId>". The first DH term gives
/// per-message keys; the second authenticates the sender, since only the
/// holder of the sender's identity key can produce it. The server only relays
/// {v, spk, epk, n, ct, tag} and can't read or alter it undetected.
///
/// Attachments are encrypted on the device with a random AES-256-GCM key
/// before upload; that key travels inside the encrypted message.
class E2eeCrypto {
  E2eeCrypto._();

  static const int version = 1;
  static const String _label = 'zymo-e2ee-v1';

  static final X25519 _x25519 = X25519();
  static final AesGcm _aes = AesGcm.with256bits();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  // ---------------------------------------------------------------------------
  // Identity keys
  // ---------------------------------------------------------------------------

  /// New identity key pair; persist [seed] (32 bytes) and rebuild with [keyPairFromSeed].
  static Future<({List<int> seed, String publicKeyB64})> newIdentity() async {
    final seed = _randomBytes(32);
    final pair = await keyPairFromSeed(seed);
    return (seed: seed, publicKeyB64: await publicKeyB64Of(pair));
  }

  static Future<SimpleKeyPair> keyPairFromSeed(List<int> seed) =>
      _x25519.newKeyPairFromSeed(seed);

  static Future<String> publicKeyB64Of(SimpleKeyPair pair) async {
    final pub = await pair.extractPublicKey() as SimplePublicKey;
    return base64Encode(pub.bytes);
  }

  static SimplePublicKey publicKeyFromB64(String b64) {
    final bytes = base64Decode(b64);
    if (bytes.length != 32) {
      throw const E2eeException('BAD_ENVELOPE', 'Public key must be 32 bytes');
    }
    return SimplePublicKey(bytes, type: KeyPairType.x25519);
  }

  // ---------------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------------

  /// Encrypts [payload] from [fromId] (owner of [senderIdentity]) to [toId].
  static Future<Map<String, dynamic>> seal({
    required SimpleKeyPair senderIdentity,
    required String fromId,
    required String toId,
    required String recipientKeyB64,
    required Map<String, dynamic> payload,
  }) async {
    final recipient = publicKeyFromB64(recipientKeyB64);
    final ephemeral = await _x25519.newKeyPair();
    final epkB64 = await publicKeyB64Of(ephemeral);
    final spkB64 = await publicKeyB64Of(senderIdentity);

    final key = await _deriveMessageKey(
      dh1: await _x25519.sharedSecretKey(keyPair: ephemeral, remotePublicKey: recipient),
      dh2: await _x25519.sharedSecretKey(keyPair: senderIdentity, remotePublicKey: recipient),
      fromId: fromId,
      toId: toId,
      epkB64: epkB64,
    );

    final box = await _aes.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: key,
      nonce: _aes.newNonce(),
      aad: _aad(fromId, toId),
    );

    return {
      'v': version,
      'spk': spkB64,
      'epk': epkB64,
      'n': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'tag': base64Encode(box.mac.bytes),
    };
  }

  /// Decrypts an envelope addressed to the owner of [recipientIdentity].
  /// The caller must check `envelope['spk']` against the pinned key of [fromId].
  static Future<Map<String, dynamic>> open({
    required SimpleKeyPair recipientIdentity,
    required String fromId,
    required String toId,
    required Map<String, dynamic> envelope,
  }) async {
    if (envelope['v'] != version) {
      throw const E2eeException('BAD_ENVELOPE', 'Unsupported version');
    }
    final SimplePublicKey sender;
    final SimplePublicKey ephemeral;
    final SecretBox box;
    try {
      sender = publicKeyFromB64('${envelope['spk']}');
      ephemeral = publicKeyFromB64('${envelope['epk']}');
      box = SecretBox(
        base64Decode('${envelope['ct']}'),
        nonce: base64Decode('${envelope['n']}'),
        mac: Mac(base64Decode('${envelope['tag']}')),
      );
    } on E2eeException {
      rethrow;
    } catch (_) {
      throw const E2eeException('BAD_ENVELOPE');
    }

    final key = await _deriveMessageKey(
      dh1: await _x25519.sharedSecretKey(keyPair: recipientIdentity, remotePublicKey: ephemeral),
      dh2: await _x25519.sharedSecretKey(keyPair: recipientIdentity, remotePublicKey: sender),
      fromId: fromId,
      toId: toId,
      epkB64: '${envelope['epk']}',
    );

    final List<int> clear;
    try {
      clear = await _aes.decrypt(box, secretKey: key, aad: _aad(fromId, toId));
    } catch (_) {
      throw const E2eeException('DECRYPT_FAILED');
    }
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) throw const E2eeException('BAD_ENVELOPE');
    return Map<String, dynamic>.from(decoded);
  }

  // ---------------------------------------------------------------------------
  // Files
  // ---------------------------------------------------------------------------

  static Future<EncryptedFile> encryptFile(List<int> bytes) async {
    final key = await _aes.newSecretKey();
    final box = await _aes.encrypt(bytes, secretKey: key, nonce: _aes.newNonce());
    final out = Uint8List(box.cipherText.length + box.mac.bytes.length)
      ..setAll(0, box.cipherText)
      ..setAll(box.cipherText.length, box.mac.bytes);
    return EncryptedFile(
      data: out,
      keyB64: base64Encode(await key.extractBytes()),
      nonceB64: base64Encode(box.nonce),
    );
  }

  static Future<Uint8List> decryptFile(List<int> data, String keyB64, String nonceB64) async {
    if (data.length < 16) throw const E2eeException('DECRYPT_FAILED');
    try {
      final box = SecretBox(
        data.sublist(0, data.length - 16),
        nonce: base64Decode(nonceB64),
        mac: Mac(data.sublist(data.length - 16)),
      );
      final clear = await _aes.decrypt(box, secretKey: SecretKey(base64Decode(keyB64)));
      return Uint8List.fromList(clear);
    } catch (_) {
      throw const E2eeException('DECRYPT_FAILED');
    }
  }

  // ---------------------------------------------------------------------------
  // Safety number (compare in person / on a call to rule out a fake key)
  // ---------------------------------------------------------------------------

  /// 60 digits in 12 groups of 5. Identical on both phones.
  static Future<List<String>> safetyNumber({
    required String idA,
    required String keyA,
    required String idB,
    required String keyB,
  }) async {
    final parts = [('$idA:$keyA'), ('$idB:$keyB')]..sort();
    final digest = await Sha256().hash(utf8.encode('$_label|safety|${parts.join('|')}'));
    final bytes = digest.bytes;
    final groups = <String>[];
    for (var i = 0; i < 12; i++) {
      // 2 bytes per group (24 of 32 bytes used), mapped to 5 digits.
      final v = ((bytes[i * 2] << 8) | bytes[i * 2 + 1]) * 100000 ~/ 65536;
      groups.add(v.toString().padLeft(5, '0'));
    }
    return groups;
  }

  // ---------------------------------------------------------------------------

  static Future<SecretKey> _deriveMessageKey({
    required SecretKey dh1,
    required SecretKey dh2,
    required String fromId,
    required String toId,
    required String epkB64,
  }) async {
    final ikm = [...await dh1.extractBytes(), ...await dh2.extractBytes()];
    return _hkdf.deriveKey(
      secretKey: SecretKey(ikm),
      nonce: utf8.encode(_label),
      info: utf8.encode('msg|$fromId|$toId|$epkB64'),
    );
  }

  static List<int> _aad(String fromId, String toId) => utf8.encode('$_label|$fromId|$toId');

  static List<int> _randomBytes(int n) => SecretKeyData.random(length: n).bytes;
}
