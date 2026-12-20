'use strict';

// Helps the web app / installed PWA (especially on iOS) pick up a new deploy.
// Used from Dart via lib/services/update_service_web.dart.
window.zymoUpdate = {
  // Opened to join a call (e.g. from a call notification): never auto-reload.
  hasDeepLink: function () {
    try {
      return new URLSearchParams(window.location.search).has('room');
    } catch (e) {
      return false;
    }
  },

  // Re-download the app entry files, bypassing the browser cache, then reload.
  reloadToLatest: async function () {
    const files = [
      '/',
      '/index.html',
      '/flutter_bootstrap.js',
      '/main.dart.js',
      '/version.json',
      '/manifest.json',
    ];
    try {
      await Promise.all(
        files.map(function (file) {
          return fetch(file, { cache: 'reload' }).catch(function () {
            return null;
          });
        })
      );
    } catch (e) {}

    // Remove Flutter's own service worker if one is still around. The push
    // notification worker (zymo_push_sw.js) is kept so call alerts keep working.
    try {
      if (navigator.serviceWorker && navigator.serviceWorker.getRegistrations) {
        const registrations = await navigator.serviceWorker.getRegistrations();
        for (const registration of registrations) {
          const worker =
            registration.active || registration.waiting || registration.installing;
          const url = (worker && worker.scriptURL) || '';
          if (url.indexOf('flutter_service_worker') !== -1) {
            await registration.unregister();
          }
        }
      }
    } catch (e) {}

    window.location.reload();
  },
};
