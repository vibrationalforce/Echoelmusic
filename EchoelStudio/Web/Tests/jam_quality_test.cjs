"use strict";
const assert = require("node:assert/strict");
const test = require("node:test");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");
const filename = path.join(__dirname, "../WorldJam/WorldJamClient/quality.js");
const Q = require(filename);

function reading(t, overrides = {}) {
  return {id:"send", pair:"wifi", ssrc:42, sent:50*t, time:t*1000, stamp:t,
    loss:0, jitter:.003, rtt:.150, capacity:1000000, codec:"audio/opus", ...overrides};
}

function report(t) {
  return new Map([
    ["rx", {type:"inbound-rtp", kind:"audio", jitter:.250, fractionLost:.8}],
    ["other", {id:"other", type:"remote-inbound-rtp", localId:"other-send", fractionLost:.9, jitter:.9}],
    ["send", {id:"send", type:"outbound-rtp", kind:"audio", transportId:"tr", codecId:"codec",
      remoteId:"feedback", timestamp:t*1000, ssrc:42, packetsSent:t*50}],
    ["video", {id:"video", type:"outbound-rtp", kind:"video", active:true}],
    ["muted", {id:"muted", type:"outbound-rtp", kind:"audio", active:false}],
    ["feedback", {type:"remote-inbound-rtp", id:"feedback", localId:"send",
      reportsReceived:t, timestamp:1000*t, fractionLost:0, jitter:.003}],
    ["tr", {type:"transport", selectedCandidatePairId:"wifi"}],
    ["wifi", {id:"wifi", type:"candidate-pair", currentRoundTripTime:.150, availableOutgoingBitrate:1000000}],
    ["codec", {id:"codec", type:"codec", mimeType:"audio/OPUS"}],
  ]);
}

test("only feedback on our own active outbound audio stream influences the send limit", () => {
  const r = report(3);
  assert.deepEqual(Q.read(r), reading(3));
  delete r.get("send").remoteId;
  delete r.get("feedback").reportsReceived;
  assert.deepEqual(Q.read(r), reading(3, {stamp:3000}));
  r.delete("feedback");
  const noFeedback = Q.read(r);
  for (const field of ["loss", "jitter", "stamp"]) assert.equal(noFeedback[field], undefined);
  r.get("muted").active = true;
  assert.equal(Q.read(r), null);
  r.delete("muted");
  r.delete("send");
  assert.equal(Q.read(r), null);
});

test("severe pressure cuts two levels at once, recovery needs fresh clean reports and a cooldown", () => {
  for (const spike of [{loss:.09}, {jitter:.060}, {rtt:.260}, {backlog:65536}]) {
    const p = Q.policy();
    assert.equal(p.step(reading(0)).rate, 128000);
    const cut = p.step(reading(1, spike), spike.backlog);
    assert.equal(cut.reason, "pressure");
    assert.equal(cut.rate, 48000);
    for (let t = 2; t < 16; ++t) assert.equal(p.step(reading(t)).rate, 48000);
    assert.equal(p.step(reading(16)).rate, 80000);
    for (let t = 17; t < 26; ++t) assert.equal(p.step(reading(t)).rate, 80000);
    assert.equal(p.step(reading(26)).rate, 128000);
  }
});

test("a single mild event does not oscillate the limit, two pressure windows cut one tier", () => {
  for (const mild of [{loss:.035}, {jitter:.023}, {rtt:.185}, {capacity:120000}, {backlog:24576}]) {
    const p = Q.policy();
    p.step(reading(1));
    assert.equal(p.step(reading(2, mild), mild.backlog).rate, 128000);
    assert.equal(p.step(reading(3)).rate, 128000);
    assert.equal(p.step(reading(4, mild), mild.backlog).rate, 128000);
    assert.equal(p.step(reading(5, mild), mild.backlog).rate, 80000);
    assert.equal(p.step(reading(6, {loss:.2})).rate, 80000);
    assert.equal(p.step(reading(7, {loss:.2})).rate, 48000);
  }
});

test("stale receiver counters, silence and missing measurements never count as recovery", () => {
  for (const override of [{stamp:1, loss:.95}, {sent:50}, {loss:NaN}, {jitter:undefined}, {stamp:undefined}]) {
    const p = Q.policy();
    p.step(reading(1));
    for (let t = 2; t < 35; ++t) {
      const d = p.step(reading(t, override));
      assert.equal(d.rate, 128000);
      assert.equal(d.reason, "waiting");
    }
  }
});

test("after a long receiver-report gap, nine prior clean reports cannot trigger an immediate upgrade", () => {
  const p = Q.policy();
  for (let t = 0; t <= 9; ++t) assert.equal(p.step(reading(t)).rate, 128000);
  for (let t = 10; t < 70; ++t) {
    const stale = p.step(reading(t, {stamp:9}));
    assert.equal(stale.rate, 128000);
    assert.equal(stale.reason, "waiting");
  }
  for (let t = 70; t < 79; ++t) assert.equal(p.step(reading(t)).rate, 128000);
  assert.equal(p.step(reading(79)).rate, 192000);
});

test("sparse RTCP feedback can recover after a cut without treating repeated reports as healthy", () => {
  const p = Q.policy();
  p.step(reading(0));
  assert.equal(p.step(reading(1, {loss:.2})).rate, 48000);
  for (let t = 2; t <= 22; t++) {
    // Sender counters keep changing. A receiver report only arrives every seven seconds.
    const stamp = 1 + 7*Math.floor((t-1)/7);
    assert.equal(p.step(reading(t, {stamp})).rate, t < 22 ? 48000 : 80000);
  }
});

test("sustained local queue growth can still lower the rate after feedback has stalled", () => {
  const p = Q.policy();
  p.step(reading(0));
  p.step(reading(1));
  for (let t = 2; t < 18; ++t) assert.equal(p.step(reading(t, {stamp:1})).reason, "waiting");
  assert.equal(p.step(reading(18, {stamp:1}), 25000).rate, 128000);
  assert.equal(p.step(reading(19, {stamp:1}), 30000).rate, 80000);
});

test("a path change, gap, restart or counter reset cannot transfer old path history", () => {
  for (const reset of [{pair:"cellular"}, {ssrc:99}, {id:"new"}, {sent:0}, {stamp:0},
    {time:100}, {time:12000}, {time:NaN}, {sent:-1}]) {
    const p = Q.policy();
    p.step(reading(1));
    assert.equal(p.step(reading(2, {loss:.25})).rate, 48000);
    const after = p.step(reading(3, {rtt:.4, loss:.5, ...reset}));
    assert.equal(after.rate, 48000);
    assert.equal(after.reason, "waiting");
  }
  const p = Q.policy();
  for (let t = 0; t < 10; ++t) p.step(reading(t));
  assert.equal(p.step(null).reason, "waiting");
  assert.equal(p.step(reading(11)).reason, "waiting");
  assert.equal(p.step(reading(12)).rate, 128000);
});

test("24 simulated hours, 86,400 one-second decisions, bounded fallback and recovery", () => {
  const p = Q.policy();
  const tiers = [48000, 80000, 128000, 192000, 256000];
  let previous = 2, cuts = 0, rises = 0;
  for (let t = 0; t < 86400; ++t) {
    // At 30 and 32 seconds in each simulated minute, two large remote losses.
    // The path has high but constant base RTT. No wall clock, network or audio.
    const sec = t % 60;
    const loss = sec === 30 || sec === 32 ? .2 : 0;
    const decision = p.step(reading(t, {loss, rtt:.220}));
    const level = tiers.indexOf(decision.rate);
    assert.ok(level !== -1);
    if (level < previous) {
      assert.ok(loss > 0);
      assert.equal(previous - level, 2);
      cuts++;
    }
    if (level > previous) {
      assert.equal(level - previous, 1);
      assert.equal(loss, 0);
      rises++;
    }
    if (sec === 29) assert.equal(level, 4);
    if (sec === 32) assert.equal(level, 0);
    previous = level;
  }
  assert.equal(cuts, 2880);
  assert.equal(rises, 5760);
});

test("receiver asks for a 16 ms hint only where the browser accepts and echoes it", () => {
  const target = {jitterBufferTarget:null};
  assert.ok(Q.receive(target));
  assert.equal(target.jitterBufferTarget, 16);
  for (const receiver of [null, {}, Object.freeze({jitterBufferTarget:0}),
    {get jitterBufferTarget(){return 100;}, set jitterBufferTarget(_){}},
    {set jitterBufferTarget(_){throw Error("unsupported");}}]) assert.equal(Q.receive(receiver), false);
});

// Exercise the browser entry point with a deterministic clock. No navigator,
// MediaStream, AudioContext, tracks with mutable controls, or signalling API.
function harness(initial = {}) {
  const callbacks = new Map(), messages = [], writes = [];
  let sequence = 0, polls = 0, backlog = 0;
  const api = vm.runInNewContext(fs.readFileSync(filename, "utf8") + "\nJamQuality;", {
    setTimeout(cb, delay) {
      assert.equal(delay, 1000);
      callbacks.set(++sequence, cb);
      return sequence;
    },
    clearTimeout(id) { callbacks.delete(id); },
  });
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const track = Object.freeze({kind:"audio", readyState:"live"});
  const params = {transactionId:"unchanged", codecs:[{mimeType:"audio/opus"}], rtcp:{cname:"sample"},
    encodings:[{active:true, dtx:"disabled", priority:"high", ...initial}]};
  const sender = {
    track, getParameters(){return structuredClone(params);},
    async setParameters(value){writes.push(value); Object.assign(params, structuredClone(value));},
  };
  const pc = {connectionState:"connected", async getStats(){return report(++polls);}};
  const control = api.control(pc, sender, msg => messages.push(msg), () => backlog);
  return {
    control, pc, sender, params, track, messages, writes, callbacks,
    get last(){return messages.at(-1);}, get polls(){return polls;},
    queue(value){backlog = value;},
    async start(){control.start(sender.track); await flush();},
    async tick(){
      assert.equal(callbacks.size, 1);
      const [id, cb] = callbacks.entries().next().value;
      callbacks.delete(id);
      cb();
      await flush();
    },
    flush,
  };
}

test("preserves sender parameters, caps upstream only and never exceeds a tighter pre-existing limit", async () => {
  const h = harness({maxBitrate:96000});
  const original = structuredClone(h.params);
  assert.equal(h.control.bulkDelay(), 12);
  await h.start();
  assert.equal(h.writes.length, 0);
  assert.equal(h.control.bulkDelay(), 80);
  h.queue(70000);
  await h.tick();
  assert.equal(h.control.bulkDelay(), 320);
  const low = structuredClone(original);
  low.encodings[0].maxBitrate = 48000;
  assert.deepEqual(h.writes, [low]);
  assert.match(h.last, /48 kb/);
  h.queue(0);
  for (let i=0; i<50; i++) await h.tick();
  assert.deepEqual(h.params, original);
  assert.ok(h.writes.every(p => p.encodings[0].maxBitrate <= 96000));
  assert.equal(h.sender.track, h.track);
  await h.control.stop();
  assert.equal(h.callbacks.size, 0);
  assert.equal(h.control.bulkDelay(), 12);
});

test("unavailable stats, unsupported codec, unusable encodings or failed readback never claim an applied cap", async () => {
  const unsupported = [
    h => { h.pc.getStats = async () => new Map(); },
    h => { h.pc.getStats = async () => { throw Error("statistics unavailable"); }; },
    h => { h.pc.getStats = async () => {
      const r = report(1); r.delete("codec"); return r;
    }; },
    h => { h.pc.getStats = async () => {
      const r = report(1); r.get("codec").mimeType = "audio/PCMU"; return r;
    }; },
    h => { delete h.sender.setParameters; },
    h => { h.params.encodings = []; },
    h => { h.params.encodings.push({}); },
    h => { h.sender.setParameters = async () => {}; }, // Browser silently ignores it.
    h => { h.sender.setParameters = async () => { throw Error("not supported"); }; },
    h => { h.sender.setParameters = async () => { h.sender.getParameters = () => { throw Error("gone"); }; }; },
  ];
  for (const configure of unsupported) {
    const h = harness();
    configure(h);
    await h.start();
    assert.match(h.last, /browser controls/i);
    assert.doesNotMatch(h.last, /kb\/s/);
    assert.equal(h.writes.length, 0);
    await h.control.stop();
    assert.equal(h.callbacks.size, 0);
  }
});

test("disconnection suspends adjustments and reconnect starts with a new baseline", async () => {
  const h = harness();
  await h.start();
  assert.match(h.last, /128 kb/);
  h.pc.connectionState = "disconnected";
  await h.tick();
  assert.equal(h.polls, 1);
  assert.match(h.last, /waiting/i);
  assert.equal(h.control.bulkDelay(), 320);
  h.pc.connectionState = "connected";
  await h.tick();
  assert.equal(h.polls, 2);
  assert.match(h.last, /waiting/i);
  await h.tick();
  assert.match(h.last, /monitoring/i);
  assert.equal(h.writes.length, 1);
  await h.control.stop();
});

test("pending stats cannot affect a new microphone or create overlapping polls", async () => {
  const h = harness();
  let resolve;
  const normal = h.pc.getStats;
  h.pc.getStats = () => new Promise(done => {resolve=done;});
  await h.start();
  assert.equal(h.callbacks.size, 0);
  await h.control.stop();
  h.pc.getStats = normal;
  h.sender.track = Object.freeze({kind:"audio", readyState:"live"});
  await h.start();
  const messages = h.messages.slice();
  resolve(report(68));
  await h.flush();
  assert.deepEqual(h.messages, messages);
  assert.equal(h.writes.length, 1);
  assert.equal(h.callbacks.size, 1);
  await h.control.stop();
});

test("stop waits for a pending sender write, ignores late feedback and never restarts polling", async () => {
  const h = harness();
  let resolve, finished = false;
  h.sender.setParameters = () => new Promise(done => {resolve=done;});
  await h.start();
  assert.equal(h.callbacks.size, 0);
  const stopping = h.control.stop().then(() => {finished=true;});
  await h.flush();
  assert.equal(finished, false);
  assert.equal(h.control.bulkDelay(), 12);
  const status = h.last;
  resolve();
  await stopping;
  await h.flush();
  assert.equal(h.last, status);
  assert.equal(h.callbacks.size, 0);
});

test("a detached track cannot touch the sender or request another report", async () => {
  const h = harness();
  await h.start();
  h.sender.track = null;
  await h.tick();
  assert.equal(h.polls, 1);
  assert.equal(h.writes.length, 1);
  assert.equal(h.callbacks.size, 0);
  await h.control.stop();
});
