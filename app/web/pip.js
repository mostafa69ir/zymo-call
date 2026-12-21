// Picture-in-picture for the web app during a video call.
// iPhone home-screen web apps get no "return to call" pill when you switch to
// another app, so the other person's video goes into a floating window you
// can tap to come back. Flutter shows each call video in a <video> element;
// we find the one playing the remote stream by its stream id.
window.zymoPip = (function () {
  // `ids`: the remote stream id and its video track ids. Flutter's web
  // renderer may put the video in a <video> element with a new stream of its
  // own, so we match by track id too, and if nothing matches we take the
  // largest playing video on the screen (the other person's, full screen).
  // Every <video>, also inside shadow roots (Flutter can keep platform views there).
  function allVideos() {
    var out = [];
    function walk(root) {
      var vids = root.querySelectorAll('video');
      for (var i = 0; i < vids.length; i++) out.push(vids[i]);
      var all = root.querySelectorAll('*');
      for (var j = 0; j < all.length; j++) if (all[j].shadowRoot) walk(all[j].shadowRoot);
    }
    walk(document);
    return out;
  }

  function findVideo(ids) {
    ids = ids || [];
    var vids = allVideos();
    for (var i = 0; i < vids.length; i++) {
      var so = vids[i].srcObject;
      if (!so) continue;
      if (ids.indexOf(so.id) >= 0) return vids[i];
      var tracks = so.getVideoTracks ? so.getVideoTracks() : [];
      for (var j = 0; j < tracks.length; j++) {
        if (ids.indexOf(tracks[j].id) >= 0) return vids[i];
      }
    }
    var best = null, bestArea = 0;
    for (var k = 0; k < vids.length; k++) {
      var v = vids[k];
      if (!v.srcObject || v.readyState < 2) continue;
      var r = v.getBoundingClientRect();
      var area = r.width * r.height;
      if (area > bestArea) { best = v; bestArea = area; }
    }
    return best;
  }

  function supported() {
    var v = document.createElement('video');
    return !!(document.pictureInPictureEnabled ||
      (v.webkitSupportsPresentationMode && typeof v.webkitSetPresentationMode === 'function'));
  }

  // Lets Safari move the video into picture-in-picture by itself when the
  // user leaves the app.
  function arm(ids) {
    var v = findVideo(ids);
    if (!v) return false;
    v.setAttribute('playsinline', '');
    v.setAttribute('autopictureinpicture', '');
    try { v.autoPictureInPicture = true; } catch (e) {}
    return true;
  }

  // Must be called from a tap.
  function start(ids) {
    var v = findVideo(ids);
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
      var vids = allVideos();
      for (var i = 0; i < vids.length; i++) {
        var v = vids[i];
        if (v.webkitPresentationMode === 'picture-in-picture') v.webkitSetPresentationMode('inline');
      }
    } catch (e) {}
  }

  return { supported: supported, arm: arm, start: start, stop: stop };
})();
