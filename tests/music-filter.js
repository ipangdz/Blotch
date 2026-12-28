// Exercise the isolated-world Music observer without a network or user account.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const listeners = {}, samples = [];
let stamp = 2000, clicks = 0, hasAd = true, visible = true;
const skip = {
  disabled: false, getAttribute: () => null,
  getClientRects: () => visible ? [1] : [],
  click: () => ++clicks,
};
class Media {}
const track = Object.assign(new Media(), {isConnected: true, duration: 30, currentTime: 1});
const context = {
  location: {origin: 'https://music.youtube.com'},
  webkit: {messageHandlers: {blotch: {postMessage: message => samples.push(message)}}},
  document: {
    addEventListener: (name, fn) => { listeners[name] = fn; },
    querySelector: selector => selector === 'video, audio' ? track :
      hasAd ? {querySelector: () => skip} : null,
  },
  getComputedStyle: () => ({visibility: 'visible'}),
  HTMLMediaElement: Media,
  performance: {now: () => stamp},
};
context.window = context;
vm.runInNewContext(fs.readFileSync('assets/Music.js', 'utf8'), context);
function sample(type = 'playing') {
  listeners[type]({type, target: track});
}
sample();
assert.equal(clicks, 0);
context.setMusicFilter(true);
skip.disabled = true;
sample();
skip.disabled = false;
visible = false;
sample();
assert.equal(clicks, 0);
visible = true;
sample();
sample();
assert.equal(clicks, 1);
stamp += 2500;
track.ended = true;
hasAd = false;
sample('ended');
assert.equal(samples.some(m => m.state === 0), false);
track.ended = false;
sample();
assert.equal(samples.at(-1).ad, false);
assert.equal(clicks, 1);
hasAd = true;
context.setMusicFilter(false);
sample();
assert.equal(clicks, 1);
assert.equal(track.currentTime, 1);
console.log('PASS  only an available Skip control is clicked, never a seek or a queue advance');

hasAd = false;
track.paused = true;
sample('pause');
let count = samples.length;
for (let i = 0; i < 20; ++i) sample('durationchange');
assert.equal(samples.length, count, 'unchanged paused samples should stay inside WebKit');
track.currentTime = 7;
sample('seeked');
assert.equal(samples.at(-1).elapsed, 7);
track.paused = false;
sample('playing');
assert.equal(samples.at(-1).state, 1);
count = samples.length;
for (let i = 0; i < 40; ++i) {
  stamp += 250;
  track.currentTime += .25;
  sample('timeupdate');
}
assert.ok(samples.length > count && samples.length - count <= 3, 'limit routine clock syncs');
sample('waiting');
assert.equal(samples.at(-1).state, 2);
sample('playing');
assert.equal(samples.at(-1).state, 1);
track.ended = true;
sample('ended');
assert.equal(samples.at(-1).state, 0);
console.log('PASS  clock messages stay bounded, state and seek changes arrive immediately');
