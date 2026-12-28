// One stream per frame. Heartbeats from an older tab cannot steal the
// transport controls. Use the most recently started, still-playing frame.
const api = globalThis.browser || chrome;
const players = new Map();
let pipe, current, pending, selected, lastCount = 0, counter = 0;
function connect() {
  const port = api.runtime.connectNative('dev.blotch.app');
  port.onDisconnect.addListener(() => {
    void api.runtime.lastError;
    if (pipe === port) pipe = pending = undefined;
  });
  port.onMessage.addListener(({command,preview,mediaID,selectIndex}) => {
    if (pipe !== port) return;
    if (Number.isInteger(selectIndex)) {
      const item = [...players.values()][selectIndex];
      if (item) { selected = item.key; publish(item.key,true); }
      return;
    }
    if (!current) return;
    if (command === 'reveal') {
      // Focusing the tab is an explicit click on Show source.
      api.tabs.update?.(current.tab, {active:true})?.then?.(tab=>{
        if (tab && !tab.incognito) return api.windows?.update?.(tab.windowId,{focused:true});
      }).catch?.(()=>{});
      return;
    }
    if (Number.isSafeInteger(preview) && current.media.element === 'video' && current.media.mediaID === mediaID) {
      pending = preview;
      api.tabs.sendMessage(current.tab, {type:'preview',mediaID,preview}, {frameId:current.frame})?.catch?.(()=>{});
      return;
    }
    if (!command) return;
    api.tabs.sendMessage(current.tab, {type: 'control', command}, {frameId: current.frame})?.catch?.(() => {});
  });
  pipe = port;
}
function publish(key,requested=false) {
  let chosen;
  for (const item of players.values()) {
    if (!chosen || (item.media.playing && !chosen.media.playing) ||
        (item.media.playing === chosen.media.playing && item.start > chosen.start)) {
      chosen = item;
    }
  }
  if (selected && players.has(selected)) chosen = players.get(selected);
  if (chosen && chosen === current && key !== chosen.key && pipe && lastCount === players.size) return;
  lastCount = players.size;
  if (current?.key !== chosen?.key || current?.media.mediaID !== chosen?.media.mediaID) pending = undefined;
  current = chosen;
  try {
    if (!pipe) connect();
    pipe.postMessage(current ? {...current.media, selectedByUser:requested, sourceCount:players.size,
      sourceIndex:[...players.keys()].indexOf(current.key)} : {end:true});
  } catch { pipe = undefined; }
}
api.runtime.onMessage.addListener((message, sender) => {
  if (!sender.tab || sender.tab.incognito || !message.item) return;
  const {item} = message;
  const tab = sender.tab.id, frame = sender.frameId ?? 0, key = tab + '/' + frame;
  if (message.type === 'preview') {
    if (key !== current?.key || !Number.isSafeInteger(pending) || item.preview !== pending ||
        item.mediaID !== current.media.mediaID || typeof item.jpeg !== 'string' || item.jpeg.length > 62000) return;
    pending = undefined;
    try { pipe?.postMessage({preview:item.preview, mediaID:item.mediaID, jpeg:item.jpeg}); } catch { pipe = undefined; }
    return;
  }
  if (message.type !== 'media') return;
  const old = players.get(key);
  const running = !!item.playing;
  if (sender.tab.mutedInfo?.muted) item.playing = false;
  if (!item.playing && !old) return;
  if (item.end) {
    players.delete(key);
    if (selected === key) selected = undefined;
  }
  else {
    const started = item.playing && (!old?.media.playing || (!item.mediaID && old.media.title !== item.title) ||
      old.media.mediaID !== item.mediaID);
    if (started || (selected === key && old?.media.playing && !item.playing)) selected = undefined;
    players.set(key, {key, tab, frame, running, media:item, start:started ? ++counter : old.start});
  }
  publish(key);
});
api.tabs.onUpdated?.addListener((tab, change) => {
  if (!change.mutedInfo) return;
  for (const item of players.values()) {
    if (item.tab !== tab) continue;
    const playing = item.running && !change.mutedInfo.muted;
    if (playing === item.media.playing) continue;
    item.media.playing = playing;
    if (playing) item.start = ++counter;
    selected = undefined;
    publish(item.key);
  }
});
api.tabs.onRemoved.addListener(id => {
  let removed = false;
  for (const [key, v] of players) if (v.tab === id) {
    players.delete(key);
    if (selected === key) selected = undefined;
    removed = true;
  }
  if (removed) publish();
});
