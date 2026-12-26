'use strict';

self.addEventListener('install', function () {
  self.skipWaiting();
});

self.addEventListener('activate', function (event) {
  event.waitUntil(self.clients.claim());
});

// Number on the app icon (iPhone home-screen app, iOS 16.4+, and desktop
// browsers that support it): missed calls and messages still in the
// notification list. A call that is ringing right now does not count.
function updateBadge() {
  if (!self.navigator || typeof self.navigator.setAppBadge !== 'function') {
    return Promise.resolve();
  }
  return self.registration
    .getNotifications()
    .then(function (list) {
      var n = 0;
      for (var i = 0; i < list.length; i++) {
        var tag = list[i].tag || '';
        if (tag.indexOf('zymo-call-') === 0) continue;
        n++;
      }
      return n > 0 ? self.navigator.setAppBadge(n) : self.navigator.clearAppBadge();
    })
    .catch(function () {});
}

// The open app says it is in front: the messages and missed calls have been
// seen. Done here, not in the page: on iPhone only the service worker can
// reliably see and close its notifications.
self.addEventListener('message', function (event) {
  var d = event.data || {};
  if (d.type !== 'zymo-clear-badge') return;
  event.waitUntil(
    self.registration
      .getNotifications()
      .then(function (list) {
        for (var i = 0; i < list.length; i++) {
          if ((list[i].tag || '').indexOf('zymo-call-') !== 0) list[i].close();
        }
      })
      .catch(function () {})
      .then(function () {
        if (self.navigator && typeof self.navigator.clearAppBadge === 'function') {
          return self.navigator.clearAppBadge();
        }
      })
      .catch(function () {})
  );
});

self.addEventListener('notificationclose', function (event) {
  event.waitUntil(updateBadge());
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
        .then(updateBadge)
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
      }).then(updateBadge)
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
    }).then(updateBadge)
  );
});

self.addEventListener('notificationclick', function (event) {
  updateBadge();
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
