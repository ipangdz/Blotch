// Play three videos through one media element. No real browser or account.
const fs = require('node:fs'), vm = require('node:vm'), assert = require('node:assert/strict');
const code = fs.readFileSync('extension/content.js','utf8');
function fixture(site, videoId) {
  const events = {}, reports = [], requests = [], images = [];
  const here = new URL('https://' + site + (videoId ? '/watch?v=' + videoId : '/player'));
  if (site==='music.youtube.com') here.hash='blotch=22222222-2222-2222-2222-222222222222';
  class Media { paused=false; volume=1; muted=false; currentTime=0; duration=60; isConnected=true; }
  const player=new Media();
  const meta = {title:'Same title', artist:'Test', artwork:[]};
  const icon = {href:here.origin + '/logo.png'};
  const doc = {
    images, title:'Same title', addEventListener:(k,f)=>events[k]=f,
    querySelector:s=>s.startsWith('link') ? icon : null,
    querySelectorAll:()=>[player],
    createElement:()=> {
      let pixels;
      return {getContext:()=>({drawImage:im=>{pixels=im.pixels}}),
        toDataURL:()=> 'data:image/png;base64,' + pixels};
    }
  };
  let serial=0, receive;
  const ctx = {
    chrome:{extension:{inIncognitoContext:false},runtime:{
      sendMessage:msg=>reports.push({...msg.item}),onMessage:{addListener:f=>receive=f}}},
    window:{addEventListener:(k,f)=>events[k]=f}, document:doc, navigator:{mediaSession:{metadata:meta}},
    location:here, HTMLMediaElement:Media, URL, crypto:{randomUUID:()=>'track-'+ ++serial},
    setTimeout:()=>1,clearTimeout:()=>{},
    Image:class {
      set src(url){ if (url) requests.push({image:this,url}) }
      naturalWidth=320; naturalHeight=180;
    }
  };
  vm.runInNewContext(code,ctx);
  function finish(part,pixels) {
    const pending = requests.find(r=>r.url.includes(part));
    assert(pending,'missing request '+part);
    const im=pending.image;
    im.pixels=pixels;
    im.onload?.();
  }
  return {reports, latest:()=>reports.at(-1), fire:type=>events[type]({target:player,type}),
          here, meta, icon, images, finish, requests, player, receive};
}

const local=fixture('video.example.test');
local.meta.artwork = [{src:'https://video.example.test/a.jpg'}];
local.fire('playing');
local.images.push({currentSrc:local.meta.artwork[0].src,naturalWidth:90,naturalHeight:120,pixels:'lateCover'});
local.fire('loadedmetadata');
assert.equal(local.latest().artworkData, 'lateCover', 'late DOM image must recover from an initial miss');
local.finish('/logo.png','testIcon');
assert.equal(local.latest().faviconData,'testIcon');
local.meta.artwork=[];
local.fire('pause');
assert.equal(local.latest().artworkData,'lateCover');
const yt=fixture('www.youtube.com','ID000000001');
const before=yt.latest().mediaID;
yt.meta.artwork=[{src:'https://i.ytimg.com/vi/ID000000001/hqdefault.jpg'}];
yt.here.search='?v=ID000000002'; yt.fire('playing');
assert.notEqual(yt.latest().mediaID,before);
yt.here.search='?v=ID000000003'; yt.fire('playing');
yt.finish('ID000000003','third');
yt.finish('ID000000001','first');
yt.finish('ID000000002','second');
assert.equal(yt.latest().artworkData,'third','out-of-order poster must be ignored');
assert(!JSON.stringify(yt.reports).includes('ID0000000'), 'no tab URL or video ID in messages');
const lastID=yt.latest().mediaID;
yt.meta.title='Updated title';
yt.fire('yt-page-data-updated');
assert.equal(yt.latest().mediaID,lastID);
assert.equal(yt.latest().title,'Updated title');
assert.equal(yt.latest().artworkData,'third');
yt.player.ended=true;
yt.fire('ended');
assert(yt.latest().end);
yt.finish('/logo.png','stale');
assert(yt.latest().end);
const spoof=fixture('notyoutube.com','ID000000001');
spoof.meta.artwork=[{src:'https://unrelated.test/poster.jpg'}];
spoof.fire('playing');
assert(!spoof.requests.some(r=>/ytimg|unrelated/.test(r.url)));
const cdn=fixture('example.test');
cdn.icon.href='https://other.example.test/favicon.png';
cdn.fire('playing');
assert(cdn.requests.some(r=>r.url==='https://example.test/favicon.ico'), 'try a local favicon if the site uses a separate CDN');
const retry=fixture('www.youtube.com','ID000000004');
retry.requests.find(r=>r.url.endsWith('/mqdefault.jpg')).image.onerror();
assert(retry.requests.some(r=>r.url.endsWith('/ID000000004/hqdefault.jpg')), 'second size available without waiting for playback');
retry.finish('/hqdefault.jpg','backup');
assert.equal(retry.latest().artworkData,'backup');
const unavailable=fixture('music.youtube.com','ID000000005');
unavailable.finish('/logo.png','siteIcon');
for (const size of ['maxresdefault', 'hqdefault']) {
  unavailable.requests.find(r=>r.url.endsWith('/'+size+'.jpg')).image.onerror();
}
for (let i=0; i<12; i++) unavailable.fire('playing');
assert.equal(unavailable.latest().faviconData,'siteIcon');
assert.equal(unavailable.latest().artworkData,'');
assert.equal(unavailable.requests.filter(r=>r.url.includes('ytimg')).length,2,'bounded retries on a blocked poster');
const shorts=fixture('www.youtube.com','ID000000006');
shorts.here.pathname='/shorts/ID000000007';
shorts.here.search='';
shorts.fire('yt-navigate-finish');
shorts.finish('ID000000007','shortCover');
shorts.finish('ID000000006','stale');
assert.equal(shorts.latest().artworkData,'shortCover');
console.log('PASS  delayed DOM cover, favicon, rapid YouTube navigation, stale results, site boundaries');
console.log('PASS  alternate thumbnail size, bounded failures, YouTube Music favicon, Shorts in-page update');

assert(!yt.latest().finishedTicket);
assert(!unavailable.latest().playTicket);
unavailable.fire('pagehide');
assert(!unavailable.latest().finishedTicket);
const music=fixture('music.youtube.com','ID000000007');
const ticket='11111111-1111-1111-1111-111111111111';
assert(!music.latest().playTicket);
music.player.ended=true;
music.fire('pause');
music.fire('ended');
assert(music.latest().end && !music.latest().finishedTicket);
assert(!JSON.stringify(music.reports).includes('ID000000007'));
const navigated=fixture('music.youtube.com','ID000000008');
navigated.here.search='?v=ID000000009';
navigated.fire('yt-navigate-finish');
navigated.fire('ended');
assert(!navigated.latest().finishedTicket);
console.log('PASS  no queue tokens for closed, ended or navigated tabs');

const nextTrack = {type:'queueTrack',video:'ID000000015',replaceTicket:ticket,ticket:'33333333-3333-3333-3333-333333333333'};
const opened=[];
music.here.replace=navigated.here.replace=url=>opened.push(url);
navigated.receive(nextTrack);
music.receive({...nextTrack, video:'invalid'});
music.receive({...nextTrack, replaceTicket:'stale'});
assert.equal(opened.length,0);
music.receive(nextTrack);
music.receive(nextTrack);
assert.deepEqual(opened,[]);
console.log('PASS  browser media observer cannot replace a tab for a queue item');
