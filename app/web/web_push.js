(function () {
  'use strict';

  function urlBase64ToUint8Array(base64String) {
    var padding = '='.repeat((4 - (base64String.length % 4)) % 4);
    var base64 = (base64String + padding).replace(/-/g, '+').replace(/_/g, '/');
    var rawData = window.atob(base64);
    var outputArray = new Uint8Array(rawData.length);
    for (var i = 0; i < rawData.length; ++i) {
      outputArray[i] = rawData.charCodeAt(i);
    }
    return outputArray;
  }

  function isSupported() {
    return (
      typeof window !== 'undefined' &&
      'serviceWorker' in navigator &&
      'PushManager' in window &&
      'Notification' in window
    );
  }

  function isIosBrowserNotInstalled() {
    if (typeof navigator === 'undefined') return false;
    var ua = navigator.userAgent || '';
    var isIos =
      /iPad|iPhone|iPod/.test(ua) ||
      (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    if (!isIos) return false;
    var isStandalone =
      window.navigator.standalone === true ||
      (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches);
    return !isStandalone;
  }

  function getPermission() {
    if (!isSupported()) return 'unsupported';
    return Notification.permission || 'default';
  }

  async function ensureServiceWorker() {
    var reg = await navigator.serviceWorker.register('/zymo_push_sw.js', { scope: '/' });
    await navigator.serviceWorker.ready;
    return reg;
  }

  async function getExistingSubscription() {
    try {
      if (!isSupported() || Notification.permission !== 'granted') return '';
      var reg = await ensureServiceWorker();
      var sub = await reg.pushManager.getSubscription();
      if (!sub) {
        // Permission is still granted but the browser dropped the
        // subscription (Safari does this after silent pushes): make a new one.
        try {
          var resp = await fetch('/api/push/vapid-public-key');
          var json = resp.ok ? await resp.json() : null;
          if (json && json.publicKey) {
            sub = await reg.pushManager.subscribe({
              userVisibleOnly: true,
              applicationServerKey: urlBase64ToUint8Array(json.publicKey),
            });
          }
        } catch (_) {}
      }
      return sub ? JSON.stringify(sub.toJSON()) : '';
    } catch (_) {
      return '';
    }
  }

  async function enableAndSubscribe() {
    try {
      if (!isSupported()) return '';

      var permission = Notification.permission;
      if (permission === 'default') {
        permission = await Notification.requestPermission();
      }
      if (permission !== 'granted') return '';

      var reg = await ensureServiceWorker();
      var existing = await reg.pushManager.getSubscription();
      if (existing) {
        return JSON.stringify(existing.toJSON());
      }

      var resp = await fetch('/api/push/vapid-public-key');
      if (!resp.ok) return '';
      var json = await resp.json();
      if (!json || !json.publicKey) return '';

      var sub = await reg.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(json.publicKey),
      });
      return JSON.stringify(sub.toJSON());
    } catch (_) {
      return '';
    }
  }

  // The app is open and in front: the number on the icon has been seen.
  // Seen notifications (messages, missed calls) are removed too, so the
  // next one starts the count from 1 again. A ringing call stays. The service
  // worker does the work (see zymo_push_sw.js); the page clears its own view.
  // Temporary: sends what happens to the badge to the admin page's log.
  function badgeLog(msg) {
    try {
      fetch('/api/client-log', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ tag: 'badge-page', msg: msg }),
        keepalive: true,
      }).catch(function () {});
    } catch (_) {}
  }

  var lastClearLog = 0;
  function clearBadge(reason) {
    try {
      if (document.visibilityState !== 'visible') return;
      var why = typeof reason === 'string' ? reason : (reason && reason.type) || 'call';
      var now = Date.now();
      var log = now - lastClearLog > 2000;
      if (log) lastClearLog = now;
      // setAppBadge(0) clears; clearAppBadge() alone does not work on every iPhone.
      if (navigator.setAppBadge) {
        navigator.setAppBadge(0).then(function () {
          if (log) badgeLog(why + ': page setAppBadge(0) ok');
        }).catch(function (e) {
          if (log) badgeLog(why + ': page setAppBadge(0) failed ' + e);
          if (navigator.clearAppBadge) navigator.clearAppBadge().catch(function () {});
        });
      } else if (navigator.clearAppBadge) {
        navigator.clearAppBadge().catch(function () {});
        if (log) badgeLog(why + ': page has clearAppBadge only');
      } else if (log) {
        badgeLog(why + ': page has no badge API');
      }
      if ('serviceWorker' in navigator) {
        navigator.serviceWorker.ready
          .then(function (reg) {
            var sw = reg.active || navigator.serviceWorker.controller;
            if (sw) sw.postMessage({ type: 'zymo-clear-badge' });
            if (log) badgeLog(why + ': message to worker ' + (sw ? 'sent (' + (sw.scriptURL || '') + ')' : 'NO worker'));
          })
          .catch(function (e) {
            if (log) badgeLog(why + ': worker not ready ' + e);
          });
      }
    } catch (e) {
      badgeLog('clearBadge error ' + e);
    }
  }
  clearBadge('load');
  document.addEventListener('visibilitychange', clearBadge);
  window.addEventListener('focus', clearBadge);
  window.addEventListener('pageshow', clearBadge);

  window.zymoWebPush = {
    clearBadge: clearBadge,
    isSupported: isSupported,
    isIosBrowserNotInstalled: isIosBrowserNotInstalled,
    getPermission: getPermission,
    getExistingSubscription: getExistingSubscription,
    enableAndSubscribe: enableAndSubscribe,
  };
})();
