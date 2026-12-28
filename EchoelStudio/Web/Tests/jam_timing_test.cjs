"use strict";

// Deterministic two-clock simulation. Exercise the real packet handler and
// oscillator scheduling. No network, microphone or hardware playback here.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const client = path.join(__dirname, "../WorldJam/WorldJamClient");
const source = fs.readFileSync(path.join(client, "jam.js"), "utf8");

function harness(mode = "beat", program = source) {
  const events = {}, elements = {}, starts = [], sent = [];
  let time = 50000, latency = 22;
  const ui = id => elements[id] ??= {querySelectorAll: () => [], addEventListener() {}};
  const attach = (name, f) => { events[name] = f; };
  const window = {addEventListener: attach};
  const document = {getElementById: ui, hidden: false, addEventListener: attach};
  const context = {
    state: "running",
    get currentTime() { return (time - 1000) / 1000; },
    getOutputTimestamp() {
      return {contextTime: this.currentTime - (latency + 4) / 1000, performanceTime: time - 4};
    },
    createGain() {
      return {connect() {}, gain:{setValueAtTime() {}, linearRampToValueAtTime() {}, exponentialRampToValueAtTime() {}}};
    },
    createOscillator() {
      return {frequency:{}, connect: x => x, stop() { this.stopped = true; },
        start(at) { starts.push({at, onset: 1000 + at * 1000 + latency, played: time}); }};
    }
  };
  const s = {bpm:150,mode,host:true,hostAnchor:50000,serial:0,lastClick:-1,
    lastPad:0,nextPad:0,late:0,windowStart:time,messages:0,seenPads:new Set(),probes:[],pending:new Map(),
    channel:{readyState:"open",bufferedAmount:0,send(raw) { sent.push(JSON.parse(raw)); }}};
  const hook = /\n\}\)\(\);\s*$/;
  assert.match(program, hook);
  vm.runInNewContext(program.replace(hook, `
    window.fixture = (s, ctx) => {
      session = s;
      context = ctx;
      return {receive,clock,readCode,playPad,scheduleClick,studio};
    };
  })();`), {
    window,document,performance:{now:() => time},
    echoelResonance:()=>({}),studioTogether:options=>options
  });
  const api = window.fixture(s,context);
  function receive(data) { api.receive(s,JSON.stringify(data)); }
  function probe(arrival, out, back, remote, processing = 2) {
    time = arrival;
    const id = ++s.serial;
    s.pending.set(id, time - out - back - processing);
    receive({type:"pong",id,t1:remote(time - back - processing),t2:remote(time - back),anchor:null});
  }
  return {api,s,starts,context,sent,ui,events,receive,probe,
    at(t) { time = t; },
    latency(ms) { latency = ms; },
    warm(remote = x=>x) { [50000,50200,50400].forEach(t => probe(t,10,10,remote)); },
    pad(at,id=1) { receive({type:"pad",id,key:2,at}); }
  };
}

// Small reference for the original #776 one-bar mode. Passing the pre-change
// source to compare() additionally requires exact agreement with that code.
function oldBar(probes, at, now, output) {
  const best = probes.filter(p => now - p.at <= 15000).reduce((a,b) => a.rtt <= b.rtt ? a : b);
  const ahead = at - best.offset + 1600 - now;
  return ahead < 12 || ahead > 1600 + best.rtt/2 + 25 ? null : now + ahead + output;
}
function p95(list) {
  if (!list.length) return null;
  return Number(list.sort((x,y)=>x-y)[Math.ceil(list.length * 0.95) - 1].toFixed(3));
}
function compare(original) {
  const profiles = [];
  for (const [name,base,skew,drift,output,spikes] of [
    ["short",8,0,100,12,false],
    ["distance",110,0,-100,24,false],
    ["asymmetric",65,30,100,24,false],
    ["congested",155,0,-100,38,true]
  ]) {
    const remote = t => t + 827 + (t - 50000) * drift / 1e6;
    const beat = harness(), bar = harness("bar");
    const reference = original && harness("bar", original);
    const errors = [], controls = [], sameDelay = [], packets = 48;
    const clients = [beat,bar,...(reference ? [reference]:[])];
    for (const h of clients) h.latency(output);
    for (let i = -3; i < packets; i++) {
      const now = 55000 + i * 1500;
      const jitter = [2,0,3,1,7,2,1,6][(i+8)%8];
      const out = base + skew + jitter + (i % 7 === 0 ? 90 : 0);
      const back = base - skew + jitter + (i % 9 === 0 ? 55 : 0);
      // A missed probe is not a zero-delay observation.
      if (i !== 14 && i !== 31) for (const h of clients) h.probe(now,out,back,remote);
      if (i < 0) continue;
      const touch = now + 280 + (i % 11)*3;
      const arrival = touch + base - skew + jitter*3 + (spikes && i % 4 === 3 ? 295 : 0);
      const expected = oldBar(beat.s.probes,remote(touch),arrival,output);
      if (expected !== null) controls.push(Math.abs(expected - touch - 1600));
      for (const h of clients) {
        h.at(arrival);
        const before = h.starts.length;
        h.pad(remote(touch),i+1);
        const onset = h.starts[before]?.onset ?? null;
        if (h === reference) {
          assert.ok(onset === expected || (onset !== null && expected !== null && Math.abs(onset - expected)<1e-6));
        } else if (onset !== null) {
          (h === beat ? errors : sameDelay).push(Math.abs(onset - touch - (h === beat ? 400 : 1600)));
        }
      }
    }
    profiles.push({name,packets,barMs:1600,beatMs:400,barReceived:controls.length,beatReceived:errors.length,
      barP95ErrorMs:p95(controls),beatP95ErrorMs:p95(errors),newBarReceived:sameDelay.length,newBarP95ErrorMs:p95(sameDelay)});
  }
  return {kind:"echoel.jam.timing.v1",synthetic:true,bpm:150,profiles};
}
module.exports = {compare};

if (require.main === module) {
  test("short and distant paths retain timing; a congested path needs the bar", () => {
    const {profiles} = compare();
    for (const p of profiles) {
      assert.equal(p.barReceived,p.packets);
      assert.equal(p.newBarReceived,p.packets);
      assert.equal(p.beatReceived,p.name === "congested" ? 36 : 48);
      if (p.name === "asymmetric") {
        // A 60 ms route imbalance is indistinguishable from a 30 ms clock offset.
        assert.ok(Math.abs(p.beatP95ErrorMs - 30) < 1);
      } else {
        assert.ok(p.beatP95ErrorMs < 1 && p.newBarP95ErrorMs < 1, JSON.stringify(p));
        assert.ok(p.barP95ErrorMs > 10);
      }
    }
  });
  test("one beat is negotiated explicitly; unknown modes and impossible tempi fail", () => {
    const h = harness();
    const read = (mode,bpm) => {
      h.ui("incoming").value = JSON.stringify({v:1,type:"offer",mode,bpm,sdp:"fixture"});
      return h.api.readCode();
    };
    for (const mode of ["live","beat","bar"]) assert.equal(read(mode,150).mode,mode);
    assert.throws(()=>read("auto",150));
    assert.throws(()=>read("beat",241));
    assert.throws(()=>read("beat",39));
    assert.match(fs.readFileSync(path.join(client,"index.html"),"utf8"), /option value="beat"/);
  });
  test("drift over 24 minutes, 12-sample bound, isolated asymmetric low-RTT outlier", () => {
    const h = harness();
    const remote = t => t + 800 + t*0.00015;
    for (let i = 0; i < 960; i++) {
      const now = 55000 + i*1500;
      if (i === 959) h.probe(now,3,76,remote);
      else h.probe(now,60+i%3,60+i%3,remote);
      assert.ok(h.s.probes.length <= 12);
    }
    const now = 55000 + 959*1500 + 420;
    h.at(now);
    const best = h.api.clock(h.s);
    assert.ok(Math.abs(best.offset - (remote(now)-now)) < 0.01);
    assert.ok(best.uncertainty > 70);
  });
  test("skip late hits, reject impossible future strikes, deduplicate reordering, preserve swing", () => {
    const h = harness();
    h.warm();
    h.at(50600); h.pad(50551,2); h.pad(50551,2);
    h.at(50635); h.pad(50511,1);
    h.at(50675); h.pad(50310,3); // Just inside the 12 ms rendering guard.
    h.at(50676); h.pad(50309,4);
    h.at(50680); h.pad(60000,5);
    assert.deepEqual(h.starts.map(x=>Math.round(x.onset)),[50951,50911,50710]);
    assert.equal(h.s.late,2);
    h.at(52000); h.pad(51902,145); h.pad(51902,1);
    assert.equal(h.starts.length,4);
  });
  test("stale, unavailable, invalid and throwing output clocks fall back to graph time", () => {
    for (const stamp of [null,()=>({performanceTime:0,contextTime:0}),()=>({performanceTime:50100,contextTime:49}),
      ()=>({performanceTime:50500,contextTime:NaN}),()=>({performanceTime:50500,contextTime:42}),
      ()=>({performanceTime:Infinity,contextTime:49}),()=>{throw Error("unsupported");}]) {
      const h = harness();
      h.warm();
      h.context.getOutputTimestamp = stamp;
      h.at(50500); h.pad(50470);
      assert.equal(Math.round(h.starts[0].onset),50892);
    }
  });
  test("local and live strikes have no intended network hold; score and click share the output correction", async () => {
    const h = harness("live");
    h.warm();
    h.at(50500);
    await h.api.playPad(1);
    h.pad(50440);
    assert.deepEqual(h.starts.map(x=>x.at),[h.context.currentTime,h.context.currentTime]);
    assert.deepEqual(h.sent,[{type:"pad",key:1,at:50500,id:1}]);
    h.at(50700); h.s.click = true;
    h.api.scheduleClick(h.s); h.api.scheduleClick(h.s);
    assert.equal(h.starts.length,3);
    assert.equal(Math.round(h.starts[2].onset),50800);
    assert.equal(Math.round(h.api.studio.link().leadMs),22);
  });
  test("clock reacquisition after pause and long gaps ignores pre-pause replies and notes", async () => {
    const h = harness();
    h.warm();
    h.s.pending.set(98,50450);
    h.at(50500); h.events.echoelInactive();
    assert.equal(h.api.clock(h.s),null);
    h.at(50650); h.events.echoelActive();
    h.receive({type:"pong",id:98,t1:50500,t2:50502});
    assert.equal(h.s.probes.length,0);
    assert.match(h.ui("status").textContent,/Measuring again/);
    await h.api.playPad(1);
    assert.equal(h.starts.length,1);
    assert.equal(h.sent.filter(m => m.type === "pad").length,0);
    h.pad(50600); // Still waiting for fresh timing.
    for (const t of [50700,50900,51100]) h.probe(t,10,10,x=>x);
    h.pad(50645,2);
    h.pad(51090,3);
    assert.match(h.ui("status").textContent,/Link ready/);
    assert.equal(h.starts.length,2);
    h.ui("status").textContent = "Microphone unavailable.";
    h.at(57400); assert.equal(h.api.clock(h.s),null);
    h.probe(57500,10,10,x=>x);
    assert.equal(h.api.clock(h.s),null);
    assert.equal(h.s.probes.length,1);
    assert.equal(h.ui("status").textContent,"Microphone unavailable.");
  });
  test("asymmetry moves estimated onsets in opposite directions and remains visible as uncertainty", () => {
    for (const skew of [30,-30]) {
      const h = harness();
      for (const t of [50100,50300,50500]) h.probe(t,65+skew,65-skew,x=>x);
      h.at(50500 + 65 - skew);
      h.pad(50500);
      assert.equal(Math.round(h.starts[0].onset),50900-skew);
      assert.ok(h.api.clock(h.s).uncertainty >= Math.abs(skew));
    }
  });
  test("re-read the output on route change, flag an exhausted margin and keep the chosen pulse", () => {
    const h = harness();
    h.warm();
    for (const [i,output] of [15,180,25].entries()) {
      h.latency(output);
      const tap = 50500+400*i;
      h.at(tap+40);
      h.pad(tap,i+1);
      assert.equal(Math.round(h.starts[i].onset),tap+400);
    }
    h.at(51690); h.pad(51310,4);
    assert.match(h.ui("timing").textContent,/limited margin.*one bar.*skipped 1/);
    assert.equal(h.s.mode,"beat");
    h.at(51750); h.pad(51730,5);
    assert.equal(Math.round(h.starts.at(-1).onset),52130);
  });
  test("one-beat timing keeps the same phase at tempo boundaries", () => {
    for (const bpm of [40,89,150,178,240]) {
      const h = harness();
      h.s.bpm=bpm;
      h.warm();
      h.at(50500);
      h.pad(50456);
      assert.ok(Math.abs(h.starts[0].onset - 50456 - 60000/bpm) < 1e-6);
    }
  });
  test("invalid pong timing cannot enter the clock", () => {
    const h = harness();
    h.at(50500);
    for (const [t1,t2] of [[-1,2],[5,4],[0,900],[1,1e308],["1",2],[null,2]]) {
      h.s.pending.set(9,50490);
      h.receive({type:"pong",id:9,t1,t2});
    }
    assert.equal(h.s.probes.length,0);
    assert.equal(h.api.clock(h.s),null);
  });
}
