import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zymo_call/services/e2ee_crypto.dart';
import 'package:zymo_call/services/recovery_crypto.dart';

void main() {
  const id = '123456';
  final seed = base64Encode(List<int>.generate(32, (i) => i));
  const deviceId = '11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

  test('new codes are well formed and different', () {
    final a = RecoveryCrypto.newCode();
    final b = RecoveryCrypto.newCode();
    expect(a, matches(RegExp(r'^([A-HJKMNP-Z2-9]{4}-){5}[A-HJKMNP-Z2-9]{4}$')));
    expect(a, isNot(b));
  });

  test('normalize accepts lowercase and spaces, rejects bad input', () {
    final code = RecoveryCrypto.newCode();
    final messy = code.toLowerCase().replaceAll('-', ' ');
    expect(RecoveryCrypto.normalize(messy), code.replaceAll('-', ''));
    expect(RecoveryCrypto.normalize('ABCD'), isNull);
    expect(RecoveryCrypto.normalize('${code.substring(0, 28)}O'), isNull); // O is not used
  });

  test('backup opens with the right code and ID only', () async {
    final code = RecoveryCrypto.normalize(RecoveryCrypto.newCode())!;
    final blob = await RecoveryCrypto.sealBackup(
      code,
      id,
      RecoveryData(deviceId: deviceId, identitySeedB64: seed),
    );
    expect(jsonEncode(blob), isNot(contains(deviceId)));

    final data = await RecoveryCrypto.openBackup(code, id, blob);
    expect(data.deviceId, deviceId);
    expect(data.identitySeedB64, seed);

    final otherCode = RecoveryCrypto.normalize(RecoveryCrypto.newCode())!;
    await expectLater(
      RecoveryCrypto.openBackup(otherCode, id, blob),
      throwsA(isA<E2eeException>()),
    );
    await expectLater(
      RecoveryCrypto.openBackup(code, '654321', blob),
      throwsA(isA<E2eeException>()),
    );
  });

  test('server-stored hash is SHA-256 of the auth token', () async {
    final code = RecoveryCrypto.normalize(RecoveryCrypto.newCode())!;
    final token = base64Decode(await RecoveryCrypto.authToken(code, id));
    expect(token.length, 32);
    final expected = base64Encode((await Sha256().hash(token)).bytes);
    expect(await RecoveryCrypto.authHash(code, id), expected);
    // Different ID, different token.
    expect(await RecoveryCrypto.authToken(code, '654321'), isNot(base64Encode(token)));
  });
}
