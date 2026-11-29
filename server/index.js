'use strict';

const { exec } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const cors = require('cors');
const express = require('express');
const { Server } = require('socket.io');

const {
  initPushProviders,
  sendCallWakeupPush,
  sendChatMessagePush,
  getVapidPublicKey,
  getPushStatus,
} = require('./push_service');

const PORT = process.env.PORT || 3000;
const PUBLIC_DIR = path.join(__dirname, 'public');
const UPLOADS_DIR = path.join(__dirname, 'uploads');
const USERS_DB_PATH = path.join(__dirname, 'users.json');
const OFFLINE_MSGS_PATH = path.join(__dirname, 'offline_messages.json');
const MAX_PEERS_PER_ROOM = 2;
const MAX_OFFLINE_MSGS_PER_USER = 100;
const MAX_UPLOAD_BYTES = 10 * 1024 * 1024; // 10 MB per chat attachment
const UPLOAD_RETENTION_MS = 7 * 24 * 60 * 60 * 1000; // Auto-clean after 7 days
const PERSONAL_ID_REGEX = /^\d{4,6}$/;

fs.mkdirSync(UPLOADS_DIR, { recursive: true });

function cleanupOldUploads() {
  try {
    const now = Date.now();
    for (const file of fs.readdirSync(UPLOADS_DIR)) {
      const fullPath = path.join(UPLOADS_DIR, file);
      const stat = fs.statSync(fullPath);
      if (stat.isFile() && now - stat.mtimeMs > UPLOAD_RETENTION_MS) {
        fs.unlinkSync(fullPath);
      }
    }
  } catch (err) {
    console.warn('[Uploads] Cleanup error:', err.message);
  }
}

cleanupOldUploads();
setInterval(cleanupOldUploads, 6 * 60 * 60 * 1000);

// Initialize FCM & APNs VoIP providers gracefully (never crashes if keys are missing)
initPushProviders();

const app = express();
app.set('trust proxy', 1);

app.use(
  cors({
    origin: '*',
    methods: ['GET', 'POST', 'OPTIONS'],
  })
);
app.use(express.json({ limit: '16mb' }));

// Active WebRTC rooms: roomId -> Set<socketId>
const rooms = new Map();

// Registered Personal ID profiles:
// personalId -> { personalId, socketId, fcmToken, apnsVoipToken, platform, updatedAt }
const users = new Map();

// Pending ringing calls: roomId -> { callerId, targetId, callUuid, callType, createdAt }
const pendingCalls = new Map();

// Queued offline chat messages: targetPersonalId -> Array<{ id, fromId, toId, text, timestampMs }>
const offlineMessages = new Map();

function loadOfflineMessagesFromDisk() {
  try {
    if (!fs.existsSync(OFFLINE_MSGS_PATH)) return;
    const raw = fs.readFileSync(OFFLINE_MSGS_PATH, 'utf8');
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === 'object') {
      for (const [targetId, list] of Object.entries(parsed)) {
        if (PERSONAL_ID_REGEX.test(targetId) && Array.isArray(list)) {
          offlineMessages.set(targetId, list);
        }
      }
    }
  } catch (err) {
    console.warn('[Chat] Could not load offline_messages.json:', err.message);
  }
}

let persistMsgsTimer = null;
function schedulePersistOfflineMessages() {
  if (persistMsgsTimer) return;
  persistMsgsTimer = setTimeout(() => {
    persistMsgsTimer = null;
    try {
      const obj = {};
      for (const [id, list] of offlineMessages.entries()) {
        if (list.length > 0) obj[id] = list;
      }
      fs.writeFileSync(OFFLINE_MSGS_PATH, JSON.stringify(obj, null, 2), 'utf8');
    } catch (err) {
      console.error('[Chat] Failed to persist offline_messages.json:', err.message);
    }
  }, 500);
}

function loadUsersFromDisk() {
  try {
    if (!fs.existsSync(USERS_DB_PATH)) return;
    const raw = fs.readFileSync(USERS_DB_PATH, 'utf8');
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === 'object') {
      for (const [personalId, profile] of Object.entries(parsed)) {
        if (PERSONAL_ID_REGEX.test(personalId) && profile && typeof profile === 'object') {
          users.set(personalId, {
            personalId,
            ownerDeviceId: profile.ownerDeviceId || null,
            socketId: null, // Active sockets are always empty on server restart
            fcmToken: profile.fcmToken || null,
            apnsVoipToken: profile.apnsVoipToken || null,
            webPushSubscription: profile.webPushSubscription || null,
            platform: profile.platform || 'unknown',
            updatedAt: profile.updatedAt || Date.now(),
          });
        }
      }
      console.log(`[Users] Loaded ${users.size} registered Personal IDs from users.json`);
    }
  } catch (err) {
    console.warn('[Users] Could not load users.json, starting fresh:', err.message);
  }
}

let persistTimer = null;
function schedulePersistUsers() {
  if (persistTimer) return;
  persistTimer = setTimeout(() => {
    persistTimer = null;
    try {
      const obj = {};
      for (const [id, profile] of users.entries()) {
        obj[id] = {
          personalId: profile.personalId,
          ownerDeviceId: profile.ownerDeviceId || null,
          fcmToken: profile.fcmToken,
          apnsVoipToken: profile.apnsVoipToken,
          webPushSubscription: profile.webPushSubscription,
          platform: profile.platform,
          updatedAt: profile.updatedAt,
        };
      }
      fs.writeFileSync(USERS_DB_PATH, JSON.stringify(obj, null, 2), 'utf8');
    } catch (err) {
      console.error('[Users] Failed to persist users.json:', err.message);
    }
  }, 500);
}

loadUsersFromDisk();
loadOfflineMessagesFromDisk();

// Health check endpoint
app.get('/health', (_req, res) => {
  res.status(200).json({
    status: 'ok',
    service: 'WebRTC Signaling & Web App',
    domain: 'call.zymoweb.com',
    registeredUsers: users.size,
    push: getPushStatus(),
  });
});

// Public VAPID key for iOS 16.4+ PWA & Web Push subscriptions
app.get('/api/push/vapid-public-key', (_req, res) => {
  const publicKey = getVapidPublicKey();
  if (!publicKey) {
    return res.status(503).json({
      ok: false,
      error: 'WEB_PUSH_NOT_CONFIGURED',
    });
  }
  return res.status(200).json({ ok: true, publicKey });
});

function buildIceServers() {
  if (process.env.ICE_SERVERS_JSON) {
    try {
      const parsed = JSON.parse(process.env.ICE_SERVERS_JSON);
      if (Array.isArray(parsed) && parsed.length > 0) {
        return parsed;
      }
    } catch (err) {
      console.warn('[WebRTC] Invalid ICE_SERVERS_JSON env var:', err.message);
    }
  }

  const servers = [
    { urls: 'stun:stun.relay.metered.ca:80' },
    { urls: 'stun:stun.cloudflare.com:3478' },
  ];

  // Optional TURN relay configured via cPanel env vars (critical for Symmetric NAT / restricted networks)
  if (process.env.TURN_URLS) {
    const urls = process.env.TURN_URLS.split(',')
      .map((u) => u.trim())
      .filter(Boolean);
    if (urls.length > 0) {
      const turnEntry = { urls };
      if (process.env.TURN_USERNAME) turnEntry.username = process.env.TURN_USERNAME;
      if (process.env.TURN_CREDENTIAL) turnEntry.credential = process.env.TURN_CREDENTIAL;
      servers.push(turnEntry);
    }
  } else {
    servers.push({ urls: 'stun:stun.l.google.com:19302' });
  }

  return servers;
}

app.get('/api/webrtc/ice-servers', (_req, res) => {
  res.status(200).json({
    ok: true,
    iceServers: buildIceServers(),
  });
});

// Chat photo/file upload endpoint (base64 JSON, up to 10 MB, no extra npm deps)
app.post('/api/chat/upload', (req, res) => {
  try {
    const rawName = String((req.body && req.body.fileName) || 'file').trim();
    const mimeType = String((req.body && req.body.mimeType) || 'application/octet-stream').trim();
    const base64Data = String((req.body && req.body.base64Data) || '').trim();

    if (!base64Data) {
      return res.status(400).json({ ok: false, error: 'EMPTY_FILE' });
    }

    const buffer = Buffer.from(base64Data, 'base64');
    if (buffer.length === 0 || buffer.length > MAX_UPLOAD_BYTES) {
      return res.status(413).json({
        ok: false,
        error: 'FILE_TOO_LARGE',
        message: 'Maximum file size is 10 MB.',
      });
    }

    const safeExt = path
      .extname(rawName)
      .toLowerCase()
      .replace(/[^a-z0-9.]/g, '')
      .slice(0, 12);
    const storedName = `${Date.now()}-${crypto.randomBytes(6).toString('hex')}${safeExt}`;
    fs.writeFileSync(path.join(UPLOADS_DIR, storedName), buffer);

    const fileUrl = `https://call.zymoweb.com/uploads/${encodeURIComponent(storedName)}`;
    return res.status(200).json({
      ok: true,
      url: fileUrl,
      fileName: rawName.slice(0, 180),
      mimeType: mimeType.slice(0, 120),
      fileSize: buffer.length,
    });
  } catch (err) {
    console.error('[Uploads] Failed:', err.message);
    return res.status(500).json({ ok: false, error: 'UPLOAD_FAILED' });
  }
});

// Serve uploaded chat attachments
app.use('/uploads', express.static(UPLOADS_DIR, { maxAge: '7d' }));

// Secure automated deployment endpoint protected by DEPLOY_SECRET env var in cPanel
function handleDeployRequest(req, res) {
  const configuredSecret = process.env.DEPLOY_SECRET;
  if (!configuredSecret) {
    return res.status(503).json({
      ok: false,
      error: 'DEPLOY_SECRET is not configured in cPanel environment variables.',
    });
  }

  const providedSecret = String(
    req.headers['x-deploy-secret'] ||
      (req.body && req.body.secret) ||
      (req.query && req.query.secret) ||
      ''
  );

  const a = Buffer.from(configuredSecret, 'utf8');
  const b = Buffer.from(providedSecret, 'utf8');
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
    return res.status(403).json({ ok: false, error: 'Forbidden' });
  }

  const repoPath = process.env.REPO_PATH || '/home/zymowebc/repositories/zymo-call';
  const deployDir = __dirname;
  const cmd = [
    `cd "${repoPath}"`,
    'git fetch origin',
    'git reset --hard origin/main',
    `cp -f "${repoPath}/server/index.js" "${repoPath}/server/push_service.js" "${repoPath}/server/package.json" "${deployDir}/"`,
    `rm -rf "${deployDir}/public"`,
    `cp -Rf "${repoPath}/server/public" "${deployDir}/public"`,
  ].join(' && ');

  exec(cmd, { timeout: 60000 }, (err, stdout, stderr) => {
    if (err) {
      console.error('[Deploy] Failed:', err.message, stderr);
      return res.status(500).json({
        ok: false,
        error: err.message,
        stdout,
        stderr,
      });
    }

    // Trigger Phusion Passenger automatic restart without external `touch` binary
    try {
      const tmpDir = path.join(deployDir, 'tmp');
      fs.mkdirSync(tmpDir, { recursive: true });
      fs.writeFileSync(path.join(tmpDir, 'restart.txt'), `${Date.now()}\n`, 'utf8');
    } catch (restartErr) {
      console.warn('[Deploy] Could not write tmp/restart.txt:', restartErr.message);
    }

    console.log('[Deploy] Deployment completed successfully.');
    return res.status(200).json({
      ok: true,
      deployedAt: new Date().toISOString(),
      stdout,
    });
  });
}

app.post('/api/deploy', handleDeployRequest);
app.get('/api/deploy', handleDeployRequest);

// Serve Flutter Web static build from ./public (disable stale cache on entrypoints)
app.use(
  express.static(PUBLIC_DIR, {
    setHeaders: (res, filePath) => {
      const base = path.basename(filePath);
      if (
        base === 'index.html' ||
        base === 'flutter_bootstrap.js' ||
        base === 'main.dart.js' ||
        base === 'flutter_service_worker.js' ||
        base === 'zymo_push_sw.js' ||
        base === 'ringtone.js' ||
        base === 'web_push.js' ||
        base === 'FontManifest.json' ||
        base.endsWith('.otf') ||
        base.endsWith('.ttf')
      ) {
        res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
      }
    },
  })
);

// SPA fallback so deep links like https://call.zymoweb.com/?room=123456 load cleanly
app.get('*', (req, res, next) => {
  if (req.path.startsWith('/socket.io')) {
    return next();
  }
  const indexHtml = path.join(PUBLIC_DIR, 'index.html');
  if (fs.existsSync(indexHtml)) {
    return res.sendFile(indexHtml);
  }
  return res.status(200).send(
    '<!DOCTYPE html><html><head><meta charset="utf-8"><title>call.zymoweb.com</title></head>' +
      '<body style="font-family:sans-serif;padding:2rem;background:#0f172a;color:#f8fafc;">' +
      '<h1>WebRTC Signaling Server Running</h1>' +
      '<p>Build the Flutter Web app (<code>flutter build web</code>) and copy <code>app/build/web/*</code> into <code>server/public/</code>.</p>' +
      '<p>Health check: <a href="/health" style="color:#38bdf8;">/health</a></p>' +
      '</body></html>'
  );
});

const server = http.createServer(app);

// Socket.io configured for cPanel / Phusion Passenger compatibility
const io = new Server(server, {
  cors: {
    origin: '*',
    methods: ['GET', 'POST'],
  },
  transports: ['websocket', 'polling'],
  allowEIO3: true,
  pingTimeout: 60000,
  pingInterval: 25000,
});

function clearPendingCall(roomId) {
  const pending = pendingCalls.get(roomId);
  if (pending && Array.isArray(pending.webPushTimers)) {
    for (const timer of pending.webPushTimers) {
      clearTimeout(timer);
    }
  }
  pendingCalls.delete(roomId);
  return pending;
}

function generateRoomId() {
  return String(100000 + crypto.randomInt(900000));
}

function getLiveSocket(socketId) {
  if (!socketId) return null;
  const targetSocket = io.sockets.sockets.get(socketId);
  return targetSocket && targetSocket.connected ? targetSocket : null;
}

function removeSocketFromCurrentRoom(socket) {
  const roomId = socket.data.roomId;
  if (!roomId) return;

  const peers = rooms.get(roomId);
  if (peers) {
    peers.delete(socket.id);
    if (peers.size === 0) {
      rooms.delete(roomId);
    }
  }

  socket.leave(roomId);
  socket.data.roomId = null;

  socket.to(roomId).emit('peer-disconnected', {
    roomId,
    peerId: socket.id,
  });

  console.log(
    `[Room ${roomId}] Peer ${socket.id} left (${peers ? peers.size : 0}/${MAX_PEERS_PER_ROOM})`
  );
}

io.on('connection', (socket) => {
  console.log(`[Socket] Connected: ${socket.id} (transport: ${socket.conn.transport.name})`);

  // Push latest STUN/TURN configuration to every connected client dynamically
  socket.emit('ice-servers', { iceServers: buildIceServers() });

  // =========================================================================
  // 1. Personal ID Uniqueness Check, Registration & Direct Call Signaling
  // =========================================================================

  socket.on('claim-personal-id', (payload, ack) => {
    const personalId = String((payload && payload.personalId) || '').trim();
    const deviceId = String((payload && payload.deviceId) || '').trim();

    if (!PERSONAL_ID_REGEX.test(personalId)) {
      const errRes = { ok: false, code: 'INVALID_PERSONAL_ID', message: 'Personal ID must be 4 to 6 digits.' };
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    const existing = users.get(personalId);
    if (existing && existing.ownerDeviceId && deviceId && existing.ownerDeviceId !== deviceId) {
      const takenRes = {
        ok: false,
        code: 'ID_TAKEN',
        message: `Personal ID ${personalId} is already taken. Please choose another number.`,
      };
      if (typeof ack === 'function') ack(takenRes);
      return;
    }

    // Reserve this Personal ID for this device
    const profile = {
      personalId,
      ownerDeviceId: deviceId || (existing && existing.ownerDeviceId) || null,
      socketId: socket.id,
      fcmToken: (existing && existing.fcmToken) || null,
      apnsVoipToken: (existing && existing.apnsVoipToken) || null,
      webPushSubscription: (existing && existing.webPushSubscription) || null,
      platform: (existing && existing.platform) || 'unknown',
      updatedAt: Date.now(),
    };
    users.set(personalId, profile);
    socket.data.personalId = personalId;
    schedulePersistUsers();

    console.log(`[Users] Claimed ID ${personalId} for device ${profile.ownerDeviceId || 'legacy'}`);
    if (typeof ack === 'function') ack({ ok: true, personalId });
  });

  socket.on('register-user', (payload, ack) => {
    const personalId = String((payload && payload.personalId) || '').trim();
    const deviceId = String((payload && payload.deviceId) || '').trim();
    if (!PERSONAL_ID_REGEX.test(personalId)) {
      const errRes = { ok: false, error: 'INVALID_PERSONAL_ID' };
      socket.emit('register-error', errRes);
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    const existing = users.get(personalId);
    if (existing && existing.ownerDeviceId && deviceId && existing.ownerDeviceId !== deviceId) {
      const errRes = {
        ok: false,
        error: 'ID_TAKEN',
        message: `Personal ID ${personalId} belongs to another device.`,
      };
      socket.emit('register-error', errRes);
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    // Clear previous Personal ID binding on this socket if changing IDs
    const prevId = socket.data.personalId;
    if (prevId && prevId !== personalId) {
      const prevProfile = users.get(prevId);
      if (prevProfile && prevProfile.socketId === socket.id) {
        prevProfile.socketId = null;
      }
    }

    const base = existing || {};
    const profile = {
      personalId,
      ownerDeviceId: base.ownerDeviceId || deviceId || null,
      socketId: socket.id,
      fcmToken: payload.fcmToken !== undefined ? payload.fcmToken : base.fcmToken || null,
      apnsVoipToken:
        payload.apnsVoipToken !== undefined ? payload.apnsVoipToken : base.apnsVoipToken || null,
      webPushSubscription:
        payload.webPushSubscription !== undefined
          ? payload.webPushSubscription
          : base.webPushSubscription || null,
      platform: payload.platform || base.platform || 'unknown',
      updatedAt: Date.now(),
    };

    users.set(personalId, profile);
    socket.data.personalId = personalId;
    schedulePersistUsers();

    console.log(
      `[Users] Registered ID ${personalId} (socket=${socket.id}, platform=${profile.platform}, fcm=${Boolean(
        profile.fcmToken
      )}, apns=${Boolean(profile.apnsVoipToken)}, webPush=${Boolean(profile.webPushSubscription)})`
    );

    const res = { ok: true, personalId };
    socket.emit('user-registered', res);
    if (typeof ack === 'function') ack(res);

    // Flush any queued offline chat messages waiting for this Personal ID
    const queued = offlineMessages.get(personalId);
    if (queued && queued.length > 0) {
      offlineMessages.delete(personalId);
      schedulePersistOfflineMessages();
      for (const msg of queued) {
        socket.emit('new-message', msg);
      }
      console.log(`[Chat] Delivered ${queued.length} queued message(s) to ID ${personalId}`);
    }
  });

  socket.on('send-message', async (payload, ack) => {
    const fromId = String((payload && payload.fromId) || socket.data.personalId || '').trim();
    const toId = String((payload && payload.toId) || '').trim();
    const text = String((payload && payload.text) || '').trim();
    const attachmentUrl = payload && payload.attachmentUrl ? String(payload.attachmentUrl).trim() : null;
    const attachmentName = payload && payload.attachmentName ? String(payload.attachmentName).trim().slice(0, 180) : null;
    const attachmentMime = payload && payload.attachmentMime ? String(payload.attachmentMime).trim().slice(0, 120) : null;
    const attachmentSize = payload && payload.attachmentSize ? Number(payload.attachmentSize) : null;
    const id = String((payload && payload.id) || crypto.randomUUID());
    const timestampMs = Number((payload && payload.timestampMs) || Date.now());

    if (!PERSONAL_ID_REGEX.test(fromId) || !PERSONAL_ID_REGEX.test(toId) || (!text && !attachmentUrl)) {
      if (typeof ack === 'function') ack({ ok: false, error: 'INVALID_MESSAGE' });
      return;
    }

    const msg = {
      id,
      fromId,
      toId,
      text: text.slice(0, 4000),
      attachmentUrl,
      attachmentName,
      attachmentMime,
      attachmentSize,
      timestampMs,
    };

    const targetProfile = users.get(toId);
    const targetSocket = targetProfile ? getLiveSocket(targetProfile.socketId) : null;

    if (targetSocket) {
      targetSocket.emit('new-message', msg);
      if (typeof ack === 'function') ack({ ok: true, delivered: true, id });
      return;
    }

    // Queue message for offline delivery when the recipient comes back online
    let queue = offlineMessages.get(toId);
    if (!queue) {
      queue = [];
      offlineMessages.set(toId, queue);
    }
    queue.push(msg);
    if (queue.length > MAX_OFFLINE_MSGS_PER_USER) {
      queue.splice(0, queue.length - MAX_OFFLINE_MSGS_PER_USER);
    }
    schedulePersistOfflineMessages();

    if (targetProfile) {
      const previewText =
        msg.text ||
        (attachmentMime && attachmentMime.startsWith('image/')
          ? '📷 Photo'
          : `📎 ${attachmentName || 'File'}`);
      await sendChatMessagePush(targetProfile, {
        fromId,
        text: previewText,
        messageId: id,
      });
    }

    if (typeof ack === 'function') ack({ ok: true, queued: true, id });
  });

  socket.on('call-user', async (payload, ack) => {
    const callerId = String((payload && payload.callerId) || socket.data.personalId || '').trim();
    const targetId = String((payload && payload.targetId) || '').trim();
    const roomId = String((payload && payload.roomId) || generateRoomId()).trim();
    const callUuid = String((payload && payload.callUuid) || crypto.randomUUID());
    const callType = payload && payload.callType === 'audio' ? 'audio' : 'video';

    if (!PERSONAL_ID_REGEX.test(callerId) || !PERSONAL_ID_REGEX.test(targetId)) {
      const errRes = {
        ok: false,
        code: 'INVALID_ID',
        message: 'Caller and recipient IDs must be 4 to 6 digits.',
      };
      socket.emit('call-error', errRes);
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    if (callerId === targetId) {
      const errRes = {
        ok: false,
        code: 'SELF_CALL',
        message: 'You cannot call your own Personal ID.',
      };
      socket.emit('call-error', errRes);
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    const targetProfile = users.get(targetId);
    if (!targetProfile) {
      const errRes = {
        ok: false,
        code: 'USER_NOT_FOUND',
        message: `Personal ID ${targetId} is not registered yet.`,
      };
      socket.emit('call-error', errRes);
      if (typeof ack === 'function') ack(errRes);
      return;
    }

    const pendingEntry = {
      callerId,
      targetId,
      roomId,
      callUuid,
      callType,
      webPushTimers: [],
      createdAt: Date.now(),
    };
    pendingCalls.set(roomId, pendingEntry);

    const targetSocket = getLiveSocket(targetProfile.socketId);
    if (targetSocket) {
      console.log(`[Call] ${callerId} -> ${targetId} (${callType}, room=${roomId}) via live Socket.io`);
      targetSocket.emit('incoming-call', {
        callerId,
        targetId,
        roomId,
        callUuid,
        callType,
      });

      const res = { ok: true, targetId, roomId, callUuid, callType, delivery: 'socket' };
      socket.emit('call-ringing', res);
      if (typeof ack === 'function') ack(res);
      return;
    }

    // Target is offline or backgrounded: wake up via FCM (Android) and/or APNs VoIP (iOS) / Web Push
    console.log(
      `[Call] ${callerId} -> ${targetId} (${callType}, room=${roomId}) offline — dispatching push wake-up`
    );
    const pushResult = await sendCallWakeupPush(targetProfile, {
      callerId,
      roomId,
      callUuid,
      callType,
      type: 'incoming_call',
    });

    // For iOS/Web PWA users, repeat Web Push ring alert 2 more times (every 4s) until answered/cancelled
    if (targetProfile.webPushSubscription && pushResult.webPush && pushResult.webPush.sent) {
      for (const delayMs of [4000, 8000]) {
        const timer = setTimeout(async () => {
          const stillPending = pendingCalls.get(roomId);
          if (!stillPending) return;
          const latestProfile = users.get(targetId);
          if (!latestProfile || getLiveSocket(latestProfile.socketId)) return;
          if (!latestProfile.webPushSubscription) return;
          await sendCallWakeupPush(
            { webPushSubscription: latestProfile.webPushSubscription },
            {
              callerId,
              roomId,
              callUuid,
              callType,
              type: 'incoming_call',
            }
          );
        }, delayMs);
        pendingEntry.webPushTimers.push(timer);
      }
    }

    const res = {
      ok: true,
      targetId,
      roomId,
      callUuid,
      callType,
      delivery: 'push',
      pushResult,
    };
    socket.emit('call-ringing', res);
    if (typeof ack === 'function') ack(res);
  });

  socket.on('call-accepted', (payload) => {
    if (!payload) return;
    const roomId = String(payload.roomId || '').trim();
    const pending = clearPendingCall(roomId);
    const callerId = String(payload.callerId || (pending && pending.callerId) || '').trim();
    const targetId = String(payload.targetId || socket.data.personalId || '').trim();
    const callUuid = String(payload.callUuid || (pending && pending.callUuid) || '');
    const callType = String(payload.callType || (pending && pending.callType) || 'video');

    const callerProfile = users.get(callerId);
    const callerSocket = callerProfile ? getLiveSocket(callerProfile.socketId) : null;
    if (callerSocket) {
      callerSocket.emit('call-accepted', {
        callerId,
        targetId,
        roomId,
        callUuid,
        callType,
      });
    }
    console.log(`[Call] Accepted by ${targetId} for caller ${callerId} (${callType}, room=${roomId})`);
  });

  socket.on('call-rejected', (payload) => {
    if (!payload) return;
    const roomId = String(payload.roomId || '').trim();
    const pending = clearPendingCall(roomId);
    const callerId = String(payload.callerId || (pending && pending.callerId) || '').trim();
    const targetId = String(payload.targetId || socket.data.personalId || '').trim();
    const callUuid = String(payload.callUuid || (pending && pending.callUuid) || '');
    const reason = String(payload.reason || 'declined');

    const callerProfile = users.get(callerId);
    const callerSocket = callerProfile ? getLiveSocket(callerProfile.socketId) : null;
    if (callerSocket) {
      callerSocket.emit('call-rejected', {
        callerId,
        targetId,
        roomId,
        callUuid,
        reason,
      });
    }
    console.log(`[Call] Rejected by ${targetId} for caller ${callerId} (room=${roomId}, reason=${reason})`);
  });

  socket.on('cancel-call', async (payload) => {
    if (!payload) return;
    const roomId = String(payload.roomId || '').trim();
    const pending = clearPendingCall(roomId);
    const callerId = String(payload.callerId || socket.data.personalId || '').trim();
    const targetId = String(payload.targetId || (pending && pending.targetId) || '').trim();
    const callUuid = String(payload.callUuid || (pending && pending.callUuid) || '');

    const targetProfile = users.get(targetId);
    if (!targetProfile) return;

    const targetSocket = getLiveSocket(targetProfile.socketId);
    if (targetSocket) {
      targetSocket.emit('call-cancelled', {
        callerId,
        targetId,
        roomId,
        callUuid,
      });
    } else {
      await sendCallWakeupPush(targetProfile, {
        callerId,
        roomId,
        callUuid,
        type: 'call_cancelled',
      });
    }
    console.log(`[Call] Cancelled by ${callerId} -> ${targetId} (room=${roomId})`);
  });

  // =========================================================================
  // 2. WebRTC Room Signaling (max 2 peers per room)
  // =========================================================================

  socket.on('join-room', (payload, ack) => {
    const rawRoomId = typeof payload === 'string' ? payload : payload && payload.roomId;
    const roomId = String(rawRoomId || '').trim();

    if (!roomId) {
      const errorRes = { ok: false, error: 'INVALID_ROOM_ID' };
      socket.emit('room-error', errorRes);
      if (typeof ack === 'function') ack(errorRes);
      return;
    }

    if (socket.data.roomId && socket.data.roomId !== roomId) {
      removeSocketFromCurrentRoom(socket);
    }

    let peers = rooms.get(roomId);
    if (!peers) {
      peers = new Set();
      rooms.set(roomId, peers);
    }

    if (!peers.has(socket.id) && peers.size >= MAX_PEERS_PER_ROOM) {
      console.log(`[Room ${roomId}] Rejected ${socket.id}: room is full`);
      const fullRes = { ok: false, error: 'ROOM_FULL', roomId };
      socket.emit('room-full', { roomId });
      if (typeof ack === 'function') ack(fullRes);
      return;
    }

    peers.add(socket.id);
    socket.join(roomId);
    socket.data.roomId = roomId;

    const peerCount = peers.size;
    // The 2nd peer to join initiates the WebRTC offer to avoid offer glare
    const isInitiator = peerCount === 2;

    console.log(
      `[Room ${roomId}] Peer ${socket.id} joined (${peerCount}/${MAX_PEERS_PER_ROOM}, initiator=${isInitiator})`
    );

    const joinedPayload = { ok: true, roomId, peerCount, isInitiator };
    socket.emit('room-joined', joinedPayload);
    if (typeof ack === 'function') ack(joinedPayload);

    if (peerCount === 2) {
      socket.to(roomId).emit('peer-joined', {
        roomId,
        peerId: socket.id,
      });
    }
  });

  socket.on('offer', (payload) => {
    if (!payload) return;
    const roomId = payload.roomId || socket.data.roomId;
    if (!roomId || socket.data.roomId !== roomId) return;

    socket.to(roomId).emit('offer', {
      roomId,
      sdp: payload.sdp,
      type: payload.type || 'offer',
      from: socket.id,
    });
  });

  socket.on('answer', (payload) => {
    if (!payload) return;
    const roomId = payload.roomId || socket.data.roomId;
    if (!roomId || socket.data.roomId !== roomId) return;

    socket.to(roomId).emit('answer', {
      roomId,
      sdp: payload.sdp,
      type: payload.type || 'answer',
      from: socket.id,
    });
  });

  socket.on('ice-candidate', (payload) => {
    if (!payload) return;
    const roomId = payload.roomId || socket.data.roomId;
    if (!roomId || socket.data.roomId !== roomId) return;

    socket.to(roomId).emit('ice-candidate', {
      roomId,
      candidate: payload.candidate,
      sdpMid: payload.sdpMid,
      sdpMLineIndex: payload.sdpMLineIndex,
      from: socket.id,
    });
  });

  socket.on('leave-room', () => {
    removeSocketFromCurrentRoom(socket);
  });

  socket.on('disconnect', (reason) => {
    console.log(`[Socket] Disconnected: ${socket.id} (${reason})`);
    removeSocketFromCurrentRoom(socket);

    // Mark user offline on socket disconnect while preserving push tokens
    const personalId = socket.data.personalId;
    if (personalId) {
      const profile = users.get(personalId);
      if (profile && profile.socketId === socket.id) {
        profile.socketId = null;
        console.log(`[Users] ID ${personalId} went offline (push tokens retained)`);
      }
    }
  });
});

server.listen(PORT, () => {
  console.log(`WebRTC Signaling & Web App server listening on port ${PORT}`);
});
