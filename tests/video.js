// Exercise the same extension scripts as a browser, without access to any real tab.
const fs = require('node:fs'), vm = require('node:vm'), assert = require('node:assert/strict');
const run = (name, context) => vm.runInNewContext(fs.readFileSync('extension/'+name+'.js','utf8'), context);
let control, publish, toPage, closeTab, reads = 0, fail = false, serial = 0;
const output = [], events = {};
const sender = {tab:{id:7},frameId:2};
run('background',{
  chrome:{runtime:{
    onMessage:{addListener:f=>publish=f},
    connectNative:()=>({postMessage:msg=>output.push(msg), onDisconnect:{addListener:()=>{}},
                         onMessage:{addListener:f=>control=f}})
  },tabs:{onRemoved:{addListener:f=>closeTab=f},sendMessage:(tab,msg,opts)=>{
    assert.equal(tab,sender.tab.id);assert.equal(opts.frameId,2);toPage(msg);
  }}}
});
class Media {
  tagName='VIDEO';videoWidth=1920;videoHeight=1080;paused=false;readyState=4;
  isConnected=true;currentTime=3;duration=12;volume=1;muted=false;
}
const video=new Media(), location=new URL('https://www.youtube.com/watch?v=TEST0000001');
run('content',{
  chrome:{extension:{}, runtime:{onMessage:{addListener:f=>toPage=f},sendMessage:m=>publish(m,sender)}},
  document:{querySelector:()=>null,querySelectorAll:()=>[video],title:'Ocean',
    addEventListener:(k,f)=>events[k]=f,createElement:()=>({
      getContext:()=>({drawImage:el=>{assert.equal(el,video);reads++}}),
      toDataURL:()=>{if(fail) throw Error('blocked');return 'data:image/jpeg;base64,dGVzdA=='}
    })},
  window:{addEventListener:()=>{}},HTMLMediaElement:Media,location,URL,navigator:{},
  setTimeout:()=>0,clearTimeout:()=>{},crypto:{randomUUID:()=>String(++serial)}
});
const item=output.at(-1);
assert.equal(item.element,'video');
assert.equal(reads,0);
const frame={preview:1,mediaID:item.mediaID};
control({...frame,mediaID:'stale'});assert.equal(reads,0);
control(frame);
assert.equal(reads,1);
assert.equal(output.at(-1).jpeg,'dGVzdA==');
assert.equal(output.at(-1).preview,1);
const count=output.length;
publish({type:'preview',item:output.at(-1)},{tab:{id:9},frameId:2});
publish({type:'preview',item:output.at(-1)},{tab:{id:7,incognito:true},frameId:2});
publish({type:'preview',item:output.at(-1)},sender);
assert.equal(output.length,count,'only the requested frame is accepted, once');
fail=true;control({...frame,preview:2});
assert.equal(output.at(-1).jpeg,'','no workaround for a blocked canvas');
fail=false;video.mediaKeys={};control({...frame,preview:3});
assert.equal(output.at(-1).jpeg,'');
video.mediaKeys=null;location.search='?v=TEST0000002';control({...frame,preview:4});
assert.equal(reads,2,'no frame from a newly navigated tab');
events.playing({target:video,type:'playing'});
control({...frame,preview:5});
assert.equal(reads,2);
video.tagName='AUDIO';events.playing({target:video,type:'playing'});
assert.equal(output.at(-1).element,'audio');
closeTab(7);control({...frame,preview:6});
assert.equal(reads,2);
assert(!JSON.stringify(output).includes('TEST0000'));
console.log('PASS requested video frames only, no identifiers from the URL, private/stale/blocked sources excluded');
