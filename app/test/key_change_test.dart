import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zymo_call/services/e2ee_crypto.dart';
import 'package:zymo_call/services/e2ee_service.dart';
import 'package:zymo_call/services/secure_messaging.dart';

const myId = '222222';
const peerId = '111111';

Future<Map<String, dynamic>> incoming(
  String id,
  String text, {
  required ({List<int> seed, String publicKeyB64}) from,
  required String toKey,
}) async {
  final envelope = await E2eeCrypto.seal(
    senderIdentity: await E2eeCrypto.keyPairFromSeed(from.seed),
    fromId: peerId,
    toId: myId,
    recipientKeyB64: toKey,
    payload: {'id': id, 't': text},
  );
  return {'id': id, 'fromId': peerId, 'toId': myId, 'timestampMs': 1, 'enc': envelope};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('changed key: warn once, hold messages, release them after accepting', () async {
    final e2ee = E2eeService.instance;
    final myKey = await e2ee.ensureIdentity();
    final oldPeer = await E2eeCrypto.newIdentity();
    final newPeer = await E2eeCrypto.newIdentity();

    // First contact pins the old key.
    final m1 = await SecureMessaging.receive(
        await incoming('m1', 'hello', from: oldPeer, toKey: myKey),
        myId: myId);
    expect(m1!.text, 'hello');
    expect(await e2ee.pendingKeyFor(peerId), isNull);

    // A different key: one warning, message held.
    final m2 = await SecureMessaging.receive(
        await incoming('m2', 'second', from: newPeer, toKey: myKey),
        myId: myId);
    expect(m2!.id, startsWith('keychange-'));
    expect(m2.text, isNot(contains('second')));
    expect(await e2ee.pendingKeyFor(peerId), newPeer.publicKeyB64);

    // More messages with the same new key are held silently.
    final m3 = await SecureMessaging.receive(
        await incoming('m3', 'third', from: newPeer, toKey: myKey),
        myId: myId);
    expect(m3, isNull);

    // Accepting releases the held messages, in order.
    final released = await SecureMessaging.acceptNewKey(peerId, myId: myId);
    expect(released.map((m) => m.text), ['second', 'third']);
    expect(await e2ee.pendingKeyFor(peerId), isNull);
    expect(await e2ee.pinnedKeyFor(peerId), newPeer.publicKeyB64);

    // From now on the new key is trusted and the old one is the stranger.
    final m4 = await SecureMessaging.receive(
        await incoming('m4', 'fourth', from: newPeer, toKey: myKey),
        myId: myId);
    expect(m4!.text, 'fourth');
    final m5 = await SecureMessaging.receive(
        await incoming('m5', 'old', from: oldPeer, toKey: myKey),
        myId: myId);
    expect(m5!.id, startsWith('keychange-'));
  });

  test('original key coming back clears the warning', () async {
    final e2ee = E2eeService.instance;
    const id = '333333';
    final a = await E2eeCrypto.newIdentity();
    final b = await E2eeCrypto.newIdentity();
    expect(await e2ee.checkAndPin(id, a.publicKeyB64), KeyPinStatus.firstSeen);
    expect(await e2ee.checkAndPin(id, b.publicKeyB64), KeyPinStatus.changed);
    expect(await e2ee.markPending(id, b.publicKeyB64), isTrue);
    expect(await e2ee.markPending(id, b.publicKeyB64), isFalse);
    expect(await e2ee.checkAndPin(id, a.publicKeyB64), KeyPinStatus.matches);
    expect(await e2ee.pendingKeyFor(id), isNull);
  });
}
