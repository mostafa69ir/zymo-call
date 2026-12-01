'use strict';
// Security regression tests. NEVER run against production.
// Usage: cd server && npm i --no-save socket.io-client
//        PORT=3999 DEPLOY_SECRET=topsecret node index.js   (in a scratch copy, fresh users.json)
//        node tests/security_test.js
const { io } = require('socket.io-client');

const URL = process.env.TEST_URL || 'http://localhost:3999';
const results = [];
const check = (name, cond, extra = '') => {
  results.push(`${cond ? 'PASS' : 'FAIL'}  ${name}${extra ? '  -> ' + extra : ''}`);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const conn = () =>
  new Promise((resolve) => {
    const s = io(URL, { transports: ['websocket'], forceNew: true });
    s.on('connect', () => resolve(s));
  });
const ack = (s, ev, payload) => new Promise((r) => s.emit(ev, payload, r));
const once = (s, ev, ms = 800) =>
  new Promise((r) => {
    const t = setTimeout(() => r(null), ms);
    s.once(ev, (d) => {
      clearTimeout(t);
      r(d);
    });
  });

const crypto = require('crypto');
const key32 = () => crypto.randomBytes(32).toString('base64');
const KEY_A = key32();
const KEY_B = key32();
const KEY_X = key32();
const env = (spk = KEY_X) => ({
  v: 1,
  spk,
  epk: key32(),
  n: crypto.randomBytes(12).toString('base64'),
  ct: crypto.randomBytes(40).toString('base64'),
  tag: crypto.randomBytes(16).toString('base64'),
});

const DEV_A = '11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DEV_B = '22222222-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DEV_X = '99999999-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, 'e');

(async () => {
  const alice = await conn();
  const bob = await conn();
  const attacker = await conn();

  let r = await ack(alice, 'register-user', { personalId: '111111', deviceId: DEV_A, platform: 'web', identityKey: KEY_A });
  check('Alice registers', r.ok === true);
  r = await ack(bob, 'register-user', { personalId: '222222', deviceId: DEV_B, platform: 'web', identityKey: KEY_B });
  check('Bob registers', r.ok === true);

  // 1. ID takeover
  r = await ack(attacker, 'register-user', { personalId: '111111', platform: 'web' });
  check('Takeover without deviceId blocked', r.ok === false, r.error);
  r = await ack(attacker, 'register-user', { personalId: '111111', deviceId: DEV_X, platform: 'web' });
  check('Takeover with wrong deviceId blocked', r.ok === false, r.error);
  r = await ack(attacker, 'claim-personal-id', { personalId: '111111', deviceId: '' });
  check('Claim without deviceId blocked', r.ok === false, r.code);

  // 2. Spoofing
  const unreg = await conn();
  r = await ack(unreg, 'send-message', { fromId: '111111', toId: '222222', enc: env() });
  check('Unregistered socket cannot send', r.ok === false, r.error);

  r = await ack(attacker, 'register-user', { personalId: '333333', deviceId: DEV_X, platform: 'web', identityKey: KEY_X });
  check('Attacker registers own ID', r.ok === true);
  const bobGets = once(bob, 'new-message');
  r = await ack(attacker, 'send-message', { fromId: '111111', toId: '222222', enc: env() });
  const m = await bobGets;
  check('Spoofed fromId replaced with real sender', m && m.fromId === '333333', m && m.fromId);

  // --- End-to-end encryption
  r = await ack(attacker, 'send-message', { toId: '222222', text: 'plain hello' });
  check('Plaintext message rejected', r.ok === false && r.error === 'ENCRYPTION_REQUIRED', r.error);
  r = await ack(attacker, 'send-message', { toId: '222222', enc: { v: 1, spk: 'x', epk: 'y', n: 'z', ct: 'w', tag: 'q' } });
  check('Malformed envelope rejected', r.ok === false && r.error === 'ENCRYPTION_REQUIRED', r.error);
  r = await ack(attacker, 'send-message', { toId: '222222', enc: { ...env(), ct: 'A'.repeat(30000) } });
  check('Oversized envelope rejected', r.ok === false, r.error);

  const sent = env(KEY_X);
  const bobGets2 = once(bob, 'new-message');
  r = await ack(attacker, 'send-message', { toId: '222222', enc: sent, text: 'leak?', attachmentUrl: 'https://call.zymoweb.com/uploads/x.png' });
  const m2 = await bobGets2;
  check('Envelope delivered unchanged', m2 && JSON.stringify(m2.enc) === JSON.stringify(sent));
  check('No plaintext fields relayed', m2 && m2.text === undefined && m2.attachmentUrl === undefined);

  r = await ack(bob, 'get-identity-key', { personalId: '111111' });
  check('Identity key lookup', r.ok === true && r.identityKey === KEY_A);
  r = await ack(unreg, 'get-identity-key', { personalId: '111111' });
  check('Key lookup needs registration', r.ok === false && r.error === 'NOT_REGISTERED');

  const legacy = await conn();
  await ack(legacy, 'register-user', { personalId: '444444', deviceId: '44444444-dddd-4ddd-8ddd-dddddddddddd', platform: 'web' });
  r = await ack(bob, 'send-message', { toId: '444444', enc: env(KEY_B) });
  check('Recipient without key gets RECIPIENT_NOT_UPGRADED', r.ok === false && r.error === 'RECIPIENT_NOT_UPGRADED', r.error);
  await ack(alice, 'register-user', { personalId: '111111', deviceId: DEV_A, platform: 'web' });
  r = await ack(bob, 'get-identity-key', { personalId: '111111' });
  check('Re-register without key keeps existing key', r.identityKey === KEY_A);

  r = await ack(attacker, 'send-message', { toId: '555555', enc: env() });
  check('No queue for unregistered recipient', r.ok === false && r.error === 'USER_NOT_FOUND');

  // 3. Call rooms
  const bobIncoming = once(bob, 'incoming-call');
  r = await ack(attacker, 'call-user', { callerId: '111111', targetId: '222222', roomId: '654321' });
  const spoofCall = await bobIncoming;
  check('Spoofed callerId replaced', spoofCall && spoofCall.callerId === '333333', spoofCall && spoofCall.callerId);
  attacker.emit('cancel-call', { roomId: '654321' });
  await sleep(100);

  const bobIncoming2 = once(bob, 'incoming-call');
  r = await ack(alice, 'call-user', { targetId: '222222', roomId: '123456', callType: 'video' });
  check('Alice calls Bob', r.ok === true, r.code);
  check('Bob sees Alice ringing', (await bobIncoming2)?.callerId === '111111');

  r = await ack(attacker, 'join-room', { roomId: '123456' });
  check('Attacker cannot join call room', r.ok === false && r.error === 'NOT_ALLOWED', r.error);
  r = await ack(attacker, 'join-room', { roomId: '123456', personalId: '222222', deviceId: DEV_X });
  check('Attacker with fake creds cannot join', r.ok === false, r.error);

  const aliceAcceptedFake = once(alice, 'call-accepted', 400);
  attacker.emit('call-accepted', { roomId: '123456', targetId: '222222', callerId: '111111' });
  check('Fake accept ignored', (await aliceAcceptedFake) === null);

  r = await ack(alice, 'call-user', { targetId: '222222', roomId: '123456' });
  check('Room number reuse refused', r.ok === false && r.code === 'ROOM_IN_USE', r.code);

  // Bob answers from a fresh, not-yet-registered socket (notification cold start)
  const bobCold = await conn();
  const aliceAccepted = once(alice, 'call-accepted');
  bobCold.emit('call-accepted', { roomId: '123456', targetId: '222222', deviceId: DEV_B });
  check('Real accept from cold-start socket works', (await aliceAccepted)?.targetId === '222222');
  r = await ack(bobCold, 'join-room', { roomId: '123456', personalId: '222222', deviceId: DEV_B });
  check('Bob joins with credentials', r.ok === true, r.error);
  r = await ack(alice, 'join-room', { roomId: '123456' });
  check('Alice joins', r.ok === true && r.isInitiator === true);

  // Share-link rooms (not from a direct call) stay open
  r = await ack(unreg, 'join-room', { roomId: '777777' });
  check('Invite-link room still open', r.ok === true);

  // 4. Uploads
  const png = Buffer.from('89504e470d0a1a0a', 'hex').toString('base64');
  const up = (headers, fileName) =>
    fetch(URL + '/api/chat/upload', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...headers },
      body: JSON.stringify({ fileName, mimeType: 'x', base64Data: png }),
    });
  let res = await up({}, 'a.png');
  check('Upload without login refused', res.status === 401);
  const auth = { 'X-Zymo-Personal-Id': '111111', 'X-Zymo-Device-Id': DEV_A };
  res = await up(auth, 'evil.html');
  check('HTML upload refused', res.status === 415);
  res = await up(auth, 'evil.svg');
  check('SVG upload refused', res.status === 415);
  res = await up(auth, 'secret.enc');
  check('Encrypted .enc upload accepted', res.status === 200);
  res = await up(auth, 'photo.png');
  const body = await res.json();
  check('PNG upload works', res.status === 200 && body.ok);
  const local = body.url.replace('https://call.zymoweb.com', URL);
  const got = await fetch(local);
  check(
    'Uploads served sandboxed',
    (got.headers.get('content-security-policy') || '').includes('sandbox') &&
      got.headers.get('x-content-type-options') === 'nosniff'
  );

  // 5. Deploy endpoint
  res = await fetch(URL + '/api/deploy?secret=topsecret', { method: 'POST' });
  check('Deploy secret in URL refused', res.status === 403);
  res = await fetch(URL + '/api/deploy', { method: 'POST', headers: { 'x-deploy-secret': 'wrong' } });
  check('Wrong deploy secret refused', res.status === 403);
  res = await fetch(URL + '/api/deploy?secret=topsecret');
  const txt = await res.text();
  check('GET /api/deploy no longer deploys', !txt.includes('deployedAt') && !txt.includes('Forbidden'));

  // 6. Account recovery
  const recToken = crypto.randomBytes(32);
  const recHash = crypto.createHash('sha256').update(recToken).digest('base64');
  const blob = {
    v: 1,
    n: crypto.randomBytes(12).toString('base64'),
    ct: crypto.randomBytes(120).toString('base64'),
    tag: crypto.randomBytes(16).toString('base64'),
  };
  r = await ack(unreg, 'set-recovery', { authHash: recHash, blob });
  check('Unregistered socket cannot set recovery', r.ok === false, r.error);
  r = await ack(alice, 'set-recovery', { authHash: 'short', blob });
  check('Invalid recovery hash rejected', r.ok === false, r.error);
  r = await ack(alice, 'set-recovery', { authHash: recHash, blob: { ...blob, ct: 'A'.repeat(5000) } });
  check('Oversized recovery blob rejected', r.ok === false, r.error);
  r = await ack(alice, 'set-recovery', { authHash: recHash, blob });
  check('Owner saves recovery backup', r.ok === true, r.error);
  const stranger = await conn();
  r = await ack(stranger, 'recover-account', { personalId: '111111', authToken: key32() });
  check('Wrong recovery code refused', r.ok === false && !r.blob, r.error);
  r = await ack(stranger, 'recover-account', { personalId: '111111', authToken: recHash });
  check('Sending the stored hash itself does not work', r.ok === false, r.error);
  r = await ack(stranger, 'recover-account', { personalId: '111111', authToken: recToken.toString('base64') });
  check('Right recovery code returns the encrypted backup', r.ok === true && r.blob && r.blob.ct === blob.ct);
  r = await ack(stranger, 'recover-account', { personalId: '222222', authToken: recToken.toString('base64') });
  check('Recovery code only works for its own ID', r.ok === false, r.error);
  r = await ack(alice, 'register-user', { personalId: '111111', deviceId: DEV_A, platform: 'web', identityKey: KEY_A });
  r = await ack(stranger, 'recover-account', { personalId: '111111', authToken: recToken.toString('base64') });
  check('Re-registering keeps the recovery backup', r.ok === true);
  let recLimited = false;
  for (let i = 0; i < 12; i++) {
    const rr = await ack(stranger, 'recover-account', { personalId: '111111', authToken: key32() });
    if (rr.error === 'RATE_LIMITED') recLimited = true;
  }
  check('Recovery attempts are rate limited', recLimited);

  // 7. Rate limiting
  const spammer = await conn();
  let limited = false;
  for (let i = 0; i < 40; i++) {
    const rr = await ack(spammer, 'claim-personal-id', { personalId: String(400000 + i), deviceId: DEV_X });
    if (rr.code === 'RATE_LIMITED') limited = true;
  }
  check('ID claiming is rate limited', limited);

  console.log(results.join('\n'));
  const failed = results.filter((l) => l.startsWith('FAIL')).length;
  console.log(`\n${results.length - failed}/${results.length} passed`);
  process.exit(failed ? 1 : 0);
})();
