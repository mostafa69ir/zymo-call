'use strict';

const fs = require('fs');
const http = require('http');
const path = require('path');
const cors = require('cors');
const express = require('express');
const { Server } = require('socket.io');

const PORT = process.env.PORT || 3000;
const PUBLIC_DIR = path.join(__dirname, 'public');
const MAX_PEERS_PER_ROOM = 2;

const app = express();
app.set('trust proxy', 1);

app.use(
  cors({
    origin: '*',
    methods: ['GET', 'POST', 'OPTIONS'],
  })
);
app.use(express.json());

// Track active rooms: roomId -> Set<socketId>
const rooms = new Map();

// Health check endpoint
app.get('/health', (_req, res) => {
  res.status(200).json({
    status: 'ok',
    service: 'WebRTC Signaling & Web App',
    domain: 'call.zymoweb.com',
  });
});

// Serve Flutter Web static build from ./public
app.use(express.static(PUBLIC_DIR));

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

  console.log(`[Room ${roomId}] Peer ${socket.id} left (${peers ? peers.size : 0}/${MAX_PEERS_PER_ROOM})`);
}

io.on('connection', (socket) => {
  console.log(`[Socket] Connected: ${socket.id} (transport: ${socket.conn.transport.name})`);

  socket.on('join-room', (payload, ack) => {
    const rawRoomId = typeof payload === 'string' ? payload : payload && payload.roomId;
    const roomId = String(rawRoomId || '').trim();

    if (!roomId) {
      const errorRes = { ok: false, error: 'INVALID_ROOM_ID' };
      socket.emit('room-error', errorRes);
      if (typeof ack === 'function') ack(errorRes);
      return;
    }

    // Leave any previous room if socket is switching rooms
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
  });
});

server.listen(PORT, () => {
  console.log(`WebRTC Signaling & Web App server listening on port ${PORT}`);
});
