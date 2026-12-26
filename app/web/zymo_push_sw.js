'use strict';

self.addEventListener('install', function () {
  self.skipWaiting();
});

self.addEventListener('activate', function (event) {
  event.waitUntil(self.clients.claim());
});

// Number on the app icon (iPhone home-screen app, iOS 16.4+, and installed
// desktop apps): messages and missed calls since the app was last opened.
// Kept as our own counter, not by counting notifications: on iPhone the
// delivered notifications cannot always be read back or closed from here.
var BADGE_CACHE = 'zymo-badge-v1';
var BADGE_KEY = '/__zymo_badge_count';

function readBadgeCount() {
  return caches
    .open(BADGE_CACHE)
    .then(function (cache) {
      return cache.match(BADGE_KEY);
    })
    .then(function (res) {
      return res ? res.text() : '0';
    })
    .then(function (t) {
      var n = parseInt(t, 10);
      return isNaN(n) ? 0 : n;
    })
    .catch(function () {
      return 0;
    });
}

function writeBadgeCount(n) {
  return caches
    .open(BADGE_CACHE)
    .then(function (cache) {
      return cache.put(BADGE_KEY, new Response(String(n)));
    })
    .catch(function () {});
}

// Temporary: badge diagnostics to the admin page's log.
function swLog(msg) {
  try {
    return fetch('/api/client-log', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ tag: 'badge-sw', msg: msg }),
    }).catch(function () {});
  } catch (_) {
    return Promise.resolve();
  }
}

function showBadge(n) {
  var nav = self.navigator;
  if (!nav || typeof nav.setAppBadge !== 'function') return Promise.resolve();
  // setAppBadge(0) clears it; clearAppBadge() does not work everywhere.
  return nav
    .setAppBadge(n > 0 ? n : 0)
    .then(function () {
      return swLog('setAppBadge(' + n + ') ok');
    })
    .catch(function (e) {
      swLog('setAppBadge(' + n + ') failed ' + e);
      if (n <= 0 && typeof nav.clearAppBadge === 'function') return nav.clearAppBadge();
    });
}

function addToBadge() {
  return readBadgeCount().then(function (n) {
    n = n + 1;
    return writeBadgeCount(n).then(function () {
      return showBadge(n);
    });
  });
}

function clearBadge() {
  return writeBadgeCount(0).then(function () {
    return showBadge(0);
  });
}

// The open app says it is in front: everything has been seen.
self.addEventListener('message', function (event) {
  var d = event.data || {};
  if (d.type !== 'zymo-clear-badge') return;
  swLog('clear message received');
  event.waitUntil(
    clearBadge().then(function () {
      return self.registration
        .getNotifications()
        .then(function (list) {
          for (var i = 0; i < list.length; i++) {
            if ((list[i].tag || '').indexOf('zymo-call-') !== 0) list[i].close();
          }
        })
        .catch(function () {});
    })
  );
});

self.addEventListener('push', function (event) {
  var data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (_) {
    data = { title: 'Incoming Video Call', body: 'Tap to answer your call.' };
  }

  var type = data.type || 'incoming_call';
  var roomId = data.roomId || '';
  var callerId = data.callerId || 'Unknown';
  var callUuid = data.callUuid || '';
  var title = data.title || 'Incoming Video Call';
  var body = data.body || ('Personal ID ' + callerId + ' is calling you. Tap to answer.');
  var url =
    data.url ||
    ('https://call.zymoweb.com/?room=' +
      encodeURIComponent(roomId) +
      '&caller=' +
      encodeURIComponent(callerId) +
      '&callUuid=' +
      encodeURIComponent(callUuid) +
      '&autojoin=1');

  var tag = roomId ? 'zymo-call-' + roomId : 'zymo-call';

  if (type === 'chat_message') {
    // One notification per message (not replacing each other), so the number
    // on the icon counts them; not the ringing-call style.
    var fromId = data.fromId || '';
    event.waitUntil(
      self.registration
        .showNotification(data.title || ('Message from ID ' + fromId), {
          body: data.body || 'New message',
          tag: 'zymo-msg-' + (data.messageId || Date.now()),
          data: { url: data.url || 'https://call.zymoweb.com/' },
        })
        .then(addToBadge)
    );
    return;
  }

  if (type === 'call_cancelled') {
    // Every push must show a notification: Safari on iPhone turns push off for
    // a web app after a few pushes that show nothing. So the ringing
    // notification is replaced by a "Missed call" one instead of only closed.
    event.waitUntil(
      self.registration.getNotifications({ tag: tag }).then(function (list) {
        for (var i = 0; i < list.length; i++) {
          list[i].close();
        }
        return self.registration.showNotification(data.title || 'Missed Call', {
          body: data.body || ('Missed call from Personal ID ' + callerId + '.'),
          tag: 'zymo-missed-' + (roomId || callUuid || 'call'),
          silent: true,
          data: { url: 'https://call.zymoweb.com/' },
        });
      }).then(addToBadge)
    );
    return;
  }

  event.waitUntil(
    self.registration.showNotification(title, {
      body: body,
      tag: tag,
      renotify: true,
      silent: false,
      requireInteraction: true,
      vibrate: [300, 150, 300, 150, 300],
      data: {
        url: url,
        roomId: roomId,
        callerId: callerId,
        callUuid: callUuid,
      },
    })
  );
});

self.addEventListener('notificationclick', function (event) {
  event.notification.close();
  var targetUrl =
    (event.notification && event.notification.data && event.notification.data.url) ||
    'https://call.zymoweb.com/';

  event.waitUntil(
    self.clients
      .matchAll({ type: 'window', includeUncontrolled: true })
      .then(function (clientList) {
        for (var i = 0; i < clientList.length; i++) {
          var client = clientList[i];
          if ('focus' in client) {
            if ('navigate' in client) {
              return client.navigate(targetUrl).then(function (c) {
                return c ? c.focus() : null;
              });
            }
            return client.focus();
          }
        }
        if (self.clients.openWindow) {
          return self.clients.openWindow(targetUrl);
        }
        return null;
      })
  );
});
