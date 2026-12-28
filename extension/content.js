// Observe the playing element. Keep page URLs and YouTube IDs in this frame.
(() => {
  const api = globalThis.browser || chrome;
  if (api.extension?.inIncognitoContext) return;
  let active, timer, mediaID, identity, reported, source, art = {}, icon = {};
  const youtube = /(^|\.)(youtube\.com|youtube-nocookie\.com|youtu\.be)$/i.test(location.hostname);
  function videoID() {
    if (!youtube || !location.href) return '';
    const url = new URL(location.href);
    const id = url.searchParams.get('v') || url.pathname.match(/^\/(?:shorts\/|live\/|embed\/)?([\w-]{11})(?:\/|$)/)?.[1];
    return /^[\w-]{11}$/.test(id || '') ? id : '';
  }
  function encode(image, small) {
    const w = image.naturalWidth, h = image.naturalHeight;
    if (!(w && h)) return '';
    const canvas = document.createElement('canvas');
    // Prefer a sharper square for expanded art without raising the native
    // packet limit. Encode only once for a given cover, never on each tick.
    for (const size of small ? [40] : [512, 320, 192]) {
      if (!small && size > 192 && Math.min(w,h) < size) continue;
      canvas.width = canvas.height = size;
      const scale = size / (small ? Math.max(w,h) : Math.min(w,h));
      try {
        canvas.getContext('2d').drawImage(image, (size-w*scale)/2, (size-h*scale)/2, w*scale, h*scale);
        const bytes = canvas.toDataURL(small ? 'image/png' : 'image/jpeg', .78).split(',')[1] || '';
        if (bytes && bytes.length <= (small ? 9600 : 46000)) return bytes;
      } catch { return ''; } // A canvas protected by the browser stays private.
    }
    return '';
  }

  function picture(slot, src, backup) {
    if (!src) return slot.bytes || '';
    if (slot.src !== src) {
      slot.src = src;
      slot.request = null;
      slot.attempts = 0;
      slot.ready = false;
    }
    if (slot.ready) return slot.bytes;
    // An earlier miss can become a hit once the page image finishes loading.
    const loaded = Array.from(document.images || []).find(i => i.currentSrc === src && i.naturalWidth);
    const bytes = loaded && encode(loaded, slot === icon);
    if (bytes) {
      slot.ready = true;
      slot.request = null;
      return slot.bytes = bytes;
    }
    // Never relay a page-supplied URL to the Mac. Only request this site's
    // icon or images, or YouTube's own video thumbnail on a YouTube page.
    if (!slot.request && slot.attempts < 2 && typeof Image !== 'undefined') {
      let u;
      try { u = new URL(slot.attempts && backup ? backup : src, location.href); } catch {}
      const permitted = u && !u.username && !u.password && (
        (u.origin === location.origin && /^https?:$/.test(u.protocol)) ||
        (youtube && u.origin === 'https://i.ytimg.com') ||
        (slot === icon && /^data:image\/(png|webp|jpeg|x-icon);base64,/i.test(src) && src.length <= 32768));
      if (!permitted && backup && !slot.attempts) {
        slot.attempts++;
        return picture(slot, src, backup);
      }
      if (permitted) {
        const image = slot.request = new Image();
        slot.attempts++;
        image.crossOrigin = 'anonymous';
        image.referrerPolicy = 'no-referrer';
        const relevant = () => slot.request === image && (slot === art || slot === icon) && active;
        const failed = () => {
          if (!relevant()) return;
          slot.request = null;
          if (backup && slot.attempts === 1) picture(slot, src, backup);
        };
        image.onerror = failed;
        image.onload = () => {
          if (!relevant()) return;
          const bytes = encode(image, slot === icon);
          if (!bytes) return failed();
          slot.request = null;
          slot.bytes = bytes;
          slot.ready = true;
          report();
        };
        image.src = u.href;
      }
    }
    return slot.bytes || '';
  }
  // Pull one image only after a request from the detached player. Never
  // capture a page, a camera/screen stream, a protected video or audio.
  let previewCanvas;
  function preview(media) {
    if (media !== reported || media.currentSrc !== source || !media?.isConnected || media.tagName !== 'VIDEO' || media.readyState < 2 ||
        media.srcObject || media.mediaKeys || !media.videoWidth || !media.videoHeight ||
        (youtube && videoID() && videoID() !== identity)) return '';
    const scale = Math.min(1, 704 / media.videoWidth, 440 / media.videoHeight);
    const canvas = previewCanvas ||= document.createElement('canvas');
    const w = Math.round(media.videoWidth * scale), h = Math.round(media.videoHeight * scale);
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    try {
      const ctx = canvas.getContext('2d',{alpha:false});
      ctx.drawImage(media, 0, 0, w, h);
      for (const quality of [.76,.48,.38]) {
        if (quality === .38) {
          // If a detailed scene exceeds the host packet budget, downsample.
          canvas.width = Math.max(1, w >> 1);
          canvas.height = Math.max(1, h >> 1);
          ctx.drawImage(media, 0, 0, canvas.width, canvas.height);
        }
        const bytes = canvas.toDataURL('image/jpeg',quality).split(',')[1];
        if (bytes && bytes.length <= 62000) return bytes;
      }
    } catch { previewCanvas = null; } // Respect canvas isolation.
    return '';
  }
  function report(end = false) {
    const m = active;
    if (!m) return;
    clearTimeout(timer);
    if (end || !m.isConnected) {
      const item = {end:true};
      active = identity = reported = source = previewCanvas = null;
      art = {};
      try { api.runtime.sendMessage({type:'media',item})?.catch?.(() => {}); } catch {}
      return;
    }
    const metadata = navigator.mediaSession?.metadata;
    const title = metadata?.title || document.querySelector('meta[property="og:title"]')?.content ||
      document.title.replace(/^\(\d+\)\s+/, '').replace(/\s+[-–]\s+YouTube$/, '');
    const artist = (metadata?.artist || document.querySelector('ytd-channel-name a')?.textContent || '').trim().slice(0,160);
    const id = videoID();
    const key = id || JSON.stringify([title, artist]);
    if (identity !== key || m !== reported || (!id && source !== m.currentSrc)) {
      previewCanvas = null;
      identity = key;
      mediaID = globalThis.crypto?.randomUUID?.() || String(Date.now());
      art = {};
    }
    reported = m;
    source = m.currentSrc;
    // YouTube may leave the previous MediaSession artwork in the document
    // while updating the player in place. Bind the poster to the current ID.
    const base = id && 'https://i.ytimg.com/vi/' + id + '/';
    const poster = id ? base + (location.hostname === 'music.youtube.com' ? 'maxresdefault.jpg' : 'mqdefault.jpg') :
      metadata?.artwork?.at(-1)?.src || m.poster || document.querySelector('meta[property="og:image"]')?.content;
    const favicon = document.querySelector('link[rel~="icon" i]')?.href || '/favicon.ico';
    const item = {
      title: title.slice(0, 300), artist, mediaID,
      playing: !m.paused && !m.ended && !m.muted && m.volume > 0,
      duration: Number.isFinite(m.duration) ? m.duration : 0, elapsed: m.currentTime,
      site: location.hostname,
      element: m.tagName === 'VIDEO' && m.videoWidth && m.videoHeight ? 'video' :
               m.tagName === 'AUDIO' ? 'audio' : '',
      artworkData: picture(art, poster, base && base + 'hqdefault.jpg'),
      faviconData: picture(icon, favicon, '/favicon.ico')
    };
    try { api.runtime.sendMessage({type: 'media', item})?.catch?.(() => {}); } catch {}
    if (item.playing) timer = setTimeout(report, 4500);
  }

  function updated(event) {
    const m = event.target;
    if (!(m instanceof HTMLMediaElement)) return;
    if (m !== active && (m.paused || m.muted || !m.volume)) return;
    active = m;
    if (event.type === 'pause' && m.ended) return;
    report(event.type === 'ended' || event.type === 'emptied');
  }
  for (const name of ['playing','pause','ended','seeked','emptied','volumechange','loadedmetadata','loadeddata','resize'])
    document.addEventListener(name, updated, true);
  if (youtube) {
    for (const name of ['yt-navigate-finish', 'yt-page-data-updated', 'popstate'])
      window.addEventListener(name, () => { if (active) report(); });
  }
  window.addEventListener('pagehide', () => report(true));
  for (const m of document.querySelectorAll('audio,video')) updated({target: m});
  api.runtime.onMessage.addListener(message => {
    if (!active) return;
    if (message.type === 'preview' && message.mediaID === mediaID && Number.isSafeInteger(message.preview)) {
      const item = {mediaID, preview:message.preview, jpeg:preview(active)};
      try { api.runtime.sendMessage({type:'preview',item})?.catch?.(() => {}); } catch {}
      return;
    }
    if (message.type !== 'control') return;
    const command = message.command;
    if (command === '2') {
      if (active.paused) active.play().catch(() => {}); else active.pause();
    } else if (command === '4' || command === '5') {
      const next = command === '4';
      const selector = next ? '.ytp-next-button, .next-button, [data-testid="control-button-skip-forward"]'
        : '.ytp-prev-button, .previous-button, [data-testid="control-button-skip-back"]';
      const supported = /(^|\.)(youtube\.com|spotify\.com)$/.test(location.hostname);
      const button = supported && document.querySelector(selector);
      if (button) button.click();
      else if (Number.isFinite(active.duration)) active.currentTime = Math.max(0, Math.min(active.duration, active.currentTime + (next ? 15 : -15)));
    } else if (command.startsWith('seek:') && Number.isFinite(Number(command.slice(5)))) {
      active.currentTime = Number(command.slice(5));
    }
  });
})();
