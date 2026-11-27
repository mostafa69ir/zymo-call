'use strict';

const fs = require('fs');
const path = require('path');

let firebaseAdmin = null;
let fcmEnabled = false;

let apn = null;
let apnProvider = null;
let apnsTopic = null;

/**
 * Safely initializes Firebase Admin SDK (FCM) and Apple PushKit (APNs VoIP).
 * Never crashes the server if credential files or environment variables are absent.
 */
function initPushProviders() {
  initFirebaseAdmin();
  initApnsVoip();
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

/**
 * Sends a high-priority data-only FCM push to wake Android devices and trigger CallKit.
 */
async function sendAndroidFcmCallPush({ fcmToken, callerId, roomId, callUuid, type = 'incoming_call' }) {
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
    // Data-only payload ensures FirebaseMessagingService.onMessageReceived runs even when backgrounded/terminated
    data: {
      type: String(type),
      callerId: String(callerId),
      roomId: String(roomId),
      callUuid: String(callUuid),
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
 * Sends an Apple PushKit VoIP notification over HTTP/2 APNs to wake iOS devices.
 */
async function sendIosVoipCallPush({ apnsVoipToken, callerId, roomId, callUuid, type = 'incoming_call' }) {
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
      nameCaller: `ID ${callerId}`,
      handle: String(callerId),
      isVideo: true,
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
 * Dispatches wake-up push notifications based on the target user's registered tokens.
 */
async function sendCallWakeupPush(targetProfile, { callerId, roomId, callUuid, type = 'incoming_call' }) {
  const results = {};

  if (targetProfile.fcmToken) {
    results.fcm = await sendAndroidFcmCallPush({
      fcmToken: targetProfile.fcmToken,
      callerId,
      roomId,
      callUuid,
      type,
    });
  }

  if (targetProfile.apnsVoipToken) {
    results.apns = await sendIosVoipCallPush({
      apnsVoipToken: targetProfile.apnsVoipToken,
      callerId,
      roomId,
      callUuid,
      type,
    });
  }

  return results;
}

module.exports = {
  initPushProviders,
  sendAndroidFcmCallPush,
  sendIosVoipCallPush,
  sendCallWakeupPush,
  getPushStatus: () => ({ fcmEnabled, apnsEnabled: Boolean(apnProvider) }),
};
