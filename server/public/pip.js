// Picture-in-picture for the web app during a video call.
// iPhone home-screen web apps get no "return to call" pill when you switch to
// another app, so the other person's video goes into a floating window you
// can tap to come back. Flutter shows each call video in a <video> element;
// we find the one playing the remote stream by its stream id.
window.zymoPip = (function () {
  function findVideo(streamId) {
    var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
    for (var i = 0; i < vids.length; i++) {
      var so = vids[i].srcObject;
      if (so && streamId && so.id === streamId) return vids[i];
    }
    return null;
  }

  function supported() {
    var v = document.createElement('video');
    return !!(document.pictureInPictureEnabled ||
      (v.webkitSupportsPresentationMode && typeof v.webkitSetPresentationMode === 'function'));
  }

  // Lets Safari move the video into picture-in-picture by itself when the
  // user leaves the app.
  function arm(streamId) {
    var v = findVideo(streamId);
    if (!v) return false;
    v.setAttribute('playsinline', '');
    v.setAttribute('autopictureinpicture', '');
    try { v.autoPictureInPicture = true; } catch (e) {}
    return true;
  }

  // Must be called from a tap.
  function start(streamId) {
    var v = findVideo(streamId);
    if (!v) return false;
    try {
      if (v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) {
        v.webkitSetPresentationMode('picture-in-picture');
        return true;
      }
      if (document.pictureInPictureEnabled && v.requestPictureInPicture) {
        v.requestPictureInPicture().catch(function () {});
        return true;
      }
    } catch (e) {}
    return false;
  }

  function stop() {
    try {
      if (document.pictureInPictureElement) document.exitPictureInPicture().catch(function () {});
      var vids = document.querySelectorAll('video');
      for (var i = 0; i < vids.length; i++) {
        var v = vids[i];
        if (v.webkitPresentationMode === 'picture-in-picture') v.webkitSetPresentationMode('inline');
      }
    } catch (e) {}
  }

  return { supported: supported, arm: arm, start: start, stop: stop };
})();
