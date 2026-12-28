// Native transport for the first-party Music document. Only the top frame
// receives this script, in WebKit's isolated client world. Leave playback
// permissions, consent and the page's own visibility handling alone.
(() => {
  'use strict';
  if (location.origin !== 'https://music.youtube.com') return;
  const report = body => window.webkit.messageHandlers.blotch.postMessage(body);
  let current, previous, last = -Infinity, playing = false, ad = false;
  // Some ads are part of the playback response. Only use YouTube's own
  // enabled Skip control. Never seek through ads or advance the queue.
  let filterAds = false, lastSkip = -Infinity;
  globalThis.setMusicFilter = enabled => { filterAds = enabled === true; };
  function skipIfAvailable(advert, stamp) {
    if (!filterAds || !advert || stamp - lastSkip < 1500) return;
    const button = advert.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button');
    if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true' ||
        !button.getClientRects().length || getComputedStyle(button).visibility !== 'visible') return;
    lastSkip = stamp;
    button.click();
  }
  const media = () => current?.isConnected ? current : document.querySelector('video, audio');
  // Forward the initial Play once the selected media is ready. A later
  // pause, including one requested by the site, is never auto-resumed.
  let requested = true;
  document.addEventListener('canplay', e => {
    if (!requested || e.target !== media()) return;
    requested = false;
    if (e.target.paused && !e.target.ended)
      report({kind:'canStart'});
  }, true);
  function sample(event) {
    const m = event.target;
    if (!(m instanceof HTMLMediaElement)) return;
    if (event.type === 'playing' && current !== m) {
      previous = undefined;
      current = m;
    }
    if (m !== media()) return;
    const stamp = performance.now();
    // Blotch advances the normal-speed clock locally between corrections.
    // Keep the short cadence during ads, stalls and nonstandard rates.
    const interval = playing && !ad && (m.playbackRate ?? 1) === 1 ? 4000 : 1500;
    if (event.type === 'timeupdate' && stamp - last < interval) return;
    const advert = document.querySelector('.ad-showing, .ad-interrupting');
    const advertising = !!advert;
    if (!m.ended) skipIfAvailable(advert, stamp);
    // The ad class can disappear between the final timeupdate and ended.
    if (m.ended && (ad || advertising)) return;
    ad = advertising;
    if (event.type === 'playing') playing = true;
    if (m.paused || m.ended || event.type === 'waiting' || event.type === 'emptied') playing = false;
    if (event.type === 'error') {
      previous = undefined;
      report({kind:'error'});
      return;
    }
    const state = m.ended ? 0 : playing ? 1 : 2;
    const elapsed = Math.max(0, m.currentTime || 0);
    const duration = Number.isFinite(m.duration) ? m.duration : 0;
    last = stamp;
    if (previous?.state === state && previous.ad === ad && previous.elapsed === elapsed &&
        previous.duration === duration && event.type !== 'seeked') return;
    previous = {kind:'sample', state, ad, elapsed, duration};
    report(previous);
  }
  for (const type of ['playing','pause','waiting','emptied','seeked','timeupdate','ratechange','durationchange','ended','error'])
    document.addEventListener(type, sample, true);
  globalThis.control = (action, seconds) => {
    const m = media();
    if (!m) return report({kind:'blocked'});
    if (action === 'play') m.play().catch(err => report({kind:'blocked',reason:err.name}));
    if (action === 'pause') { requested = false; m.pause(); }
    if (action === 'seek' && !ad && Number.isFinite(m.duration)) m.currentTime = Math.min(m.duration, seconds);
  };
})();
