const fs = require('node:fs'), assert = require('node:assert/strict'), vm = require('node:vm');
// Both IDs come from the public manifest key. ZIP hosts prefix the encoded
// key with "unsigned:" while Chromium uses its decoded bytes.
const manifest = require('../extension/manifest.json');
const extensionID = input => require('node:crypto').createHash('sha256').update(input)
  .digest('hex').slice(0, 32).replace(/./g, c => String.fromCharCode(97 + parseInt(c, 16)));
assert.deepEqual(require('../assets/origins.json'), {
  chromium: 'chrome-extension://' + extensionID(Buffer.from(manifest.key, 'base64')) + '/',
  webkitZip: 'chrome-extension://' + extensionID('unsigned:' + manifest.key) + '/',
  firefox: manifest.browser_specific_settings.gecko.id
});
const code = name => fs.readFileSync('extension/' + name + '.js', 'utf8');
const handlers = {}, notices = [], actions = [];
let onPage, onControl, tabClosed, background, connects = 0;
const context = {
  chrome: {
    runtime: {
      connectNative: name => {
        assert.equal(name, 'dev.blotch.app');
        connects++;
        return {onMessage:{addListener: f=>onControl=f},onDisconnect:{addListener:()=>{}},postMessage: msg=>notices.push(msg)};
      },
      onMessage:{addListener:f=>background=f}
    },
    tabs: {onRemoved:{addListener:f=>tabClosed=f},sendMessage:(tab,msg,options)=>{actions.push({tab,...options});onPage(msg)}}
  }
};
vm.runInNewContext(code('background'),context);
background({type:'media',item:{playing:true}}, {tab:{id:11,incognito:true}});
assert.equal(connects,0);
class Media {
  constructor(){Object.assign(this,{paused:false,volume:1,muted:false,currentTime:3,duration:150,isConnected:true});}
  pause(){this.paused=true}
  async play(){this.paused=false}
}
const video=new Media();
const page = {
  chrome:{extension:{inIncognitoContext:false},runtime:{
    onMessage:{addListener:f=>onPage=f},
    sendMessage:msg=>background(msg,{tab:{id:8},frameId:3})}},
  window:{addEventListener:()=>{}}, document:{addEventListener:(k,f)=>handlers[k]=f,querySelector:()=>null,querySelectorAll:()=>[video],title:'Testing - YouTube'},
  navigator:{mediaSession:{metadata:{title:'A sample',artist:'Example'}}},location:{hostname:'www.youtube.com'},
  HTMLMediaElement:Media, setTimeout:()=>1,clearTimeout:()=>{}
};
vm.runInNewContext(code('content'),page);
assert.equal(notices.at(-1).title,'A sample');
assert.equal(notices.at(-1).playing,true);
const previous = notices.at(-1);
background({type:'media',item:{playing:true,title:'Second player'}},{tab:{id:9}});
background({type:'media',item:previous},{tab:{id:8},frameId:3});
assert.equal(notices.at(-1).title,'Second player');
tabClosed(9);
assert.equal(notices.at(-1).title,'A sample');
onControl({command:'2'});
assert(video.paused);
assert.equal(actions[0].frameId,3);
handlers.pause({target:video});
assert.equal(notices.at(-1).playing,false);
onControl({command:'seek:18.3'});
assert.equal(video.currentTime,18.3);
tabClosed(8);
assert(notices.at(-1).end);
console.log('PASS media metadata, private-tab exclusion, selected frame, pause, seek, close');

// An old client must never be able to open a tab or replace a playing page.
async function browserTab() {
  let receive, control, update, disconnect;
  const created = [], sent = [], native = [];
  const chrome = {
    tabs: {
      create:async opts=>created.push(opts), onUpdated:{addListener:f=>update=f},
      onRemoved:{addListener:()=>{}}, sendMessage:(tab,msg)=>sent.push({tab,...msg})
    },
    windows:{getAll:async()=>[{id:42,type:'normal',focused:true}]},
    runtime: {
      onMessage:{addListener:f=>receive=f},
      connectNative:()=>({postMessage:msg=>native.push(msg),
        onMessage:{addListener:f=>control=f},onDisconnect:{addListener:f=>disconnect=f}})
    }
  };
  vm.runInNewContext(code('background'),{chrome});
  assert.equal(native.length,0);
  const ticket='88888888-1111-4444-9999-666666666666';
  receive({type:'media',item:{title:'Test',site:'music.youtube.com',playing:true,playTicket:ticket,canReplace:true}},
          {tab:{id:19}});
  control({openTab:true,video:'fixture1234',ticket});
  control({replaceTicket:ticket,video:'fixture1234',ticket});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(created.length,0);
  assert.equal(sent.length,0);
  receive({type:'media',item:{end:true}},{tab:{id:19}});
  disconnect();
  const emit=(id,playing=true)=>receive({type:'media',
    item:{title:'Test '+id,mediaID:'item'+id,playing}},{tab:{id}});
  emit(21);emit(22);
  assert.equal(native.at(-1).sourceCount,2);
  assert.equal(native.at(-1).sourceIndex,1);
  control({selectIndex:0});
  assert.equal(native.at(-1).selectedByUser,true);
  emit(22); emit(21);
  assert.equal(native.at(-1).selectedByUser,false);
  assert.equal(native.at(-1).title,'Test 21');
  control({command:'2'});
  assert.equal(sent.at(-1).tab,21);
  update(21,{mutedInfo:{muted:true}});
  assert.equal(native.at(-1).title,'Test 22');
  update(21,{mutedInfo:{muted:false}});
  assert.equal(native.at(-1).title,'Test 21');
  emit(23);
  assert.equal(native.at(-1).title,'Test 23');
  emit(23,false);
  assert.equal(native.at(-1).title,'Test 21');
  console.log('PASS  ignore legacy tab commands, reconnect on media, route controls, mute, resume and fall back');
}
browserTab().catch(e=>{console.error(e);process.exitCode=1;});
