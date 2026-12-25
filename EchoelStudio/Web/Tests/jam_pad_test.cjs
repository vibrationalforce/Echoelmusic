"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../WorldJam/WorldJamClient/jam.js"), "utf8");

// The real pad and lifecycle handlers run against a silent, manually resumed
// audio context. No output device, timer delay or network is needed.
function pads() {
  const events = {}, elements = new Map(), sent = [];
  let starts = 0, resumes = 0, release, fail;
  const waiting = new Promise((ok, error) => { release = ok; fail = error; });
  const button = {dataset: {key:"1"}};
  const get = id => {
    if (!elements.has(id)) elements.set(id, {
      addEventListener() {}, setAttribute() {}, pause() {}, querySelectorAll: () => [button]
    });
    return elements.get(id);
  };
  class SilentContext {
    state = "suspended";
    currentTime = 0;
    async resume() { resumes++; await waiting; this.state = "running"; }
    async close() { this.state = "closed"; }
    createOscillator() {
      return {frequency: {}, connect: target => target, start() { starts++; }, stop() {}};
    }
    createGain() {
      return {connect() {}, gain: {setValueAtTime() {}, linearRampToValueAtTime() {}, exponentialRampToValueAtTime() {}}};
    }
  }
  const listen = (name, fn) => { events[name] = fn; };
  const window = {AudioContext:SilentContext, addEventListener:listen};
  const document = {hidden:false, addEventListener:listen, getElementById:get};
  const fixture = "\nwindow.connect = owner => { session = owner; };\n})();";
  vm.runInNewContext(source.replace(/\n\}\)\(\);\s*$/, fixture), {
    window, document, performance:{now: () => 10}, setTimeout, clearTimeout, clearInterval,
    studioTogether: () => ({detach() {}}), echoelResonance: () => ({disconnect() {}})
  });
  const flush = () => new Promise(resolve => setImmediate(resolve));
  return {
    connect() {
      window.connect({
        nextPad:0, pc:{close() {}}, probes:Array(3).fill({at:10, rtt:1}),
        channel:{readyState:"open", bufferedAmount:0, send(data) { sent.push(JSON.parse(data)); }, close() {}}
      });
    },
    press() { button.onpointerdown({button:0, preventDefault() {}}); },
    click(detail = 0) { button.onclick({detail}); },
    leave() { get("leave").onclick(); },
    event(name) { events[name](); },
    hidden(value) { document.hidden = value; events.visibilitychange(); },
    async resume() { release(); await flush(); },
    async reject() { fail(Error("old request")); await flush(); },
    get status() { return get("status").textContent; },
    get counts() { return [starts, sent.length]; },
    get resumes() { return resumes; }
  };
}

for (const [interrupt, action] of [
  ["leave", h => h.leave()],
  ["shield then foreground", h => { h.event("echoelShield"); h.event("echoelActive"); }],
  ["inactive then foreground", h => { h.event("echoelInactive"); h.event("echoelActive"); }],
  ["hide then show", h => { h.hidden(true); h.hidden(false); }],
  ["page exit", h => h.event("pagehide")]
]) {
  test("a delayed pad is cancelled on " + interrupt, async () => {
    const h = pads();
    h.connect();
    h.press();
    assert.equal(h.resumes, 1);
    action(h);
    await h.resume();
    assert.deepEqual(h.counts, [0, 0]);
  });
}

test("no link is needed to retire a local keyboard strike during a shield", async () => {
  const h = pads();
  h.click();
  h.event("echoelShield");
  h.event("echoelActive");
  await h.resume();
  assert.deepEqual(h.counts, [0, 0]);
  h.click();
  assert.deepEqual(h.counts, [1, 0]);
});

test("a late resume error cannot replace the exit status", async () => {
  const h = pads();
  h.connect();
  h.press();
  h.leave();
  const status = h.status;
  await h.reject();
  assert.equal(h.status, status);
});

test("active audio errors still reach the player", async () => {
  const h = pads();
  h.press();
  await h.reject();
  assert.equal(h.status, "old request");
});

test("inactive contacts cannot wake audio even when the link is retained", async () => {
  const h = pads();
  h.connect();
  h.event("echoelInactive");
  h.press();
  h.click();
  await h.resume();
  assert.equal(h.resumes, 0);
  assert.deepEqual(h.counts, [0, 0]);
  h.event("echoelActive");
  h.press();
  await h.resume();
  assert.deepEqual(h.counts, [1, 1]);
});

test("a fresh contact while resuming survives but never replays the old one", async () => {
  const h = pads();
  h.connect();
  h.press();
  h.hidden(true);
  h.hidden(false);
  h.click();
  await h.resume();
  assert.deepEqual(h.counts, [1, 1]);
});

test("two live contacts and keyboard activation play once each", async () => {
  const h = pads();
  h.connect();
  h.press();
  h.press();
  h.click(1); // The synthetic click from a pointer is already covered by pointerdown.
  await h.resume();
  assert.deepEqual(h.counts, [2, 2]);
  h.click();
  assert.deepEqual(h.counts, [3, 3]);
});
