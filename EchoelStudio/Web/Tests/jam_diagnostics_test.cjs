const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const client = path.join(__dirname, "../WorldJam/WorldJamClient");
const source = fs.readFileSync(path.join(client, "jam.js"), "utf8");
const html = fs.readFileSync(path.join(client, "index.html"), "utf8");
const hook = /\n\}\)\(\);\s*$/;
assert.match(source, hook);
for (const id of ["link-diagnostics", "link-route", "link-audio"]) assert.ok(html.includes('id="' + id + '"'));

function makeHarness() {
  const elements = new Map(), timers = new Map(), documentListeners = {};
  let sequence = 0, calls = 0;
  let reader = () => Promise.resolve(new Map());
  const get = id => {
    if (!elements.has(id)) elements.set(id, {
      open: false, hidden: true, textContent: "", events: {},
      querySelectorAll: () => [], addEventListener(type, cb) { this.events[type] = cb; },
    });
    return elements.get(id);
  };
  const doc = {hidden: false, getElementById: get, addEventListener: (type, cb) => { documentListeners[type] = cb; }};
  const pc = {connectionState:"connected", getStats() { ++calls; return reader(); }};
  const window = {addEventListener() {}};
  vm.runInNewContext(source.replace(hook, "\nwindow.fixtureLink = s => { session = s; refreshDiagnostics(); };\n})();"), {
    window, performance, document: doc, studioTogether: () => ({}), echoelResonance: () => ({}),
    setTimeout(cb, ms) { assert.equal(ms, 1000); timers.set(++sequence, cb); return sequence; },
    clearTimeout(id) { timers.delete(id); },
  });
  const flush = async () => { await Promise.resolve(); await Promise.resolve(); };
  const panel = get("link-diagnostics");
  return {
    connect() { window.fixtureLink({pc}); },
    disconnect() { window.fixtureLink(null); },
    setReport(fn) { reader = fn; },
    async open(state = true) { panel.open = state; panel.events.toggle(); await flush(); },
    async visible(state) { doc.hidden = !state; documentListeners.visibilitychange(); await flush(); },
    async tick() {
      assert.equal(timers.size, 1);
      const [id, cb] = timers.entries().next().value;
      timers.delete(id);
      cb();
      await flush();
    },
    flush, panel, route: get("link-route"), audio: get("link-audio"),
    get calls() { return calls; }, get timers() { return timers.size; },
  };
}

function report(options = {}) {
  const {pair = "path1", type = "host", timestamp = 1000, jitter = 0.02,
    delay = 0.10, emitted = 100, lost = 2, concealed = 20, media = true, id = "stream1"} = options;
  return new Map([
    ["transport", {type:"transport", selectedCandidatePairId:pair}],
    [pair, {id:pair, localCandidateId:"local", remoteCandidateId:"remote"}],
    ["local", {candidateType:type, address:"203.0.113.250", port:9233}],
    ["remote", {candidateType:"srflx", address:"198.51.100.250", port:4321}],
    ...(media ? [[id, {id, type:"inbound-rtp", kind:"audio", packetsReceived:100, transportId:"transport",
      timestamp, jitter, jitterBufferDelay:delay, jitterBufferEmittedCount:emitted, packetsLost:lost,
      concealedSamples:concealed}]] : []),
  ]);
}

test("closed diagnostics are opt-in, and rendering an ICE path does not display addresses", async () => {
  const h = makeHarness();
  assert.ok(h.panel.hidden);
  h.connect();
  assert.ok(!h.panel.hidden);
  assert.equal(h.calls, 0);
  h.setReport(async () => report({media:false}));
  await h.open();
  assert.match(h.route.textContent, /direct/);
  assert.match(h.audio.textContent, /no measured audio/);
  const output = h.route.textContent + h.audio.textContent;
  assert.doesNotMatch(output, /203\.0\.113\.250|198\.51\.100\.250|9233|4321/);
  await h.open(false);
  assert.equal(h.timers, 0);
  assert.match(h.audio.textContent, /waiting/);
});

test("inbound media deltas and mean buffer delay never use a start-to-now counter", async () => {
  const h = makeHarness();
  h.connect();
  h.setReport(async () => report());
  await h.open();
  assert.match(h.audio.textContent, /RTP jitter 20 ms/);
  assert.match(h.audio.textContent, /mean buffer delay unavailable/);
  h.setReport(async () => report({timestamp:2000, delay:.30, emitted:200, lost:5, concealed:68}));
  await h.tick();
  assert.match(h.audio.textContent, /mean buffer delay 2 ms · packets lost 3 · samples concealed 48/);
  h.setReport(async () => report({timestamp:3000, delay:.30, emitted:200, lost:5, concealed:68}));
  await h.tick();
  assert.match(h.audio.textContent, /mean buffer delay unavailable · packets lost 0 · samples concealed 0/);
});

test("RTC counter resets, routes, streams, and sampling gaps invalidate deltas", async () => {
  const h = makeHarness();
  h.connect();
  h.setReport(async () => report());
  await h.open();
  for (const next of [
    {timestamp:2000, delay:.05, emitted:40, lost:0, concealed:0},
    {timestamp:3000, pair:"path2", type:"relay"},
    {timestamp:4000, pair:"path2", type:"relay", id:"stream2"},
    {timestamp:9500, pair:"path2", type:"relay", id:"stream2"},
  ]) {
    h.setReport(async () => report(next));
    await h.tick();
    assert.match(h.audio.textContent, /mean buffer delay unavailable · packets lost unavailable · samples concealed unavailable/);
    if (next.type === "relay") assert.match(h.route.textContent, /relayed \(TURN\)/);
  }
});

test("missing WebRTC metrics and unrecognized path stay unavailable", async () => {
  const h = makeHarness();
  h.connect();
  h.setReport(async () => new Map());
  await h.open();
  assert.match(h.route.textContent, /unavailable/);
  assert.match(h.audio.textContent, /no measured audio/);
  const withoutMetrics = report({timestamp:2000, type:"unknown"});
  const audio = withoutMetrics.get("stream1");
  for (const key of ["jitter", "packetsLost", "concealedSamples", "jitterBufferDelay", "jitterBufferEmittedCount"]) delete audio[key];
  h.setReport(async () => withoutMetrics);
  await h.tick();
  assert.match(h.route.textContent, /unavailable/);
  assert.match(h.audio.textContent, /RTP jitter unavailable · mean buffer delay unavailable · packets lost unavailable · samples concealed unavailable/);
});

test("background and disconnect invalidate in-flight results and prevent parallel polling", async () => {
  const h = makeHarness();
  h.connect();
  let resolve;
  h.setReport(() => new Promise(done => { resolve = done; }));
  await h.open();
  await h.visible(true);
  assert.equal(h.calls, 1);
  assert.equal(h.timers, 0);
  await h.visible(false);
  resolve(report());
  await h.flush();
  assert.equal(h.timers, 0);
  assert.match(h.audio.textContent, /waiting/);
  h.setReport(async () => report());
  await h.visible(true);
  assert.equal(h.calls, 2);
  assert.match(h.audio.textContent, /mean buffer delay unavailable/);
  h.disconnect();
  assert.ok(h.panel.hidden && !h.panel.open);
  assert.match(h.audio.textContent, /waiting/);
  assert.equal(h.timers, 0);
});

test("unsupported statistics are nonfatal and do not keep polling", async () => {
  const h = makeHarness();
  h.connect();
  h.setReport(async () => { throw Error("Browser doesn't implement WebRTC statistics"); });
  await h.open();
  assert.match(h.audio.textContent, /unavailable in this browser/);
  assert.equal(h.timers, 0);
});

for (const [condition, omit] of [
  ["missing path", stats => stats.delete("path1")],
  ["missing stream identifier", stats => delete stats.get("stream1").id],
  ["missing candidate pair identifier", stats => delete stats.get("path1").id],
  ["blank stream identifier", stats => { stats.get("stream1").id = " "; }],
  ["text in the time field", stats => { stats.get("stream1").timestamp = String(stats.get("stream1").timestamp); }],
]) {
  test("diagnostic deltas require a consistent path, stream and numeric time: " + condition, async () => {
    const h = makeHarness();
    h.connect();
    for (let i = 1; i <= 5; i++) {
      const current = report({timestamp: i * 1000, delay: i * .2, emitted: i * 100,
                              lost: 3 * i, concealed: 48 * i});
      if (i === 2 || i === 3) omit(current);
      h.setReport(async () => current);
      if (i === 1) await h.open();
      else await h.tick();
      assert.match(h.audio.textContent, /RTP jitter 20 ms/);
      if (i === 5) {
        assert.match(h.audio.textContent, /mean buffer delay 2 ms · packets lost 3 · samples concealed 48/);
      } else {
        assert.match(h.audio.textContent, /mean buffer delay unavailable · packets lost unavailable · samples concealed unavailable/);
      }
    }
    h.disconnect();
    assert.equal(h.timers, 0);
  });
}
