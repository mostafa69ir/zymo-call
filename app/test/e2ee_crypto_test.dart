import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zymo_call/services/e2ee_crypto.dart';

void main() {
  group('E2EE messages', () {
    test('recipient can open what the sender sealed', () async {
      final alice = await E2eeCrypto.newIdentity();
      final bob = await E2eeCrypto.newIdentity();
      final aliceKeys = await E2eeCrypto.keyPairFromSeed(alice.seed);
      final bobKeys = await E2eeCrypto.keyPairFromSeed(bob.seed);

      final envelope = await E2eeCrypto.seal(
        senderIdentity: aliceKeys,
        fromId: '111111',
        toId: '222222',
        recipientKeyB64: bob.publicKeyB64,
        payload: {'id': 'm1', 't': 'سلام Bob 👋'},
      );

      expect(envelope['spk'], alice.publicKeyB64);
      expect(utf8.decode(base64Decode(envelope['ct'] as String), allowMalformed: true),
          isNot(contains('Bob')));

      final opened = await E2eeCrypto.open(
        recipientIdentity: bobKeys,
        fromId: '111111',
        toId: '222222',
        envelope: envelope,
      );
      expect(opened['t'], 'سلام Bob 👋');
      expect(opened['id'], 'm1');
    });

    test('a third party cannot open it', () async {
      final alice = await E2eeCrypto.newIdentity();
      final bob = await E2eeCrypto.newIdentity();
      final eve = await E2eeCrypto.newIdentity();
      final envelope = await E2eeCrypto.seal(
        senderIdentity: await E2eeCrypto.keyPairFromSeed(alice.seed),
        fromId: '111111',
        toId: '222222',
        recipientKeyB64: bob.publicKeyB64,
        payload: {'t': 'secret'},
      );
      final eveKeys = await E2eeCrypto.keyPairFromSeed(eve.seed);
      await expectLater(
        E2eeCrypto.open(
          recipientIdentity: eveKeys,
          fromId: '111111',
          toId: '222222',
          envelope: envelope,
        ),
        throwsA(isA<E2eeException>()),
      );
    });

    test('tampering or relabeling the sender is detected', () async {
      final alice = await E2eeCrypto.newIdentity();
      final bob = await E2eeCrypto.newIdentity();
      final bobKeys = await E2eeCrypto.keyPairFromSeed(bob.seed);
      final envelope = await E2eeCrypto.seal(
        senderIdentity: await E2eeCrypto.keyPairFromSeed(alice.seed),
        fromId: '111111',
        toId: '222222',
        recipientKeyB64: bob.publicKeyB64,
        payload: {'t': 'hello'},
      );

      // Server claims the message came from someone else.
      await expectLater(
        E2eeCrypto.open(
          recipientIdentity: bobKeys,
          fromId: '333333',
          toId: '222222',
          envelope: envelope,
        ),
        throwsA(isA<E2eeException>()),
      );

      // Ciphertext modified in transit.
      final ct = base64Decode(envelope['ct'] as String);
      ct[0] ^= 0x01;
      await expectLater(
        E2eeCrypto.open(
          recipientIdentity: bobKeys,
          fromId: '111111',
          toId: '222222',
          envelope: {...envelope, 'ct': base64Encode(ct)},
        ),
        throwsA(isA<E2eeException>()),
      );

      // Sender key swapped (impersonation attempt).
      final mallory = await E2eeCrypto.newIdentity();
      await expectLater(
        E2eeCrypto.open(
          recipientIdentity: bobKeys,
          fromId: '111111',
          toId: '222222',
          envelope: {...envelope, 'spk': mallory.publicKeyB64},
        ),
        throwsA(isA<E2eeException>()),
      );
    });

    test('identity survives a restart (rebuilt from the stored seed)', () async {
      final id = await E2eeCrypto.newIdentity();
      final rebuilt = await E2eeCrypto.keyPairFromSeed(id.seed);
      expect(await E2eeCrypto.publicKeyB64Of(rebuilt), id.publicKeyB64);
    });
  });

  group('E2EE files', () {
    test('round trip and tamper detection', () async {
      final data = List<int>.generate(200000, (i) => i % 251);
      final enc = await E2eeCrypto.encryptFile(data);
      expect(enc.data.length, data.length + 16);

      final dec = await E2eeCrypto.decryptFile(enc.data, enc.keyB64, enc.nonceB64);
      expect(dec, data);

      final broken = List<int>.from(enc.data)..[10] ^= 0xff;
      await expectLater(
        E2eeCrypto.decryptFile(broken, enc.keyB64, enc.nonceB64),
        throwsA(isA<E2eeException>()),
      );
    });
  });

  group('Safety number', () {
    test('identical on both phones, different for different keys', () async {
      final a = await E2eeCrypto.newIdentity();
      final b = await E2eeCrypto.newIdentity();
      final c = await E2eeCrypto.newIdentity();
      final fromA = await E2eeCrypto.safetyNumber(
          idA: '111111', keyA: a.publicKeyB64, idB: '222222', keyB: b.publicKeyB64);
      final fromB = await E2eeCrypto.safetyNumber(
          idA: '222222', keyA: b.publicKeyB64, idB: '111111', keyB: a.publicKeyB64);
      final withC = await E2eeCrypto.safetyNumber(
          idA: '111111', keyA: a.publicKeyB64, idB: '222222', keyB: c.publicKeyB64);
      expect(fromA, fromB);
      expect(fromA.length, 12);
      expect(fromA.every((g) => RegExp(r'^\d{5}$').hasMatch(g)), isTrue);
      expect(fromA, isNot(withC));
    });
  });
}
