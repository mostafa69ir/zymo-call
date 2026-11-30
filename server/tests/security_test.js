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

const DEV_A = '11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DEV_B = '22222222-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DEV_X = '99999999-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, 'e');

(async () => {
  const alice = await conn();
  const bob = await conn();
  const attacker = await conn();

  let r = await ack(alice, 'register-user', { personalId: '111111', deviceId: DEV_A, platform: 'web' });
  check('Alice registers', r.ok === true);
  r = await ack(bob, 'register-user', { personalId: '222222', deviceId: DEV_B, platform: 'web' });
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
  r = await ack(unreg, 'send-message', { fromId: '111111', toId: '222222', text: 'hi' });
  check('Unregistered socket cannot send', r.ok === false, r.error);

  r = await ack(attacker, 'register-user', { personalId: '333333', deviceId: DEV_X, platform: 'web' });
  check('Attacker registers own ID', r.ok === true);
  const bobGets = once(bob, 'new-message');
  r = await ack(attacker, 'send-message', { fromId: '111111', toId: '222222', text: 'I am Alice' });
  const m = await bobGets;
  check('Spoofed fromId replaced with real sender', m && m.fromId === '333333', m && m.fromId);

  const bobGets2 = once(bob, 'new-message');
  r = await ack(attacker, 'send-message', { toId: '222222', text: 'x', attachmentUrl: 'https://evil.example/x.png' });
  const m2 = await bobGets2;
  check('Foreign attachment URL dropped', m2 && m2.attachmentUrl === null);

  r = await ack(attacker, 'send-message', { toId: '555555', text: 'junk' });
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

  // 6. Rate limiting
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
