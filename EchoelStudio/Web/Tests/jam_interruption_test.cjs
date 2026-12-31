"use strict";

// What was started before an interruption, and what of it may still take effect afterwards.
// The page's own scripts run against one manual clock, a silent audio engine and a line that
// can be cut or stall. No network, output device or microphone is touched.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const client = path.join(__dirname, "../WorldJam/WorldJamClient");
const read = name => fs.readFileSync(path.join(client, name), "utf8");
const page = ["score.js", "package.js", "sync.js", "together.js"].map(read).join("\n") +
  "\nconst echoelResonance = () => ({active: () => false, disconnect() {}});\n" +
  read("quality.js") + "\n" + read("jam.js");

function element() {
  const classes = new Set(), listeners = {};
  return {
    value: "", textContent: "", hidden: false, disabled: false, dataset: {}, children: [], files: [], attributes: {},
    classList: {add: c => classes.add(c), remove: c => classes.delete(c),
      toggle: (c, on) => { if (on) classes.add(c); else classes.delete(c); }, contains: c => classes.has(c)},
    setAttribute(k, v) { this.attributes[k] = String(v); },
    getAttribute(k) { return this.attributes[k] ?? null; },
    addEventListener(k, f) { (listeners[k] ??= []).push(f); },
    append(...items) { this.children.push(...items); },
    replaceChildren(...items) { this.children = items; },
    add(item) { this.children.push(item); },
    querySelector() { return this.children[0] ?? element(); },
    querySelectorAll() { return this.children; },
    pause() {}, focus() {}, select() {}, play: async () => {}
  };
}

async function jam(mode = "bar", bpm = 150, guest = false) {
  let time = 1000, serial = 0;
  const jobs = new Map(), nodes = new Map(), events = {}, notes = [], sent = [], held = [], asked = [], channels = {};
  const settle = async () => { for (let i = 0; i < 12; i++) await new Promise(r => setImmediate(r)); };
  const at = (delay, fn, every) => { jobs.set(++serial, {at: time + delay, fn, every}); return serial; };
  async function advance(ms) {
    const end = time + ms;
    for (;;) {
      const next = [...jobs].filter(([, j]) => j.at <= end).sort((a, b) => a[1].at - b[1].at || a[0] - b[0])[0];
      if (!next) break;
      const [id, job] = next;
      time = Math.max(time, job.at);
      if (job.every) job.at = time + job.every; else jobs.delete(id);
      job.fn();
      await settle();
    }
    time = end;
    await settle();
  }
  const ui = id => {
    if (!nodes.has(id)) nodes.set(id, element());
    return nodes.get(id);
  };
  for (const [id, value] of Object.entries({tempo: String(bpm), mode, route: "local", lane: "0", bar: "0", pitch: "60"})) ui(id).value = value;
  for (const id of ["mic", "click", "run-score"]) ui(id).setAttribute("aria-pressed", "false");
  for (let key = 0; key < 8; key++) { const pad = element(); pad.dataset.key = String(key); ui("pads").append(pad); }

  // The audio clock stands still during a call. What was planned then sounds that much later.
  let engine = null, halted = null, behind = 0;
  class Context {
    constructor() { engine = this; }
    state = "running";
    destination = {};
    get currentTime() { return ((halted ?? time) - behind) / 1000; }
    async resume() {}
    async close() { this.state = "closed"; }
    createGain() {
      const gain = {setValueAtTime() {}, linearRampToValueAtTime() {}, exponentialRampToValueAtTime() {}};
      return {gain, connect: target => target, disconnect() {}};
    }
    // A render plays from a buffer. Its notes are told apart by their type.
    createBuffer(count, length, rate) {
      const data = Array.from({length: count}, () => new Float32Array(length));
      return {duration: length / rate, copyToChannel(from, i) { data[i].set(from); }, getChannelData: i => data[i]};
    }
    createBufferSource() { const node = this.createOscillator(); node.type = "render"; return node; }
    createOscillator() {
      const pitch = {}, note = {node: null, type: "", pitch, start: Infinity, end: Infinity};
      const node = {context: this, frequency: pitch, connect: target => target, disconnect() {},
        start(when, place = 0) { note.start = Math.round(when * 1000) + behind; note.from = Math.round(place * 1000); note.type = node.type; notes.push(note); },
        stop(when) {
          note.end = Math.min(note.end, when === undefined ? time : Math.round(when * 1000) + behind);
          at(Math.max(0, note.end - time), () => { if (note.end <= time) node.onended?.(); });
        }};
      return node;
    }
  }
  // The partner's clock runs 300 ms ahead, ten milliseconds away in each direction.
  let slept = 0;
  const remote = t => t + 300 - slept;
  let line = "up";
  const travel = (fn, back = false) => {
    if (line === "stalled") held.push(fn);
    else if (line === "up") at(h.way + (back ? h.slow : 0), fn);
  };
  function channel(label, options = {}) {
    const dc = {label, ordered: options.ordered ?? true, maxRetransmits: options.maxRetransmits ?? null, maxPacketLifeTime: null,
      readyState: "connecting", bufferedAmount: 0, close() { this.readyState = "closed"; },
      send(raw) {
        const packet = JSON.parse(raw);
        sent.push(packet);
        if (packet.type !== "ping") return;
        travel(() => {
          const t1 = remote(time), pong = {type: "pong", id: packet.id, t1, t2: t1, anchor: guest ? jam.anchor ?? h.anchor + 300 : null};
          const answer = () => dc.onmessage?.({data: JSON.stringify(pong)});
          travel(() => { if (h.keep) h.keep.push({id: packet.id, answer}); else answer(); }, true);
        });
      }};
    channels[label] = dc;
    return dc;
  }
  let peer = null, attach = async function (track) { this.track = track; };
  class Peer {
    constructor() {
      peer = this;
      this.connectionState = "new";
      this.signalingState = "stable";
      this.iceGatheringState = "complete";
      this.sender = {track: null, replaceTrack: track => { h.handed++; return attach.call(this.sender, track); }};
      this.sctp = {transport: {iceTransport: {}}};
    }
    addTransceiver() { return {sender: this.sender, receiver: {track: {kind: "audio"}}}; }
    getTransceivers() { return [this.addTransceiver()]; }
    createDataChannel(label, options) { return channel(label, options); }
    async createOffer() { return {type: "offer", sdp: "a=candidate:1"}; }
    async createAnswer() { return {type: "answer", sdp: "a=candidate:1"}; }
    async setLocalDescription(description) { this.localDescription = description; this.signalingState = "have-local-offer"; }
    async setRemoteDescription() { this.signalingState = "stable"; }
    async getStats() { return new Map(); }
    close() { this.connectionState = "closed"; this.sender.replaceTrack = async () => { h.handed++; throw Error("InvalidStateError"); }; }
  }
  const getUserMedia = () => new Promise((give, refuse) => {
    const track = {readyState: "live", stop() { this.readyState = "ended"; }};
    asked.push({track, refuse: () => refuse(Error("NotAllowedError")), grant: () => give({getTracks: () => [track], getAudioTracks: () => [track]})});
  });
  const listen = (name, fn) => { (events[name] ??= []).push(fn); };
  const document = {hidden: false, addEventListener: listen, getElementById: ui, createElement: element, documentElement: {lang: "en"}, body: element()};
  const window = {AudioContext: Context, RTCPeerConnection: Peer, addEventListener: listen};
  vm.runInNewContext(page, {window, document, crypto: globalThis.crypto, RTCPeerConnection: Peer, MediaStream: class {}, Option: element,
    navigator: {mediaDevices: {getUserMedia}, userAgent: "", platform: ""}, performance: {now: () => time}, console,
    setTimeout: (fn, ms = 0) => at(ms, fn), clearTimeout: id => jobs.delete(id),
    setInterval: (fn, ms) => at(ms, fn, ms), clearInterval: id => jobs.delete(id), btoa, atob, Blob, URL, TextEncoder});

  const state = value => { peer.connectionState = value; peer.onconnectionstatechange(); };
  const h = {
    ui, notes, sent, asked, advance, settle, handed: 0,
    get now() { return time; },
    get status() { return ui("status").textContent; },
    get sending() { return peer.sender.track?.readyState === "live"; },
    get pressed() { return ui("mic").getAttribute("aria-pressed"); },
    // Notes that reached the ear: they began, and nothing stopped them before.
    heard: (type = "triangle", from = 0) => notes.filter(n => n.type === type && n.end > n.start && n.start <= time && n.start >= from).map(n => n.start),
    event(name) { for (const fn of events[name] ?? []) fn(); },
    hide(value) { document.hidden = value; for (const fn of events.visibilitychange) fn(); },
    cut() { line = "cut"; }, stall() { line = "stalled"; },
    // The browser moved to another network without calling the link lost.
    path(way = h.way) { h.way = way; peer.sctp.transport.iceTransport.onselectedcandidatepairchange?.(); },
    // Answers that wait on the way, while this is a list.
    keep: null,
    async restore() { line = "up"; for (const fn of held.splice(0)) fn(); await settle(); },
    state,
    // The partner's device slept: its clock stood still.
    sleep(ms) { slept += ms; },
    // Browsers differ in how soon they report a cut line. Chromium takes 5.7 s.
    async lose(after = 5700) { line = "cut"; await advance(after); state("disconnected"); await settle(); },
    async comeBack() { line = "up"; state("connected"); await settle(); },
    awake() { engine.onstatechange?.(); },
    async call(ms, name = "interrupted") {
      halted = time;
      engine.state = name;
      engine.onstatechange?.();
      await advance(ms);
      for (const note of notes) if (note.end > halted) { note.start = Math.max(note.start, halted) + ms; note.end += ms; }
      behind += ms;
      halted = null;
      engine.state = "running";
      engine.onstatechange?.();
      await settle();
    },
    partnerLeaves() { channels["echoel-jam-v1"].readyState = "closed"; channels["echoel-jam-v1"].onclose(); },
    async strike(key = 1) { ui("pads").children[key].onpointerdown({button: 0, preventDefault() {}}); await settle(); },
    pads: () => sent.filter(p => p.type === "pad"),
    // How long a packet travels, and how much longer an answer than a question, in milliseconds.
    way: 10, slow: 0,
    id: 0,
    // The partner's strike, by this device's clock.
    hit(struck = time, id = ++h.id, key = 2) { h.id = Math.max(h.id, id); travelNow({type: "pad", id, key, at: remote(struck)}); },
    // The partner's side of the shared score.
    score: packet => channels["echoel-score-v1"].onmessage({data: JSON.stringify(packet)}),
    async tapMic() { ui("mic").onclick(); await settle(); },
    async again(ms = 1000) {
      line = "up";
      await ui("host").onclick();
      await settle();
      state("connected");
      h.anchor = time + 300;
      for (const dc of Object.values(channels)) { dc.readyState = "open"; dc.onopen(); }
      await advance(ms);
    },
    slowAttach() { let go; attach = function (track) { return new Promise(done => { go = () => { this.track = track; done(); }; }); }; return () => { attach = async function (track) { this.track = track; }; go(); }; }
  };
  const travelNow = packet => {
    const deliver = () => channels["echoel-jam-v1"].onmessage({data: JSON.stringify(packet)});
    if (line === "stalled") held.push(deliver); else if (line === "up") deliver();
  };
  if (guest) {
    ui("incoming").value = JSON.stringify({v: 1, type: "offer", bpm, mode, sdp: "a=candidate:1"});
    await ui("accept").onclick();
    peer.ondatachannel({channel: channel("echoel-jam-v1", {ordered: false, maxRetransmits: 0})});
    peer.ondatachannel({channel: channel("echoel-score-v1")});
  } else await ui("host").onclick();
  await settle();
  state("connected");
  h.anchor = time + 300;  // Where both players count from: 300 ms after the channel opens.
  for (const dc of Object.values(channels)) { dc.readyState = "open"; dc.onopen(); }
  await advance(1000);
  assert.match(ui("timing").textContent, /Round trip/);
  assert.match(h.status, /Link ready/);
  return h;
}

// A microphone opens only for a wish that still stands.
test("a microphone granted after the line was lost and came back stays closed", async () => {
  const h = await jam();
  await h.tapMic();
  await h.lose();
  await h.comeBack();
  await h.advance(500);
  h.asked[0].grant();
  await h.settle();
  assert.equal(h.sending, false);
  assert.equal(h.asked[0].track.readyState, "ended");
  assert.equal(h.pressed, "false");
  assert.match(h.status, /Tap Share microphone/);
});
test("a microphone granted while the line is down stays closed after the return", async () => {
  const h = await jam();
  await h.tapMic();
  await h.lose();
  h.asked[0].grant();
  await h.settle();
  await h.comeBack();
  await h.advance(500);
  assert.equal(h.sending, false);
  assert.equal(h.asked[0].track.readyState, "ended");
});
test("a second tap before the answer takes the request back, a third one renews it", async () => {
  const h = await jam();
  await h.tapMic();
  assert.match(h.status, /Tap again to cancel/);
  await h.tapMic();
  assert.match(h.status, /taken back/);
  h.asked[0].grant();
  await h.settle();
  assert.match(h.status, /taken back/);
  assert.equal(h.sending, false);
  assert.equal(h.asked[0].track.readyState, "ended");
  assert.equal(h.pressed, "false");
  await h.tapMic();
  await h.tapMic();
  await h.tapMic();
  assert.equal(h.asked.length, 2, "one question to the browser at a time");
  h.asked[1].grant();
  await h.settle();
  assert.equal(h.sending, true);
  assert.equal(h.pressed, "true");
});
test("a tap while the track is being attached closes it again", async () => {
  const h = await jam();
  const attached = h.slowAttach();
  await h.tapMic();
  h.asked[0].grant();
  await h.settle();
  await h.tapMic();
  assert.equal(h.asked[0].track.readyState, "ended");
  attached();
  await h.settle();
  assert.equal(h.sending, false);
  assert.equal(h.pressed, "false");
  assert.match(h.status, /taken back/);
});
test("a third tap while the closed track is still being attached is no device error", async () => {
  const h = await jam();
  const attached = h.slowAttach();
  await h.tapMic();
  h.asked[0].grant();
  await h.settle();
  await h.tapMic();
  await h.tapMic();
  attached();
  await h.settle();
  assert.equal(h.sending, false);
  assert.match(h.status, /taken back/);
  await h.tapMic();
  h.asked[1].grant();
  await h.settle();
  assert.equal(h.sending, true);
});
test("a link lost while the track is being attached closes it, too", async () => {
  const h = await jam();
  const attached = h.slowAttach();
  await h.tapMic();
  h.asked[0].grant();
  await h.settle();
  await h.lose();
  assert.equal(h.asked[0].track.readyState, "ended");
  assert.doesNotMatch(h.status, /stays on/);
  attached();
  await h.settle();
  assert.equal(h.pressed, "false");
  assert.match(h.status, /stayed off\. Share it when the link is back/);
});
test("an ordinary permission dialog and a short stall keep the request", async () => {
  const h = await jam();
  await h.tapMic();
  h.event("echoelInactive");
  h.stall();
  await h.advance(3000);
  await h.restore();
  h.event("echoelActive");
  h.asked[0].grant();
  await h.settle();
  assert.equal(h.sending, true);
  assert.equal(h.pressed, "true");
  assert.match(h.status, /Microphone audio is going/);
});
test("a refused request that was already taken back says nothing more", async () => {
  const h = await jam();
  await h.tapMic();
  await h.tapMic();
  const said = h.status;
  h.asked[0].refuse();
  await h.settle();
  assert.equal(h.status, said);
  await h.tapMic();
  assert.equal(h.asked.length, 2);
  h.asked[1].refuse();
  await h.settle();
  assert.match(h.status, /Microphone unavailable/);
});
test("a permission that arrives before the app is active again is not dropped in silence", async () => {
  const h = await jam();
  await h.tapMic();
  h.event("echoelInactive");
  h.asked[0].grant();
  await h.settle();
  h.event("echoelActive");
  assert.equal(h.sending, false);
  assert.equal(h.asked[0].track.readyState, "ended");
  assert.match(h.status, /stayed off\. Tap Share microphone/);
  await h.advance(8000);
  assert.match(h.status, /stayed off\. Tap Share microphone/, "news about the link does not cover it");
});
test("no microphone is asked for while the line is down", async () => {
  const h = await jam();
  await h.lose();
  await h.tapMic();
  assert.equal(h.asked.length, 0);
  assert.match(h.status, /when the link is back/);
  await h.comeBack();
  await h.tapMic();
  h.asked[0].grant();
  await h.settle();
  assert.equal(h.sending, true);
});
test("hiding the page ends a connection that waits for a microphone, not one that no longer does", async () => {
  for (const takenBack of [false, true]) {
    const h = await jam();
    await h.tapMic();
    if (takenBack) await h.tapMic();
    h.hide(true);
    h.asked[0].grant();
    await h.settle();
    h.hide(false);
    assert.equal(h.asked[0].track.readyState, "ended");
    assert.equal(h.ui("leave").hidden, !takenBack);
  }
});
test("a microphone that is on stays on through a loss, visibly, and is asked for once", async () => {
  const h = await jam();
  await h.tapMic();
  h.asked[0].grant();
  await h.settle();
  await h.lose();
  assert.match(h.status, /microphone stays on/);
  await h.comeBack();
  assert.equal(h.sending, true);
  assert.equal(h.pressed, "true");
  assert.equal(h.asked.length, 1);
  assert.match(h.status, /microphone is on/);
  // After a long loss the clock is measured again. Its message keeps the open microphone in view.
  await h.lose();
  await h.advance(9000);
  await h.comeBack();
  await h.advance(6000);
  assert.match(h.status, /Link ready.*microphone is on/);
  // It can be switched off while nobody is there, and then stays off.
  await h.lose();
  await h.tapMic();
  assert.equal(h.sending, false);
  assert.equal(h.pressed, "false");
  await h.comeBack();
  assert.equal(h.sending, false);
  assert.equal(h.asked.length, 1);
  assert.doesNotMatch(h.status, /microphone is on/);
});

test("a request that waits stays readable while the link is being measured", async () => {
  const h = await jam();
  h.ui("leave").onclick();
  await h.again(100);
  await h.tapMic();
  await h.advance(3000);
  assert.match(h.ui("timing").textContent, /Round trip/);
  assert.match(h.status, /Tap again to cancel/);
  h.state("connected");
  assert.match(h.status, /Tap again to cancel/);
  await h.tapMic();
  assert.match(h.status, /taken back/);
});
test("a request that a loss cancelled is named, at the loss and after it", async () => {
  const h = await jam();
  await h.tapMic();
  await h.lose();
  assert.match(h.status, /Link interrupted.*request was cancelled/);
  await h.comeBack();
  assert.match(h.status, /Connected again.*request was cancelled\. Tap Share microphone/);
  // From here a tap asks again, and says so.
  await h.tapMic();
  assert.match(h.status, /Tap again to cancel/);
  // A request the player took back is not mentioned again.
  await h.tapMic();
  await h.lose();
  assert.doesNotMatch(h.status, /request/);
  await h.comeBack();
  assert.doesNotMatch(h.status, /request/);
  h.asked[0].grant();
  await h.settle();
  assert.doesNotMatch(h.status, /stayed off/);
  assert.equal(h.sending, false);
});
test("the end of a connection says that the microphone is off, if it was on", async () => {
  for (const [on, finish] of [[true, h => h.state("failed")], [true, h => h.partnerLeaves()], [true, h => h.ui("leave").onclick()],
                              [true, h => h.event("echoelShield")], [false, h => h.state("failed")], [false, h => h.partnerLeaves()]]) {
    const h = await jam();
    await h.tapMic();
    if (on) h.asked[0].grant(); else await h.tapMic();
    await h.settle();
    assert.equal(h.sending, on);
    finish(h);
    assert.equal(/Your microphone is off\.$/.test(h.status), on, h.status);
    if (on) assert.equal(h.asked[0].track.readyState, "ended");
  }
});
test("a microphone that goes off during a loss keeps the loss in view", async () => {
  for (const [off, word] of [[h => h.tapMic(), "Microphone off."], [h => h.asked[0].track.onended(), "Microphone stopped on this device."]]) {
    const h = await jam();
    await h.tapMic();
    h.asked[0].grant();
    await h.settle();
    await h.lose();
    await off(h);
    assert.ok(h.status.startsWith(word + " Link interrupted"), h.status);
    assert.equal(h.pressed, "false");
    await h.comeBack();
    assert.match(h.status, /^Connected\./);
  }
});
test("a permission for an ended connection opens nothing, in no connection, and says nothing", async () => {
  for (const next of ["none", "open", "asks, too"]) {
    const h = await jam();
    await h.tapMic();
    h.ui("leave").onclick();
    if (next !== "none") await h.again();
    if (next === "asks, too") await h.tapMic();
    const said = h.status, handed = h.handed;
    h.asked[0].grant();
    await h.settle();
    assert.equal(h.asked[0].track.readyState, "ended", next);
    assert.equal(h.handed, handed, next);
    assert.equal(h.sending, false, next);
    assert.equal(h.pressed, "false", next);
    assert.equal(h.status, said, next);
    if (next !== "asks, too") continue;
    h.asked[1].grant();
    await h.settle();
    assert.equal(h.sending, true);
  }
});
// Pads: what is struck here sounds here. What the partner struck keeps its beat or is dropped.
for (const mode of ["bar", "live"]) {
  test(mode + ": while the line is down pads play here only, and the next one after it is sent", async () => {
    const h = await jam(mode);
    await h.strike();
    assert.equal(h.pads().length, 1);
    await h.lose(2000);
    assert.match(h.status, /pads play here only/i);
    const before = h.heard().length;
    for (let i = 0; i < 5; i++) { await h.strike(i); await h.advance(200); }
    assert.equal(h.heard().length, before + 5);
    assert.equal(h.pads().length, 1);
    await h.comeBack();
    await h.strike();
    assert.equal(h.pads().length, 2);
    assert.equal(h.pads()[1].at, h.now);
    await h.lose();
    await h.strike();
    await h.comeBack();
    await h.advance(2000);
    await h.strike();
    assert.equal(h.pads().length, 3);
  });
  test(mode + ": a partner who leaves takes the waiting notes along", async () => {
    const h = await jam(mode);
    h.hit();
    await h.advance(20);
    const heard = h.heard().length;
    h.partnerLeaves();
    await h.advance(4000);
    assert.equal(h.heard().length, heard);
    assert.match(h.status, /partner disconnected/);
  });
}
test("one bar later: a strike that arrived keeps its place through a loss, once", async () => {
  // At 40 BPM a bar lasts six seconds, longer than a browser takes to call the line lost.
  const h = await jam("bar", 40), struck = h.now;
  h.hit(struck, 7);
  await h.lose();
  await h.comeBack();
  h.hit(struck, 7);
  await h.advance(2000);
  assert.deepEqual(h.heard("triangle", struck), [struck + 6000]);
});
test("one bar later: a stalled line plays every strike in its place and skips what is too late", async () => {
  const h = await jam("bar", 150), first = h.now, struck = [];
  h.stall();
  for (let i = 0; i < 9; i++) { struck.push(h.now); h.hit(); await h.advance(250); }
  await h.restore();
  await h.advance(1700);
  assert.deepEqual(h.heard("triangle", first), struck.slice(3).map(t => t + 1600));
  assert.match(h.ui("timing").textContent, /skipped 3/);
});
test("one beat later: a strike keeps its place in the next beat, and one that misses it is skipped", async () => {
  for (const bpm of [40, 150, 240]) {
    const h = await jam("beat", bpm), beat = 60000 / bpm, struck = h.now;
    assert.match(h.ui("timing").textContent, new RegExp("pad delay 1 beat \\(" + Math.round(beat) + " ms"));
    h.hit(struck);
    await h.advance(2000);
    assert.deepEqual(h.heard("triangle", struck), [struck + beat], bpm + " BPM");
    const late = h.now;
    h.hit(late - beat);
    await h.advance(7000);
    assert.equal(h.heard("triangle", late).length, 0, bpm + " BPM");
    assert.match(h.ui("timing").textContent, /skipped 1/);
  }
});
test("one beat later: a strike that arrived keeps its place through a loss, once", async () => {
  const h = await jam("beat", 40), struck = h.now;
  h.hit(struck, 7);
  await h.lose(300);
  await h.comeBack();
  h.hit(struck, 7);
  await h.advance(4000);
  assert.deepEqual(h.heard("triangle", struck), [struck + 1500]);
});
test("live: a stalled line does not play its old strikes as one chord", async () => {
  const h = await jam("live", 60), first = h.now;
  h.stall();
  for (let i = 0; i < 14; i++) { h.hit(); await h.advance(250); }
  await h.restore();
  await h.advance(100);
  assert.deepEqual(h.heard("triangle", first), [first + 3500, first + 3500]);
  assert.match(h.ui("timing").textContent, /skipped 12/);
  h.hit();
  await h.advance(10);
  assert.equal(h.heard("triangle", first).length, 3);
});
test("live: ordinary jitter still plays, at every tempo", async () => {
  for (const bpm of [40, 150, 240]) {
    const h = await jam("live", bpm), from = h.now;
    h.hit(h.now - 330);
    await h.advance(10);
    assert.equal(h.heard("triangle", from).length, 1, bpm + " BPM");
  }
});

test("live: a partner far away is not late because of the way alone", async () => {
  const h = await jam("live", 60);
  h.way = 400;
  await h.advance(18000);
  const from = h.now;
  h.hit(h.now - 700);
  await h.advance(10);
  assert.equal(h.heard("triangle", from).length, 1);
  h.hit(h.now - 1000);
  await h.advance(10);
  assert.equal(h.heard("triangle", from).length, 1);
});
test("own pads sound during a long loss, when even the clock is unknown", async () => {
  const h = await jam();
  await h.lose();
  await h.advance(14000);
  assert.match(h.ui("timing").textContent, /Measuring the link/);
  const heard = h.heard().length;
  await h.strike();
  await h.advance(10);
  assert.equal(h.heard().length, heard + 1);
  assert.equal(h.pads().length, 0);
});
for (const name of ["interrupted", "suspended"]) test("one bar later: an audio clock that is " + name + " drops the waiting notes", async () => {
  const h = await jam("bar", 60), from = h.now;
  h.hit();
  await h.advance(100);
  await h.call(3000, name);
  await h.advance(8000);
  assert.deepEqual(h.heard("triangle", from), []);
  const struck = h.now;
  h.hit();
  h.awake();
  await h.advance(4100);
  assert.deepEqual(h.heard("triangle", from), [struck + 4000]);
});
test("the metronome keeps the shared beat, rests while its clock is unknown and comes back", async () => {
  for (const guest of [false, true]) {
    const h = await jam("bar", 150, guest), clicks = from => h.heard("sine", from).map(t => t - h.anchor);
    h.ui("click").onclick();
    await h.advance(4000);
    assert.ok(clicks(0).length >= 9);
    await h.lose();
    await h.advance(14000);
    assert.equal(h.ui("click").disabled, true);
    assert.deepEqual(clicks(h.now - 3000), []);
    await h.comeBack();
    await h.advance(9000);
    const again = clicks(h.now - 2000);
    assert.equal(again.length, 5);
    for (const t of [...clicks(0), ...again]) assert.equal(t % 400, 0);
  }
});

// The player's own loop does not depend on the partner's network.
// Four beats of 400 ms in the first bar, then three empty bars: one round lasts 6.4 seconds.
function drawBeats(h) { for (const step of [0, 4, 8, 12]) h.ui("steps").children[step].onclick(); }
function onTheBeat(h, from, least) {
  assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "true");
  const due = [], played = h.heard("triangle", from + 1);
  for (let t = h.anchor; t <= h.now; t += 6400) for (const beat of [0, 400, 800, 1200]) if (t + beat > from && t + beat <= h.now) due.push(t + beat);
  assert.ok(due.length >= least, due.length + " due");
  assert.equal(played.length, due.length);
  played.forEach((t, i) => assert.ok(Math.abs(t - due[i]) <= 1, t + " instead of " + due[i]));
}
for (const [what, after] of [
  ["when the line is lost for good", async h => { await h.lose(); await h.advance(10300); h.state("failed"); await h.advance(8000); }],
  ["through a loss and the return", async h => { await h.lose(); await h.advance(8300); await h.comeBack(); await h.advance(10000); }],
  ["when the partner leaves", async h => { await h.advance(3000); h.partnerLeaves(); await h.advance(21000); }]
]) {
  for (const guest of [false, true]) test("the own loop plays on in time " + what + (guest ? ", for the guest" : ""), async () => {
    const h = await jam("bar", 150, guest);
    drawBeats(h);
    await h.ui("run-score").onclick();
    await h.advance(3000);
    const from = h.now;
    await after(h);
    onTheBeat(h, from, 14);
    h.ui("run-score").onclick();
    const stopped = h.notes.length;
    await h.advance(2000);
    assert.equal(h.notes.length, stopped);
  });
}
for (const guest of [false, true]) {
  test("the own loop starts on the shared beat while the line is down" + (guest ? ", for the guest" : ""), async () => {
    const h = await jam("bar", 150, guest);
    drawBeats(h);
    await h.advance(2000);
    await h.lose();
    await h.advance(9000);
    const from = h.now;
    await h.ui("run-score").onclick();
    await h.advance(1300);
    h.state("failed");
    await h.advance(13000);
    onTheBeat(h, from + 40, 7);
  });
}
test("a beat that cannot be one is ignored, and the page stays usable", async () => {
  try {
    for (const anchor of [-1e300, -1, 1e300]) {
      jam.anchor = anchor;
      const h = await jam("bar", 150, true);
      assert.equal(h.ui("click").disabled, true, String(anchor));
      await h.ui("run-score").onclick();
      assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "false");
      assert.match(h.ui("score-note").textContent, /Wait for the shared clock/);
      jam.anchor = null;
      await h.advance(2000);
      assert.equal(h.ui("click").disabled, false);
    }
  } finally { delete jam.anchor; }
});
// A note on every second step in all four bars, so that every gap can be heard. A step lasts 100 ms.
function drawAll(h, stride = 2) {
  for (let bar = 0; bar < 4; bar++) { h.ui("bar").value = String(bar); for (let step = 0; step < 16; step += stride) h.ui("steps").children[step].onclick(); }
}
test("the own loop goes on without a hole or a double when the partner's clock has jumped", async () => {
  for (const [jump, stride] of [[8000, 2], [-8000, 2], [130, 2], [60, 2], [40, 1]]) {
    const h = await jam("bar", 150, true), step = 100 * stride;
    drawAll(h, stride);
    await h.ui("run-score").onclick();
    await h.advance(8000);
    const from = h.now;
    await h.lose();
    await h.advance(2300);
    h.sleep(jump);
    await h.comeBack();
    await h.advance(25000);
    const played = h.heard("triangle", from), gaps = played.slice(1).map((t, i) => t - played[i]);
    assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "true");
    // A small correction loses no note. At a real jump one that was already planned may go.
    assert.ok(Math.max(...gaps) <= (jump === 40 ? 140 : 2 * step) && Math.min(...gaps) >= step / 2, jump + ": " + Math.min(...gaps) + " to " + Math.max(...gaps));
    // It follows the partner again: every note lies on the new beat.
    for (const t of h.heard("triangle", h.now - 6000)) assert.ok(((t - h.anchor - jump) % step + step) % step <= 1, jump + ": " + t);
  }
});
test("a new connection waits for its own clock and then keeps its own beat", async () => {
  const h = await jam("bar", 150);
  drawBeats(h);
  await h.ui("run-score").onclick();
  await h.advance(1230);
  h.ui("leave").onclick();
  assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "false");
  await h.again(100);
  await h.ui("run-score").onclick();
  assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "false");
  assert.match(h.ui("score-note").textContent, /Wait for the shared clock/);
  await h.advance(1000);
  const from = h.now;
  await h.ui("run-score").onclick();
  await h.advance(9000);
  onTheBeat(h, from + 40, 4);
});
test("the shield, leaving the page, End connection and hiding an open microphone silence the own loop", async () => {
  for (const [what, act] of [["shield", h => h.event("echoelShield")], ["page", h => h.event("pagehide")],
                             ["end", h => h.ui("leave").onclick()], ["hidden", h => h.hide(true)]]) {
    const h = await jam("bar", 150);
    h.ui("steps").children[0].onclick();
    await h.ui("run-score").onclick();
    await h.tapMic();
    h.asked[0].grant();
    await h.advance(500);
    act(h);
    await h.settle();
    assert.equal(h.ui("run-score").getAttribute("aria-pressed"), "false", what);
    assert.equal(h.asked[0].track.readyState, "ended", what);
    const count = h.notes.length;
    await h.advance(3000);
    assert.equal(h.notes.length, count, what);
  }
});
test("the own loop plays on while the page is hidden without a microphone, even when the link is lost", async () => {
  const h = await jam("bar", 150);
  drawBeats(h);
  await h.ui("run-score").onclick();
  await h.advance(1000);
  const from = h.now;
  h.hide(true);
  await h.lose();
  await h.advance(10300);
  h.state("failed");
  await h.advance(8000);
  onTheBeat(h, from, 13);
});

// Files: the last choice wins, not the slowest one.
const [score, media] = vm.runInThisContext(read("score.js") + read("package.js") + "\n[JamScore, JamMedia];");
function wav(frames) {
  const data = [new Float32Array(frames).fill(0.25), new Float32Array(frames).fill(0.25)];
  return media.mixWav({numberOfChannels: 2, sampleRate: 48000, length: frames, getChannelData: c => data[c]}, 16);
}
// A file that is read only when the test says so. Its length tells it from the others: 480 frames are 0.01 s.
function choose(h, frames) {
  let done;
  const bytes = frames ? wav(frames) : new Uint8Array(100), read = new Promise(resolve => { done = resolve; });
  h.ui("wav").onchange({target: {files: [{size: bytes.length, arrayBuffer: () => read}], value: ""}});
  return async () => { done(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length)); await h.settle(); };
}
const sound = h => h.ui("sound-note").textContent;
test("the last file chosen for a track wins, whichever loads first", async () => {
  const h = await jam();
  const first = choose(h, 480), broken = choose(h, 0), last = choose(h, 960);
  await first();
  assert.match(sound(h), /Local synth/);
  await last();
  assert.match(sound(h), /Render · 0\.02 s/);
  h.ui("score-note").textContent = "untouched";
  await broken();
  assert.equal(h.ui("score-note").textContent, "untouched");
  const slow = choose(h, 480), quick = choose(h, 1440);
  await quick();
  await slow();
  assert.match(sound(h), /Render · 0\.03 s/);
  // A broken file that is still wanted says so.
  h.ui("score-note").textContent = "untouched";
  await choose(h, 0)();
  assert.notEqual(h.ui("score-note").textContent, "untouched");
});
test("restoring the synth is the last word, and each track has its own", async () => {
  const h = await jam();
  await choose(h, 480)();
  const late = choose(h, 960);
  h.ui("clear-wav").onclick();
  await late();
  assert.match(sound(h), /Local synth/);
  const lead = choose(h, 960);
  h.ui("lane").value = "1";
  for (const frames of [480, 960, 480, 960, 480, 960]) await choose(h, frames)();
  assert.match(sound(h), /Bass · Render · 0\.02 s/);
  await lead();
  h.ui("lane").value = "0";
  h.ui("bar").onchange();
  assert.match(sound(h), /Lead · Render · 0\.02 s/);
});
// Digests take real time, not the page's.
async function until(done) { for (let i = 0; i < 3000 && !done(); i++) await new Promise(next => setTimeout(next, 1)); assert.ok(done()); }
function share(h) { h.ui("share-score").onclick(); h.score({type: "ready"}); }
// The partner offers a render of 0.02 s for the empty lead. The answer delivers it.
async function partnerOffers(h) {
  const bytes = media.wav(media.parse(wav(960), 150));
  const id = Buffer.from(await crypto.subtle.digest("SHA-256", bytes)).toString("hex");
  h.score({type: "offer", id, t: 0, lane: JSON.stringify([150, score.lane(score.empty(), 0)]), size: bytes.length});
  return () => h.score({type: "pcm", id, at: 0, data: Buffer.from(bytes).toString("base64")});
}
test("a render accepted from the partner is a later choice than a file that still loads", async () => {
  const h = await jam();
  share(h);
  const mine = choose(h, 480), deliver = await partnerOffers(h);
  h.ui("accept-wav").onclick();
  deliver();
  await until(() => /Render/.test(sound(h)));
  assert.match(sound(h), /Render · 0\.02 s/);
  await mine();
  assert.match(sound(h), /Render · 0\.02 s/);
});
test("a file chosen after the partner's render was accepted is the later choice, however slowly it loads", async () => {
  const h = await jam();
  share(h);
  const deliver = await partnerOffers(h);
  h.ui("accept-wav").onclick();
  const mine = choose(h, 480);
  deliver();
  await until(() => /Render/.test(sound(h)));
  await mine();
  assert.match(sound(h), /Render · 0\.01 s/);
});
test("an offer that no longer fits the notes does not cancel the own choice", async () => {
  const h = await jam();
  share(h);
  await partnerOffers(h);
  h.ui("steps").children[0].onclick();
  const mine = choose(h, 480);
  h.ui("accept-wav").onclick();
  assert.match(h.ui("score-note").textContent, /declined/);
  await mine();
  assert.match(sound(h), /Render · 0\.01 s/);
});
// Offers this player's own render of the lead and returns the partner's answer to it.
async function offerMine(h, frames) {
  await choose(h, frames)();
  const known = h.sent.length, news = () => h.sent.slice(known).find(p => p.type === "offer");
  h.ui("send-wav").onclick();
  await until(news);
  return type => h.score({type, id: news().id});
}
const pieces = h => h.sent.filter(p => p.type === "pcm").length;
test("a sound that was replaced before the partner accepted it does not go out", async () => {
  const h = await jam();
  share(h);
  const answer = await offerMine(h, 960);
  h.ui("clear-wav").onclick();
  answer("accept");
  await h.advance(500);
  assert.equal(pieces(h), 0);
  assert.match(h.ui("score-note").textContent, /replaced the sound/);
  // The partner's page gives up after a minute. Then the next sound can be offered.
  answer("decline");
  const next = await offerMine(h, 480);
  next("accept");
  await h.advance(500);
  assert.equal(pieces(h), 1);
});
test("replacing a sound stops the rest of its transfer", async () => {
  const h = await jam();
  share(h);
  const answer = await offerMine(h, 48000);
  answer("accept");
  await h.advance(60);
  const gone = pieces(h);
  assert.ok(gone > 0 && gone < 20);
  h.ui("clear-wav").onclick();
  await h.advance(5000);
  assert.equal(pieces(h), gone);
});
// Notes and sounds travel on a line that repeats what it was given. So they are handed over
// only while the link stands: until then they can be changed and withdrawn.
const handedOver = (h, from) => h.sent.slice(from).filter(p => ["score", "offer", "pcm"].includes(p.type));
test("notes changed and withdrawn while the line is down are never handed over", async () => {
  const h = await jam();
  share(h);
  await h.advance(100);
  await h.lose();
  const from = h.sent.length;
  h.ui("steps").children[0].onclick();
  await h.advance(500);
  h.ui("share-score").onclick();
  assert.match(h.ui("score-note").textContent, /Sharing ended/);
  await h.comeBack();
  await h.advance(2000);
  assert.deepEqual(handedOver(h, from), []);
});
test("notes changed while the line is down go out once it is back, in their last state", async () => {
  const h = await jam();
  share(h);
  await h.lose();
  const from = h.sent.length;
  for (const step of [0, 4, 4, 8]) { h.ui("steps").children[step].onclick(); await h.advance(100); }
  assert.deepEqual(handedOver(h, from), []);
  await h.comeBack();
  await h.advance(100);
  const lead = score.lane(handedOver(h, from).at(-1).state, 0);
  assert.deepEqual([0, 4, 8].map(step => lead[step].length), [1, 0, 1]);
});
test("a transfer rests while the line is down and is completed afterwards", async () => {
  const h = await jam();
  share(h);
  (await offerMine(h, 48000))("accept");
  await h.advance(60);
  await h.lose(100);
  const gone = pieces(h);
  await h.advance(5000);
  assert.equal(pieces(h), gone);
  await h.comeBack();
  await h.advance(5000);
  assert.equal(pieces(h), Math.ceil((48000 * 4 + 44) / 8192));
});
test("no sound is offered while the line is down", async () => {
  const h = await jam();
  share(h);
  await choose(h, 480)();
  await h.lose();
  const from = h.sent.length;
  h.ui("send-wav").onclick();
  await until(() => /Offer the sound again/.test(h.ui("score-note").textContent));
  await h.comeBack();
  await h.advance(500);
  assert.deepEqual(handedOver(h, from).filter(p => p.type !== "score"), []);
  await offerMine(h, 480);
});
test("a render that loops sounds once at a time, also when the partner's clock has jumped", async () => {
  for (const [guest, jump] of [[false, 0], [true, 3000], [true, -1000]]) {
    const h = await jam("bar", 150, guest);
    await choose(h, 48000 * 6.4)();
    await h.ui("run-score").onclick();
    await h.advance(7000);
    await h.lose();
    await h.advance(2300);
    h.sleep(jump);
    await h.comeBack();
    await h.advance(20000);
    const rounds = h.notes.filter(n => n.type === "render" && n.start <= h.now);
    assert.ok(rounds.length >= 5, rounds.length + " rounds");
    assert.equal((rounds.at(-1).start - h.anchor - jump) % 6400, 0);
    rounds.slice(1).forEach((round, i) => assert.ok(rounds[i].end <= round.start, i + " overlaps"));
  }
});
test("a loop that waits for bar 1 shows no step before it sounds, and a stop before the bar lets nothing begin", async () => {
  const marked = h => h.ui("steps").children.some(b => b.classList.contains("playing"));
  for (const early of [true, false]) {
    const h = await jam("bar", 150);
    await choose(h, 48000 * 6.4)();
    // Just past bar 1, where the marker would run along the visible steps.
    await h.advance(6500 - (h.now - h.anchor) % 6400);
    const from = h.now;
    await h.ui("run-score").onclick();
    assert.match(h.ui("score-note").textContent, /Waiting for bar 1/);
    await h.advance(500);
    assert.equal(h.heard("render", from).length, 0);
    assert.ok(!marked(h), "a step was shown while nothing sounded");
    if (early) await h.ui("run-score").onclick();
    // Into the first bar of the next round.
    await h.advance(6900 - (h.now - h.anchor) % 6400);
    assert.equal(h.heard("render", from).length, early ? 0 : 1);
    assert.equal(marked(h), !early);
  }
});
test("a render takes up the new count at once, at its own place, instead of falling silent for a round", async () => {
  for (const jump of [130, -130, 270, 3000]) {
    const h = await jam("bar", 150, true);
    await choose(h, 48000 * 6.4)();
    await h.ui("run-score").onclick();
    await h.advance(7000);
    await h.lose();
    h.sleep(jump);
    await h.comeBack();
    const back = h.now;
    await h.advance(20000);
    const parts = h.notes.filter(n => n.type === "render" && n.end > n.start && n.end > back && n.start <= h.now);
    parts.slice(1).forEach((part, i) => {
      const gap = part.start - parts[i].end;
      // What is planned ahead and one step, at most.
      assert.ok(gap >= 0 && gap <= 225, jump + ": " + gap + " ms without a sound");
    });
    // Every part plays what belongs there: its start less its place in the file is the first beat of a round.
    for (const part of parts.slice(1))
      assert.ok(Math.abs((((part.start - part.from - h.anchor - jump) % 6400) + 9600) % 6400 - 3200) <= 1, jump + ": " + part.start);
  }
});
test("a render survives the loss, and a loop started without the partner begins it with bar 1", async () => {
  for (const guest of [false, true]) {
    const h = await jam("bar", 150, guest);
    await choose(h, 48000 * 6.4)();
    h.ui("lane").value = "1";
    drawAll(h);
    await h.lose();
    await h.advance(1700);
    const from = h.now;
    await h.ui("run-score").onclick();
    await h.advance(5000);
    h.state("failed");
    await h.advance(9000);
    const rounds = h.heard("render", from), bass = h.heard("sine", from);
    assert.ok(rounds.length >= 1);
    for (const t of rounds) assert.equal((t - h.anchor) % 6400, 0);
    assert.equal(bass[0], rounds[0]);
    h.ui("lane").value = "0";
    h.ui("bar").onchange();
    assert.match(sound(h), /Lead · Render/);
  }
});

// A new path between the devices: reported by the browser on its own, or after a loss.
const changes = {
  "a new path": async (h, way) => { h.path(way); await h.settle(); },
  "a short loss": async (h, way) => { await h.lose(300); await h.advance(200); h.way = way; await h.comeBack(); }
};
for (const [what, change] of Object.entries(changes)) {
  test("answers at 12 ms do not speak for " + what + " with 80 ms", async () => {
    const h = await jam();
    h.way = 6;
    await h.advance(16000);
    assert.match(h.ui("timing").textContent, /Round trip (min )?12 ms/);
    await change(h, 40);
    assert.match(h.ui("timing").textContent, /Measuring/);
    await h.advance(1000);
    assert.match(h.ui("timing").textContent, /Round trip (min )?80 ms/);
  });
  test("an answer from before " + what + " counts no more, and the clock waits for three fresh ones", async () => {
    const h = await jam();
    h.keep = [];
    await h.advance(1700);
    await change(h, 10);
    await h.advance(1700);
    // Away and back again: neither the first path nor the one in between has a say.
    const last = h.sent.filter(p => p.type === "ping").at(-1).id;
    await change(h, 10);
    await h.advance(1000);
    const old = h.keep.filter(p => p.id <= last), fresh = h.keep.filter(p => p.id > last);
    assert.ok(old.length >= 2);
    for (const {answer} of old) answer();
    assert.match(h.ui("timing").textContent, /Measuring/);
    fresh[0].answer();
    fresh[1].answer();
    assert.match(h.ui("timing").textContent, /Measuring/);
    fresh[2].answer();
    assert.match(h.ui("timing").textContent, /Round trip/);
  });
  test("strikes around " + what + " keep their place, each once", async () => {
    for (const [mode, delay] of [["bar", 1600], ["live", 0]]) {
      const h = await jam(mode), from = h.now, expected = [], partner = [];
      for (let i = 0; i < 24; i++) {
        if (i === 8) await change(h, 40);
        expected.push(h.now);
        await h.strike();
        partner.push(h.now + delay);
        h.hit();
        await h.advance(90);
      }
      await h.advance(4000);
      const heard = h.heard("triangle", from).sort((a, b) => a - b);
      assert.equal(heard.length, 48, mode);
      assert.equal(h.pads().length, 24, mode);
      if (mode === "bar") assert.deepEqual(heard, [...expected, ...partner].sort((a, b) => a - b));
      // Live has no waiting room. A strike may wait for the clock, as it may for the line.
      else for (const at of partner) assert.ok(heard.filter(t => t >= at && t <= at + 500).length >= 2, String(at));
    }
  });
  test("the own loop and the metronome keep their beat through " + what + ", even when its first answers are uneven", async () => {
    for (const guest of [false, true]) {
      const h = await jam("bar", 150, guest);
      drawAll(h);
      await h.ui("run-score").onclick();
      h.ui("click").onclick();
      await h.advance(3000);
      const from = h.now, anchor = h.anchor;
      await change(h, 40);
      const back = h.now;
      Object.defineProperty(h, "slow", {get: () => h.now < back + 700 ? 180 : 0, configurable: true});
      await h.advance(12000);
      const notes = h.notes.filter(n => n.end > n.start && n.start >= from && n.start <= h.now);
      const clicks = notes.filter(n => n.type === "sine" && n.end - n.start < 60).map(n => n.start);
      const loop = notes.filter(n => !(n.type === "sine" && n.end - n.start < 60)).map(n => n.start);
      for (const [list, step] of [[clicks, 400], [loop, 200]]) {
        assert.ok(list.length >= 12000 / step - 1, guest + ": " + list.length);
        for (const t of list) {
          const off = ((t - anchor) % step + step) % step;
          assert.ok(Math.min(off, step - off) <= 10, guest + ", " + step + ": " + off + " at " + (t - back));
        }
      }
    }
  });
}
test("uneven first answers after a loss do not move the partner's strikes", async () => {
  for (const guest of [false, true]) for (const way of [10, 40]) {
    const h = await jam("bar", 150, guest);
    await h.advance(14000);
    await h.lose(1200);
    await h.advance(800);
    h.way = way;
    // A full queue empties: the way back takes 300 ms longer at first and is normal after three seconds.
    const back = h.now, struck = [];
    Object.defineProperty(h, "slow", {get: () => Math.max(0, 300 * (1 - (h.now - back) / 3000))});
    await h.comeBack();
    for (let i = 0; i < 60; i++) { await h.advance(170); struck.push(h.now); h.hit(); }
    await h.advance(4000);
    const heard = h.heard("triangle", struck[0]);
    assert.equal(heard.length, struck.length);
    const off = heard.map((t, i) => Math.abs(t - struck[i] - 1600));
    assert.ok(Math.max(...off) <= 10, guest + ", " + way + ": " + Math.max(...off) + " ms");
  }
});
test("a way that stays longer after a loss is accepted once it has been measured often enough", async () => {
  const h = await jam("bar", 150, true);
  await h.advance(8000);
  await h.lose();
  h.slow = 120;
  await h.comeBack();
  await h.advance(1000);
  const from = h.now;
  h.hit();
  await h.advance(20000);
  const later = h.now;
  h.hit();
  await h.advance(4000);
  // Sixty milliseconds: half of what the answers take longer. No one can tell that from a clock that moved.
  assert.deepEqual(h.heard("triangle", from), [from + 1600, later + 1660]);
});
test("a partner whose device slept through a short loss is heard in time again at once", async () => {
  for (const guest of [false, true]) for (const way of [10, 40]) {
    const h = await jam("bar", 150, guest);
    await h.advance(14000);
    await h.lose(1200);
    h.sleep(900);
    await h.advance(800);
    h.way = way;
    await h.comeBack();
    const struck = [];
    for (let i = 0; i < 6; i++) { struck.push(h.now); h.hit(); await h.advance(150); }
    await h.advance(4000);
    assert.deepEqual(h.heard("triangle", struck[0]), struck.map(t => t + 1600));
  }
});
// The return of the link is a limit: what was struck before it is over, however late it arrives.
test("a strike from before a loss that arrives only after the return stays silent, a new one sounds once", async () => {
  for (const [mode, delay] of [["live", 0], ["bar", 2000]]) for (const guest of [false, true]) {
    const h = await jam(mode, 120, guest);
    h.way = 6;
    await h.advance(550);
    const old = h.now;
    await h.advance(50);
    h.state("disconnected");
    await h.advance(100);
    h.state("connected");
    await h.advance(600);
    assert.match(h.ui("timing").textContent, /Round trip (min )?12 ms/);
    const from = h.now;
    for (const [id, struck] of [[12, old], [12, old], [13, from - 5], [13, from - 5]]) h.hit(struck, id);
    await h.strike();
    await h.advance(4000);
    assert.deepEqual(h.heard("triangle", from).sort((a, b) => a - b), [from, delay ? from - 5 + delay : from], mode);
  }
});
test("however shortly before the return a strike was made, it stays silent afterwards", async () => {
  for (const [mode, delay] of [["live", 0], ["bar", 2000]]) for (const before of [10, 100, 400, 1200, -10]) {
    const h = await jam(mode, 120);
    await h.lose(900);
    await h.advance(100);
    await h.comeBack();
    const back = h.now;
    await h.advance(200);
    const from = h.now;
    h.hit(back - before);
    await h.advance(4000);
    assert.deepEqual(h.heard("triangle", from), before > 0 ? [] : [delay ? back - before + delay : from], mode + ", " + before);
  }
});
test("a strike that is on its way while the path changes is no late one", async () => {
  for (const [mode, delay] of [["live", 0], ["bar", 1600]]) {
    const h = await jam(mode);
    await h.advance(2000);
    const struck = h.now;
    await h.advance(30);
    h.path(40);
    await h.advance(20);
    h.hit(struck);
    await h.advance(4000);
    const heard = h.heard("triangle", struck);
    assert.equal(heard.length, 1, mode);
    if (delay) assert.equal(heard[0], struck + delay);
  }
});
test("a strike that comes while the loss is still shown is not kept for later", async () => {
  const h = await jam();
  await h.lose(1200);
  h.sleep(900);
  await h.advance(800);
  await h.restore();
  const struck = h.now;
  h.hit();
  await h.advance(60);
  await h.comeBack();
  await h.advance(4000);
  assert.deepEqual(h.heard("triangle", struck), []);
});
test("strikes that wait for the clock are dropped by a pause, and the oldest beyond 32", async () => {
  const h = await jam();
  h.path(40);
  const from = h.now;
  h.hit();
  await h.advance(20);
  h.hide(true);
  h.hide(false);
  await h.advance(4000);
  assert.deepEqual(h.heard("triangle", from), []);
  h.keep = [];
  h.path();
  const struck = [];
  for (let i = 0; i < 40; i++) { struck.push(h.now); h.hit(); await h.advance(10); }
  const answers = h.keep;
  h.keep = null;
  for (const {answer} of answers) answer();
  await h.advance(4000);
  assert.deepEqual(h.heard("triangle", from), struck.slice(8).map(t => t + 1600));
});
test("a device whose own clock stood still while the page was hidden hears the partner in time", async () => {
  for (const guest of [false, true]) {
    const h = await jam("bar", 150, guest);
    await h.advance(14000);
    h.hide(true);
    await h.advance(700);
    h.sleep(-900);
    h.hide(false);
    const struck = [];
    for (let i = 0; i < 6; i++) { await h.advance(150); struck.push(h.now); h.hit(); }
    await h.advance(4000);
    assert.deepEqual(h.heard("triangle", struck[0]), struck.map(t => t + 1600));
  }
});
test("the metronome goes on without a hole or a double when the partner's clock has jumped", async () => {
  for (const jump of [8000, -8000, 130]) {
    const h = await jam("bar", 150, true);
    h.ui("click").onclick();
    await h.advance(12000);
    const from = h.now;
    await h.lose(700);
    h.sleep(jump);
    await h.advance(300);
    await h.comeBack();
    const back = h.now;
    await h.advance(6000);
    const clicks = h.heard("sine", from), gaps = clicks.slice(1).map((t, i) => t - clicks[i]);
    assert.ok(Math.max(...gaps, h.now - clicks.at(-1)) <= 800 && Math.min(...gaps) >= 200, jump + ": " + gaps);
    for (const t of clicks.filter(t => t > back + 1000)) assert.ok(((t - h.anchor - jump) % 400 + 400) % 400 <= 1, jump + ": " + t);
  }
});
test("while a new path is measured the metronome goes on, own pads go out, and the page says so", async () => {
  const h = await jam();
  h.ui("click").onclick();
  await h.advance(2000);
  h.keep = [];
  h.path();
  const from = h.now;
  assert.match(h.ui("timing").textContent, /Measuring the link. Your loop and your pads play on/);
  await h.advance(1900);
  assert.equal(h.ui("click").disabled, false);
  await h.strike();
  assert.equal(h.pads().length, 1);
  const clicks = h.heard("sine", from);
  assert.ok(clicks.length >= 4);
  assert.deepEqual(clicks.slice(1).map((t, i) => t - clicks[i]), clicks.slice(1).map(() => 400));
});
test("a new path is asked three times at once, so that its clock is there after a moment", async () => {
  const h = await jam();
  await h.advance(16000);
  h.path();
  await h.advance(200);
  assert.match(h.ui("timing").textContent, /Round trip/);
  // Then it is asked no more often than any other.
  const asked = h.sent.filter(p => p.type === "ping").length;
  await h.advance(12000);
  assert.ok(h.sent.filter(p => p.type === "ping").length - asked <= 10);
});
test("a new path says nothing about the microphone and changes nothing about it", async () => {
  for (const on of [false, true]) {
    const h = await jam();
    await h.tapMic();
    if (on) h.asked[0].grant();
    await h.settle();
    const said = h.status, handed = h.handed;
    h.path(40);
    await h.advance(2000);
    assert.equal(h.status, said);
    assert.equal(h.handed, handed);
    assert.equal(h.sending, on);
    assert.equal(h.asked.length, 1);
    if (on) continue;
    h.asked[0].grant();
    await h.settle();
    assert.equal(h.sending, true);
  }
});
test("a new path that stays silent is called unavailable, and pads play here only", async () => {
  const h = await jam();
  h.ui("click").onclick();
  h.path();
  h.cut();
  await h.advance(4000);
  assert.match(h.ui("timing").textContent, /Pads play locally/);
  assert.equal(h.ui("click").disabled, true);
  const sent = h.pads().length, heard = h.heard().length;
  await h.strike();
  await h.advance(10);
  assert.equal(h.pads().length, sent);
  assert.equal(h.heard().length, heard + 1);
});
test("a path reported after the end of the connection does nothing", async () => {
  const h = await jam();
  h.ui("leave").onclick();
  const said = h.status, count = h.sent.length;
  h.path(40);
  await h.advance(3000);
  assert.equal(h.status, said);
  assert.equal(h.sent.length, count);
});

// The way back can be longer than the way there: the estimate of the partner's clock is then off by
// half the difference. Strikes of a few milliseconds around the return fell on the wrong side of it.
for (const mode of ["bar", "live"]) for (const guest of [false, true]) for (const [there, back] of [[10, 30], [20, 20], [30, 10]]) {
  test(`${mode}, ${guest ? "guest" : "host"}, ${there}/${back} ms: only the strikes after the return sound, each once`, async () => {
    const h = await jam(mode, 150, guest);
    await h.lose();
    h.way = there;
    h.slow = back - there;
    await h.comeBack();
    const back0 = h.now;
    // Every packet comes twice. Each strike has its own pad, so the right ones are told by their pitch.
    const twice = (offset, key) => { const id = ++h.id; h.hit(back0 + offset, id, key); h.hit(back0 + offset, id, key); };
    twice(-25, 0);
    twice(-5, 1);
    await h.advance(5);
    twice(5, 2);
    await h.advance(20);
    twice(25, 3);
    await h.advance(3000);
    const sounded = h.notes.filter(n => n.type === "triangle" && n.end > n.start && n.start >= back0);
    const hz = midi => 440 * 2 ** ((midi - 69) / 12);
    assert.deepEqual(sounded.map(n => Math.round(n.pitch.value)), [52, 55].map(hz).map(Math.round));
    if (mode === "bar") for (const [i, struck] of [5, 25].entries())
      assert.ok(Math.abs(sounded[i].start - (back0 + struck + 1600)) <= Math.abs(there - back) / 2 + 1, `${sounded[i].start - back0}`);
  });
}

for (const mode of ["bar", "live"]) for (const name of ["suspended", "interrupted"]) {
  test(`${mode}: a strike that waits for the clock while the audio is ${name} is over afterwards`, async () => {
    const h = await jam(mode);
    h.path(40);
    h.hit();
    await h.call(50, name);
    const from = h.now;
    await h.advance(3000);
    assert.deepEqual(h.heard(), []);
    // One struck during the interruption that arrives after it is as old, a new one sounds once.
    h.hit(from - 20);
    h.hit();
    await h.advance(3000);
    assert.equal(h.heard().length, 1);
  });
}
