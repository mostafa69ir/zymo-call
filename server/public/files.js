'use strict';

// Saves decrypted chat attachments from memory (used by
// lib/services/file_saver_service_web.dart). Files are decrypted on the
// device, so there is no plain download URL to open.
window.zymoFiles = {
  download: function (bytes, fileName, mimeType) {
    const blob = new Blob([bytes], { type: mimeType || 'application/octet-stream' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = fileName || 'file';
    link.rel = 'noopener';
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(function () {
      URL.revokeObjectURL(url);
    }, 60000);
  },
};
