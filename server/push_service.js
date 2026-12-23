'use strict';

const fs = require('fs');
const path = require('path');

let firebaseAdmin = null;
let fcmEnabled = false;

let apn = null;
let apnProvider = null;
let apnsTopic = null;

let webpush = null;
let webPushEnabled = false;
let vapidPublicKey = null;

const VAPID_KEYS_PATH = path.join(__dirname, 'vapid-keys.json');

/**
 * Safely initializes Firebase Admin SDK (FCM), Apple PushKit (APNs VoIP),
 * and VAPID Web Push (for iOS 16.4+ PWA & desktop browsers).
 * Never crashes the server if credentials or optional packages are absent.
 */
function initPushProviders() {
  initFirebaseAdmin();
  initApnsVoip();
  initWebPush();
}

function initFirebaseAdmin() {
  try {
    firebaseAdmin = require('firebase-admin');
  } catch (err) {
    console.warn('[Push/FCM] firebase-admin package not installed yet. Skipping FCM init.');
    return;
  }

  try {
    let serviceAccount = null;

    if (process.env.FIREBASE_SERVICE_ACCOUNT_JSON) {
      serviceAccount = JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT_JSON);
    } else {
      const saPath = path.resolve(
        __dirname,
        process.env.FIREBASE_SERVICE_ACCOUNT_PATH || './firebase-service-account.json'
      );
      if (fs.existsSync(saPath)) {
        serviceAccount = JSON.parse(fs.readFileSync(saPath, 'utf8'));
      }
    }

    if (!serviceAccount) {
      console.warn(
        '[Push/FCM] Credentials not found (expected FIREBASE_SERVICE_ACCOUNT_JSON or ./firebase-service-account.json). Android background push disabled.'
      );
      return;
    }

    if (!firebaseAdmin.apps.length) {
      firebaseAdmin.initializeApp({
        credential: firebaseAdmin.credential.cert(serviceAccount),
      });
    }

    fcmEnabled = true;
    console.log('[Push/FCM] Firebase Admin SDK initialized successfully.');
  } catch (err) {
    console.error('[Push/FCM] Failed to initialize Firebase Admin SDK:', err.message);
  }
}

function initApnsVoip() {
  try {
    apn = require('@parse/node-apn');
  } catch (err) {
    console.warn('[Push/APNs] @parse/node-apn package not installed yet. Skipping APNs init.');
    return;
  }

  try {
    const keyPath = path.resolve(__dirname, process.env.APNS_KEY_PATH || './apns-key.p8');
    const keyId = process.env.APNS_KEY_ID;
    const teamId = process.env.APNS_TEAM_ID;
    const bundleId = process.env.APNS_BUNDLE_ID || 'com.example.zymo_call';
    const isProduction = process.env.APNS_PRODUCTION === 'true';

    if (!fs.existsSync(keyPath) || !keyId || !teamId) {
      console.warn(
        '[Push/APNs] Credentials incomplete (expected ./apns-key.p8 + APNS_KEY_ID + APNS_TEAM_ID). iOS VoIP PushKit disabled.'
      );
      return;
    }

    apnProvider = new apn.Provider({
      token: {
        key: keyPath,
        keyId,
        teamId,
      },
      production: isProduction,
    });

    // Apple PushKit VoIP topic MUST be "<bundleId>.voip"
    apnsTopic = bundleId.endsWith('.voip') ? bundleId : `${bundleId}.voip`;
    console.log(`[Push/APNs] APNs VoIP provider initialized (topic=${apnsTopic}, prod=${isProduction}).`);
  } catch (err) {
    console.error('[Push/APNs] Failed to initialize APNs VoIP provider:', err.message);
  }
}

function initWebPush() {
  try {
    webpush = require('web-push');
  } catch (err) {
    console.warn('[Push/Web] web-push package not installed yet. Skipping Web Push init.');
    return;
  }

  try {
    let publicKey = process.env.VAPID_PUBLIC_KEY;
    let privateKey = process.env.VAPID_PRIVATE_KEY;
    const subject = process.env.VAPID_SUBJECT || 'mailto:admin@zymoweb.com';

    if (!publicKey || !privateKey) {
      if (fs.existsSync(VAPID_KEYS_PATH)) {
        const stored = JSON.parse(fs.readFileSync(VAPID_KEYS_PATH, 'utf8'));
        publicKey = stored.publicKey;
        privateKey = stored.privateKey;
      } else {
        const generated = webpush.generateVAPIDKeys();
        publicKey = generated.publicKey;
        privateKey = generated.privateKey;
        fs.writeFileSync(
          VAPID_KEYS_PATH,
          JSON.stringify({ publicKey, privateKey }, null, 2),
          'utf8'
        );
        console.log('[Push/Web] Generated new VAPID keypair and saved to ./vapid-keys.json');
      }
    }

    webpush.setVapidDetails(subject, publicKey, privateKey);
    vapidPublicKey = publicKey;
    webPushEnabled = true;
    console.log('[Push/Web] VAPID Web Push initialized successfully.');
  } catch (err) {
    console.error('[Push/Web] Failed to initialize VAPID Web Push:', err.message);
  }
}

/**
 * Sends a high-priority data-only FCM push to wake Android devices and trigger CallKit.
 */
async function sendAndroidFcmCallPush({
  fcmToken,
  callerId,
  roomId,
  callUuid,
  callType = 'video',
  type = 'incoming_call',
}) {
  if (!fcmToken) {
    return { sent: false, reason: 'NO_FCM_TOKEN' };
  }
  if (!fcmEnabled || !firebaseAdmin) {
    console.warn(`[Push/FCM] Skipping push to caller=${callerId} room=${roomId}: FCM not configured.`);
    return { sent: false, reason: 'FCM_NOT_CONFIGURED' };
  }

  const message = {
    token: fcmToken,
    android: {
      priority: 'high',
      ttl: 30 * 1000,
    },
    data: {
      type: String(type),
      callerId: String(callerId),
      roomId: String(roomId),
      callUuid: String(callUuid),
      callType: String(callType),
      timestamp: String(Date.now()),
    },
  };

  try {
    const messageId = await firebaseAdmin.messaging().send(message);
    console.log(`[Push/FCM] Sent ${type} push (${messageId}) for room ${roomId}`);
    return { sent: true, messageId };
  } catch (err) {
    console.error('[Push/FCM] Failed to send FCM push:', err.message);
    return { sent: false, reason: err.code || err.message };
  }
}

/**
 * Sends an Apple PushKit VoIP notification over HTTP/2 APNs to wake iOS native apps.
 */
async function sendIosVoipCallPush({
  apnsVoipToken,
  callerId,
  roomId,
  callUuid,
  callType = 'video',
  type = 'incoming_call',
}) {
  if (!apnsVoipToken) {
    return { sent: false, reason: 'NO_APNS_VOIP_TOKEN' };
  }
  if (!apnProvider || !apn || !apnsTopic) {
    console.warn(`[Push/APNs] Skipping VoIP push for room=${roomId}: APNs not configured.`);
    return { sent: false, reason: 'APNS_NOT_CONFIGURED' };
  }

  try {
    const notification = new apn.Notification();
    notification.topic = apnsTopic;
    notification.pushType = 'voip';
    notification.priority = 10;
    notification.expiry = Math.floor(Date.now() / 1000) + 30;
    notification.payload = {
      type,
      id: callUuid,
      callUuid,
      callerId: String(callerId),
      roomId: String(roomId),
      callType: String(callType),
      nameCaller: `ID ${callerId}`,
      handle: String(callerId),
      isVideo: callType !== 'audio',
    };

    const result = await apnProvider.send(notification, apnsVoipToken);
    if (result.failed && result.failed.length > 0) {
      const failure = result.failed[0];
      const reason = failure.response ? failure.response.reason : failure.error?.message || 'APNS_FAILED';
      console.error('[Push/APNs] VoIP push failed:', reason);
      return { sent: false, reason };
    }

    console.log(`[Push/APNs] Sent VoIP ${type} push for room ${roomId}`);
    return { sent: true };
  } catch (err) {
    console.error('[Push/APNs] Exception sending VoIP push:', err.message);
    return { sent: false, reason: err.message };
  }
}

/**
 * Sends a VAPID Web Push notification to wake iOS 16.4+ PWA & desktop browsers.
 */
async function sendWebPushCallNotification({
  webPushSubscription,
  callerId,
  roomId,
  callUuid,
  callType = 'video',
  type = 'incoming_call',
}) {
  if (!webPushSubscription || !webPushSubscription.endpoint) {
    return { sent: false, reason: 'NO_WEB_PUSH_SUBSCRIPTION' };
  }
  if (!webPushEnabled || !webpush) {
    console.warn(`[Push/Web] Skipping Web Push for room=${roomId}: web-push not configured.`);
    return { sent: false, reason: 'WEB_PUSH_NOT_CONFIGURED' };
  }

  const label = callType === 'audio' ? 'Voice Call' : 'Video Call';
  const payload = JSON.stringify({
    type: String(type),
    callerId: String(callerId),
    roomId: String(roomId),
    callUuid: String(callUuid),
    callType: String(callType),
    title: type === 'call_cancelled' ? 'Missed Call' : `Incoming ${label}`,
    body:
      type === 'call_cancelled'
        ? `Personal ID ${callerId} cancelled the call.`
        : `Personal ID ${callerId} is calling you. Tap to answer.`,
    url: `https://call.zymoweb.com/?room=${encodeURIComponent(roomId)}&caller=${encodeURIComponent(
      callerId
    )}&callUuid=${encodeURIComponent(callUuid)}&callType=${encodeURIComponent(callType)}&autojoin=1`,
  });

  try {
    await webpush.sendNotification(webPushSubscription, payload, {
      TTL: 30,
      urgency: 'high',
    });
    console.log(`[Push/Web] Sent Web Push (${type}) for room ${roomId}`);
    return { sent: true };
  } catch (err) {
    console.error('[Push/Web] Failed to send Web Push:', err.statusCode || err.message);
    return { sent: false, reason: String(err.statusCode || err.message) };
  }
}

/**
 * Dispatches wake-up push notifications based on the target user's registered tokens.
 */
async function sendCallWakeupPush(
  targetProfile,
  { callerId, roomId, callUuid, callType = 'video', type = 'incoming_call' }
) {
  const results = {};

  if (targetProfile.fcmToken) {
    results.fcm = await sendAndroidFcmCallPush({
      fcmToken: targetProfile.fcmToken,
      callerId,
      roomId,
      callUuid,
      callType,
      type,
    });
  }

  if (targetProfile.apnsVoipToken) {
    results.apns = await sendIosVoipCallPush({
      apnsVoipToken: targetProfile.apnsVoipToken,
      callerId,
      roomId,
      callUuid,
      callType,
      type,
    });
  }

  if (targetProfile.webPushSubscription) {
    results.webPush = await sendWebPushCallNotification({
      webPushSubscription: targetProfile.webPushSubscription,
      callerId,
      roomId,
      callUuid,
      callType,
      type,
    });
  }

  return results;
}

/**
 * Dispatches a lightweight push notification when a direct chat message arrives
 * for an offline user (FCM for Android, Web Push for iOS PWA / desktop browsers).
 */
async function sendChatMessagePush(targetProfile, { fromId, text, messageId, enc, groupId, timestampMs }) {
  const preview = String(text || '').slice(0, 120);
  const results = {};

  // Newer Android apps: data only, with the sealed message when it fits in
  // FCM's 4 KB, so the app can decrypt it and show a notification with Reply.
  if (targetProfile.fcmToken && fcmEnabled && firebaseAdmin && targetProfile.chatDataPush) {
    try {
      const data = {
        type: 'chat_message',
        fromId: String(fromId),
        messageId: String(messageId),
        timestampMs: String(timestampMs || Date.now()),
      };
      if (groupId) data.groupId = String(groupId);
      const sealed = enc ? JSON.stringify(enc) : '';
      if (sealed && sealed.length < 3300) data.enc = sealed;
      const msgId = await firebaseAdmin.messaging().send({
        token: targetProfile.fcmToken,
        android: { priority: 'high', ttl: 24 * 60 * 60 * 1000 },
        data,
      });
      results.fcm = { sent: true, messageId: msgId, data: true };
    } catch (err) {
      results.fcm = { sent: false, reason: err.code || err.message };
    }
  } else if (targetProfile.fcmToken && fcmEnabled && firebaseAdmin) {
    try {
      const msgId = await firebaseAdmin.messaging().send({
        token: targetProfile.fcmToken,
        notification: {
          title: `Message from ID ${fromId}`,
          body: preview,
        },
        android: {
          priority: 'high',
        },
        data: {
          type: 'chat_message',
          fromId: String(fromId),
          messageId: String(messageId),
          text: preview,
        },
      });
      results.fcm = { sent: true, messageId: msgId };
    } catch (err) {
      results.fcm = { sent: false, reason: err.code || err.message };
    }
  }

  if (targetProfile.webPushSubscription && webPushEnabled && webpush) {
    try {
      await webpush.sendNotification(
        targetProfile.webPushSubscription,
        JSON.stringify({
          type: 'chat_message',
          fromId: String(fromId),
          messageId: String(messageId),
          title: `Message from ID ${fromId}`,
          body: preview,
          url: `https://call.zymoweb.com/?chat=${encodeURIComponent(fromId)}`,
        }),
        { TTL: 3600, urgency: 'normal' }
      );
      results.webPush = { sent: true };
    } catch (err) {
      results.webPush = { sent: false, reason: String(err.statusCode || err.message) };
    }
  }

  return results;
}

module.exports = {
  initPushProviders,
  sendAndroidFcmCallPush,
  sendIosVoipCallPush,
  sendWebPushCallNotification,
  sendCallWakeupPush,
  sendChatMessagePush,
  getVapidPublicKey: () => vapidPublicKey,
  getPushStatus: () => ({
    fcmEnabled,
    apnsEnabled: Boolean(apnProvider),
    webPushEnabled,
  }),
};
