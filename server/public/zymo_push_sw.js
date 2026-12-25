'use strict';

self.addEventListener('install', function () {
  self.skipWaiting();
});

self.addEventListener('activate', function (event) {
  event.waitUntil(self.clients.claim());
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
      })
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
