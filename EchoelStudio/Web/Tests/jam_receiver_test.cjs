"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const source = fs.readFileSync(path.join(__dirname, "../WorldJam/WorldJamClient/jam.js"), "utf8");

function pair(mode) {
  const handlers = {}, notes = [], sent = [], get = () => ({addEventListener(){}, querySelectorAll:()=>[]});
  const listen = (k,f) => {handlers[k]=f;};
  const document = {hidden:false, addEventListener:listen, getElementById:get};
  const window = {addEventListener:listen};
  let time=1000;
  const peer = {mode,bpm:150,click:true,host:true,lastClick:-1,hostAnchor:1050,pc:{},lastPad:0,
    probes:Array(3).fill({at:1000,rtt:3,offset:300}),seenPads:new Set(),messages:0,windowStart:1000,
    late:0,channel:{readyState:"open",bufferedAmount:0,send(x){sent.push(JSON.parse(x));}}};
  const engine = {state:"running",currentTime:0,
    createGain:()=>({connect(){},gain:{setValueAtTime(){},linearRampToValueAtTime(){},exponentialRampToValueAtTime(){}}}),
    createOscillator:()=>({frequency:{},connect:x=>x,start(t){this.at=t;notes.push(this);},stop(t=0){this.end=t;}})};
  const seam = `
    session=peer; context=engine;
    window.packet=x=>receive(peer,JSON.stringify(x));
    window.tick=()=>scheduleClick(peer);
  })();`;
  vm.runInNewContext(source.replace(/\n\}\)\(\);\s*$/,seam), {window,document,peer,engine,
    performance:{now:()=>time},studioTogether:()=>({}),echoelResonance:()=>({})});
  return {notes,sent,at(t){time=t;}, active(){handlers.echoelActive();}, pause(){handlers.echoelInactive();},
    hide(x){document.hidden=x;handlers.visibilitychange();}, tick:window.tick, ping(){window.packet({type:"ping",id:12});},
    hit(id,local=time){window.packet({type:"pad",id,key:2,at:local+300});}};
}

for(const mode of ["live","bar"]) {
  test(mode+" drops stale and duplicate strikes while retaining fresh ones",()=>{
    const p=pair(mode);
    p.hit(1); assert.equal(p.notes.length,1);
    p.pause(); assert.equal(p.notes[0].end,0);
    p.hit(2);p.at(1100);p.active();p.at(1120);
    p.hit(2,1110);p.hit(3,1090);assert.equal(p.notes.length,1);
    p.hit(4,1100);p.hit(4);assert.equal(p.notes.length,2);
    p.at(1130);p.active();p.hit(5,1120);assert.equal(p.notes.length,3);
  });
  for (const hiddenFirst of [true,false]) {
    test(mode+" waits for both lifecycle events, hidden first "+hiddenFirst,()=>{
      const p=pair(mode);
      p.hide(true);p.pause();p.at(1100);
      if(hiddenFirst)p.hide(false);else p.active();
      p.hit(1);p.ping();assert.equal(p.sent[0].type,"pong");
      p.at(1200);
      if(hiddenFirst)p.active();else p.hide(false);
      p.hit(2,1150);assert.equal(p.notes.length,0);
      p.hit(3);assert.equal(p.notes.length,1);
    });
  }
}
test("a scheduled metronome click stops on pause and the next beat can start",()=>{
  const p=pair("bar");
  p.tick(); assert.equal(p.notes.length,1);p.hide(true);
  assert.equal(p.notes[0].end,0); p.at(1400);p.tick();
  assert.equal(p.notes.length,1);p.hide(false);p.tick();
  assert.equal(p.notes.length,2);
});
