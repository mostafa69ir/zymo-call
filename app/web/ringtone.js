(function () {
  'use strict';

  var audioCtx = null;
  var loopTimer = null;
  var activeNodes = [];
  var isPlaying = false;

  function ensureContext() {
    var AudioContextClass = window.AudioContext || window.webkitAudioContext;
    if (!AudioContextClass) return null;
    if (!audioCtx) {
      audioCtx = new AudioContextClass();
    }
    // Always ask to resume: a suspend() from stop() may still be pending.
    if (audioCtx.state !== 'closed') {
      audioCtx.resume().catch(function () {});
    }
    return audioCtx;
  }

  // Unlock Web Audio on the first user gesture so incoming calls can ring on Chrome/Chromebook
  function unlockAudio() {
    var ctx = ensureContext();
    if (!ctx) return;
    if (ctx.state === 'running') {
      window.removeEventListener('pointerdown', unlockAudio);
      window.removeEventListener('keydown', unlockAudio);
      window.removeEventListener('touchstart', unlockAudio);
    }
  }

  window.addEventListener('pointerdown', unlockAudio, { passive: true });
  window.addEventListener('keydown', unlockAudio, { passive: true });
  window.addEventListener('touchstart', unlockAudio, { passive: true });

  function clearActiveNodes() {
    for (var i = 0; i < activeNodes.length; i++) {
      try {
        activeNodes[i].stop();
      } catch (_) {}
      try {
        activeNodes[i].disconnect();
      } catch (_) {}
    }
    activeNodes = [];
  }

  function playToneBurst(freqs, startOffset, duration, volume, type) {
    var ctx = ensureContext();
    if (!ctx) return;

    var now = ctx.currentTime + startOffset;
    var gain = ctx.createGain();
    gain.gain.setValueAtTime(0.0001, now);
    gain.gain.exponentialRampToValueAtTime(volume, now + 0.02);
    gain.gain.setValueAtTime(volume, now + Math.max(0.03, duration - 0.04));
    gain.gain.exponentialRampToValueAtTime(0.0001, now + duration);
    gain.connect(ctx.destination);

    for (var i = 0; i < freqs.length; i++) {
      var osc = ctx.createOscillator();
      osc.type = type || 'sine';
      osc.frequency.setValueAtTime(freqs[i], now);
      osc.connect(gain);
      osc.start(now);
      osc.stop(now + duration + 0.02);
      activeNodes.push(osc);
    }
  }

  function halt() {
    isPlaying = false;
    if (loopTimer !== null) {
      clearInterval(loopTimer);
      loopTimer = null;
    }
    clearActiveNodes();
  }

  function stop() {
    isPlaying = false;
    if (loopTimer !== null) {
      clearInterval(loopTimer);
      loopTimer = null;
    }
    clearActiveNodes();
    // Let go of the speaker between rings. On iPhone a sound context that
    // stays open while the call opens the microphone can leave the
    // microphone silent; it is started again by the next ring.
    if (audioCtx && audioCtx.state === 'running') {
      audioCtx.suspend().catch(function () {});
    }
  }

  // Standard outgoing ringback tone (440Hz + 480Hz, 1.4s on / 2.2s off)
  function startOutgoing() {
    halt();
    isPlaying = true;
    var playPattern = function () {
      if (!isPlaying) return;
      playToneBurst([440, 480], 0, 1.4, 0.12, 'sine');
    };
    playPattern();
    loopTimer = setInterval(playPattern, 3600);
  }

  // Modern melodic incoming call ringtone (double chime burst every 2.2s)
  function startIncoming() {
    halt();
    isPlaying = true;
    var playPattern = function () {
      if (!isPlaying) return;
      playToneBurst([587.33, 880], 0.0, 0.22, 0.18, 'triangle');
      playToneBurst([783.99, 1174.66], 0.24, 0.28, 0.18, 'triangle');
      playToneBurst([587.33, 880], 0.65, 0.22, 0.18, 'triangle');
      playToneBurst([783.99, 1174.66], 0.89, 0.32, 0.18, 'triangle');
    };
    playPattern();
    loopTimer = setInterval(playPattern, 2300);
  }

  var wakeLockSentinel = null;

  function setKeepScreenOn(enabled) {
    try {
      if (enabled) {
        if ('wakeLock' in navigator && !wakeLockSentinel) {
          navigator.wakeLock
            .request('screen')
            .then(function (sentinel) {
              wakeLockSentinel = sentinel;
              sentinel.addEventListener('release', function () {
                wakeLockSentinel = null;
              });
            })
            .catch(function () {});
        }
      } else if (wakeLockSentinel) {
        wakeLockSentinel.release().catch(function () {});
        wakeLockSentinel = null;
      }
    } catch (_) {}
  }

  window.zymoRingtone = {
    startOutgoing: startOutgoing,
    startIncoming: startIncoming,
    stop: stop,
    setKeepScreenOn: setKeepScreenOn,
  };
})();
