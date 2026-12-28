"use strict";

(() => {
  const ui = id => document.getElementById(id);
  const pitches = [48, 50, 52, 55, 57, 60, 62, 64];
  const now = () => performance.now();
  const status = message => { ui("status").textContent = message; };
  let context = null;
  let session = null;
  let busy = false;
  let padGeneration = 0;
  let shielded = false, inactive = false, generation = 0;
  const canShare = () => !shielded && !inactive && !document.hidden;
  function showQuality(message) {
    const node = ui("quality");
    if (node.textContent !== message) node.textContent = message;
  }
  const voices = new Set();
  const diagnostics = ui("link-diagnostics");
  let diagnosticRun = null;

  async function enableAudio() {
    if (!context || context.state === "closed") {
      const Context = window.AudioContext || window.webkitAudioContext;
      if (!Context) throw new Error("This browser cannot play Web Audio.");
      context = new Context({latencyHint: "interactive"});
    }
    if (context.state !== "running") {
      let timer;
      try {
        await Promise.race([context.resume(), new Promise((_,reject) => {
          timer = setTimeout(() => reject(Error("Audio could not start. Check the output or render a WAV offline.")),3500);
        })]);
      } finally { clearTimeout(timer); }
    }
    if (context.state !== "running") throw new Error("Enable audio in this browser and try again.");
  }

  function tone(frequency, start, click = false) {
    if (context?.state !== "running" || voices.size >= 64) return;
    const oscillator = context.createOscillator();
    const envelope = context.createGain();
    const end = start + (click ? 0.045 : 0.23);
    oscillator.type = click ? "sine" : "triangle";
    oscillator.frequency.value = frequency;
    envelope.gain.setValueAtTime(0, start);
    envelope.gain.linearRampToValueAtTime(click ? 0.055 : 0.10, start + 0.006);
    envelope.gain.exponentialRampToValueAtTime(0.0001, end);
    oscillator.connect(envelope).connect(context.destination);
    voices.add(oscillator);
    oscillator.onended = () => {
      voices.delete(oscillator);
      oscillator.disconnect();
      envelope.disconnect();
    };
    oscillator.start(start);
    oscillator.stop(end);
  }

  function pitch(key, start) {
    tone(440 * 2 ** ((pitches[key] - 69) / 12), start);
  }

  function send(s, packet) {
    if (s.channel?.readyState === "open" && s.channel.bufferedAmount < 65536) {
      s.channel.send(JSON.stringify(packet));
      return true;
    }
    return false;
  }

  // Four timestamps per probe, measured on monotonic clocks in milliseconds.
  // Use several of the shortest round trips. One lucky but asymmetric probe
  // should not move the beat for everyone. A fixed path asymmetry is unknowable.
  function median(values) {
    values.sort((a, b) => a - b);
    const mid = values.length >> 1;
    return values.length % 2 ? values[mid] : (values[mid - 1] + values[mid]) / 2;
  }
  function clock(s) {
    const time = now(), latest = s.probes.at(-1);
    if (s.padsPaused || !latest || latest.at > time || time - latest.at > 5000) return null;
    // Resonance and the score may read this many times between probes.
    let fit = s.clockFit;
    if (!fit || fit.latest !== latest || time > fit.until) {
      const fresh = s.probes.filter(p => time >= p.at && time - p.at <= 15000);
      if (fresh.length < 3) return null;
      const until = fresh[0].at + 15000;
      fresh.sort((a, b) => a.rtt - b.rtt);
      const best = fresh[0], subset = fresh.slice(0, Math.max(3, Math.ceil(fresh.length * 0.6)));
      // Discard implausible drift rates and short, noisy baselines. Only
      // extrapolate an offset for the current time, never across sessions.
      const slopes = [];
      const stamp = p => p.middle ?? p.at;
      for (let i = 1; i < subset.length; i++) {
        for (let j = 0; j < i; j++) {
          const a = subset[i], b = subset[j], dt = stamp(a) - stamp(b);
          if (Math.abs(dt) < 3000) continue;
          const slope = (a.offset - b.offset) / dt;
          if (Math.abs(slope) <= 0.0003) slopes.push(slope);
        }
      }
      const rate = slopes.length >= 3 ? median(slopes) : 0;
      const offset = median(subset.map(p => p.offset + rate * (latest.at - stamp(p))));
      const p90 = fresh[Math.ceil(fresh.length * 0.9) - 1].rtt;
      fit = s.clockFit = {latest, until, offset, rate, best, p90};
    }
    const offset = fit.offset + fit.rate * (time - latest.at);
    // Estimate, not a guarantee. Include departure from the minimum-RTT
    // midpoint instead of showing the midpoint's error for a different fit.
    return {offset, at: latest.at, rtt: fit.best.rtt, p90: fit.p90,
      uncertainty: fit.best.rtt / 2 + Math.abs(offset - fit.best.offset)};
  }

  // Map a performance.now() deadline to the audio output timeline. Some
  // browsers lack timestamps or report zeros while starting. Never add the
  // latency estimates again; an output timestamp already includes the path.
  function outputLeadMs(time) {
    try {
      if (context?.state !== "running" || !context.getOutputTimestamp) return 0;
      const {performanceTime, contextTime} = context.getOutputTimestamp();
      const age = time - performanceTime;
      const lead = (context.currentTime - contextTime) * 1000 - age;
      return Number.isFinite(performanceTime) && Number.isFinite(contextTime) &&
        performanceTime > 0 && contextTime > 0 && age >= -2 && age <= 100 && lead >= 0 && lead <= 300 ? lead : 0;
    } catch { return 0; }
  }

  const padDelay = s => s.mode === "live" ? 0 : (s.mode === "beat" ? 60000 : 240000) / s.bpm;

  function probe(s) {
    const t0 = now();
    s.pending.set(++s.serial, t0);
    for (const [id, at] of s.pending) if (t0 - at > 4000) s.pending.delete(id);
    send(s, {type: "ping", id: s.serial});
  }

  function updateTiming(s) {
    const best = clock(s);
    if (!best) {
      ui("timing").textContent = "Measuring the link. Pads play locally while the clock is unavailable.";
      ui("click").disabled = true;
      if (s.ready && ui("status").textContent === s.readyText) {
        status("Measuring again. Pads play locally until timing returns.");
      }
      s.ready = false;
      return;
    }
    if (!s.ready) {
      const when = s.mode === "bar" ? "one bar later" : s.mode === "beat" ? "one beat later" : "on arrival";
      s.readyText = "Link ready. Your partner’s pads play " + when + ".";
      status(s.readyText);
      s.ready = true;
    }
    const delay = padDelay(s), unit = s.mode === "beat" ? "beat" : "bar";
    // Conservative hint only. The round trip is observable, the one-way
    // delay is not. Never shift the musical grid automatically during a take.
    const time = now(), lead = outputLeadMs(time);
    const tight = delay && (best.p90 + lead + 12 >= delay || time - s.lastLateAt < 15000);
    ui("timing").textContent = "Round trip min " + Math.round(best.rtt) + " ms · p90 " + Math.round(best.p90) +
      " ms · clock estimate ±" + Math.ceil(best.uncertainty) +
      " ms · " + (delay ? "pad delay 1 " + unit + " (" + Math.round(delay) + " ms at " + s.bpm + " BPM)" +
      (lead ? " · audio output clock" : " · audio graph clock") +
      (tight ? " · limited margin, " + (s.mode === "beat" ? "try one bar on reconnection" : "watch for late notes") : "") :
      "live pads on arrival") + " · late notes skipped " + s.late + ". Microphone audio follows the network.";
    ui("click").disabled = s.hostAnchor === null;
  }

  function readDiagnostics(report) {
    // Read only coarse RTC metrics. Never retain the RTC report, candidate addresses or credentials.
    const all = [...report.values()];
    const audio = all.filter(item => item.type === "inbound-rtp" && item.kind === "audio" && item.packetsReceived > 0);
    const inbound = audio.length === 1 ? audio[0] : null;
    const transports = all.filter(item => item.type === "transport" && item.selectedCandidatePairId);
    const transport = inbound?.transportId ? report.get(inbound.transportId) : transports.length === 1 ? transports[0] : null;
    const pair = transport?.selectedCandidatePairId ? report.get(transport.selectedCandidatePairId) : null;
    const types = pair ? [pair.localCandidateId, pair.remoteCandidateId].map(id => report.get(id)?.candidateType) : [];
    const route = types.includes("relay") ? "relayed (TURN)" :
      types.length === 2 && types.every(type => ["host", "srflx", "prflx"].includes(type)) ? "direct" : "unavailable";
    if (!inbound) return {route, audio: null};
    const {id, timestamp, jitter, jitterBufferDelay, jitterBufferEmittedCount, packetsLost, concealedSamples} = inbound;
    return {route, audio: {id, pair: pair?.id, timestamp, jitter, jitterBufferDelay, jitterBufferEmittedCount,
      packetsLost, concealedSamples}};
  }

  function showDiagnostics({route, audio}, prior) {
    const timing = seconds => Number.isFinite(seconds) && seconds > 0 ?
      (seconds * 1000).toFixed(1) + " ms" : "unavailable";
    ui("link-local").textContent = "Local playback · Web Audio base " + timing(context?.baseLatency) +
      " · output estimate " + timing(context?.outputLatency) +
      (session?.targeted ? " · receiver buffer target 16 ms." : " · browser-managed receiver buffer.");
    ui("link-route").textContent = "Connection path: " + route + ".";
    if (!audio) {
      ui("link-audio").textContent = "Incoming microphone: no measured audio.";
      return;
    }
    const metric = (n, unit = "") => Number.isFinite(n) && n >= 0 ? Math.round(n) + unit : "unavailable";
    const interval = audio.timestamp - prior?.timestamp;
    // Counters belong to one stream and one path. Warm up on a new stream, path or sampling gap.
    // Two missing identifiers cannot establish continuity across measurements.
    const validID = id => typeof id === "string" && id.trim().length > 0;
    const same = prior && validID(audio.id) && audio.id === prior.id &&
      validID(audio.pair) && audio.pair === prior.pair &&
      Number.isFinite(audio.timestamp) && Number.isFinite(prior.timestamp) &&
      interval > 0 && interval <= 5000;
    const delta = name => same && Number.isFinite(audio[name]) && Number.isFinite(prior[name]) &&
      audio[name] >= prior[name] ? audio[name] - prior[name] : NaN;
    const emitted = delta("jitterBufferEmittedCount");
    const buffer = emitted > 0 ? 1000 * delta("jitterBufferDelay") / emitted : NaN;
    ui("link-audio").textContent = "Incoming microphone · RTP jitter " + metric(1000 * audio.jitter, " ms") +
      " · mean buffer delay " + metric(buffer, " ms") + " · packets lost " + metric(delta("packetsLost")) +
      " · samples concealed " + metric(delta("concealedSamples")) + " (changes since the last measurement).";
  }

  function refreshDiagnostics() {
    const s = session;
    const connected = s?.pc.connectionState === "connected";
    diagnostics.hidden = !connected;
    if (!connected) diagnostics.open = false;
    const visible = () => s && session === s && s.pc.connectionState === "connected" && diagnostics.open && !document.hidden;
    if (!visible()) {
      if (diagnosticRun) clearTimeout(diagnosticRun.timer);
      diagnosticRun = null;
      ui("link-route").textContent = "Connection path: waiting for measurements.";
      ui("link-audio").textContent = "Incoming microphone: waiting for measurements.";
      return;
    }
    if (diagnosticRun) return;
    const run = {prior: null, timer: null};
    diagnosticRun = run;
    const active = () => diagnosticRun === run && visible();
    async function sample() {
      if (!active()) return;
      try {
        const report = await s.pc.getStats();
        if (!active()) return;
        const reading = readDiagnostics(report);
        showDiagnostics(reading, run.prior);
        run.prior = reading.audio;
      } catch {
        if (!active()) return;
        ui("link-route").textContent = "Connection path: unavailable.";
        ui("link-audio").textContent = "Incoming microphone statistics are unavailable in this browser.";
        run.prior = null;
        return;
      }
      run.timer = setTimeout(sample, 1000);
    }
    void sample();
  }

  function scheduleClick(s) {
    if (!canShare()) return;
    const best = clock(s);
    if (!s.click || !best || s.hostAnchor === null || context?.state !== "running") return;
    const current = now();
    const anchor = s.hostAnchor - (s.host ? 0 : best.offset);
    const beat = 60000 / s.bpm;
    const lead = outputLeadMs(current);
    const index = Math.max(0, Math.ceil((current + lead + 4 - anchor) / beat));
    const at = anchor + index * beat;
    if (index <= s.lastClick || at > current + lead + 160) return;
    tone(index % 4 === 0 ? 1320 : 880, context.currentTime + (at - current - lead) / 1000, true);
    s.lastClick = index;
  }

  function receive(s, raw) {
    if (session !== s || typeof raw !== "string" || raw.length > 512) return;
    const arrival = now();
    if (arrival - s.windowStart >= 1000) { s.windowStart = arrival; s.messages = 0; }
    if (++s.messages > 100) return;
    let m;
    try { m = JSON.parse(raw); } catch { return; }
    if (!m || typeof m !== "object") return;
    if (m.type === "ping" && Number.isSafeInteger(m.id)) {
      send(s, {type: "pong", id: m.id, t1: arrival, t2: now(), anchor: s.host ? s.hostAnchor : null});
    } else if (m.type === "pong" && s.pending.has(m.id)) {
      const t0 = s.pending.get(m.id);
      s.pending.delete(m.id);
      if (![m.t1, m.t2].every(Number.isFinite) || m.t1 < 0 || m.t2 < m.t1 || m.t2 > Number.MAX_SAFE_INTEGER) return;
      const rtt = (arrival - t0) - (m.t2 - m.t1);
      if (rtt < -1 || arrival < t0 || arrival - t0 > 4000) return;
      if (s.probes.length && arrival - s.probes.at(-1).at > 5000) s.probes.length = 0;
      s.probes.push({at: arrival, middle: (t0 + arrival) / 2,
        rtt: Math.max(0, rtt), offset: (m.t1 - t0 + m.t2 - arrival) / 2});
      if (s.probes.length > 12) s.probes.shift();
      if (!s.host && Number.isFinite(m.anchor) && m.anchor >= 0 && m.anchor <= m.t2 + 500) s.hostAnchor = m.anchor;
      updateTiming(s);
    } else if (m.type === "pad" && Number.isInteger(m.key) && m.key >= 0 && m.key < pitches.length &&
               Number.isFinite(m.at) && Number.isSafeInteger(m.id) && m.id > 0) {
      // Unordered delivery keeps the next strike moving if a packet disappears.
      if (m.id <= s.lastPad - 128 || s.seenPads.has(m.id)) return;
      s.lastPad = Math.max(s.lastPad, m.id);
      s.seenPads.add(m.id);
      for (const id of s.seenPads) if (id <= s.lastPad - 128) s.seenPads.delete(id);
      const best = clock(s);
      if (!best || context?.state !== "running") return;
      const bar = 240000 / s.bpm;
      // Keep deduplication above this guard. A delayed or repeated packet
      // must not bring a strike from before the interruption back to life.
      const playedAt = m.at - best.offset;
      if (!canShare() || playedAt < (s.padsFrom ?? -Infinity)) return;
      if (s.mode === "live" && arrival - playedAt <= bar && playedAt <= arrival + best.rtt / 2 + 25) {
        pitch(m.key, context.currentTime);
        return;
      }
      const delay = padDelay(s), ahead = playedAt + delay - arrival - outputLeadMs(arrival);
      if (!delay || ahead < 12 || playedAt > arrival + best.rtt / 2 + 25) {
        if (delay && ahead < 12) s.lastLateAt = arrival;
        s.late++;
        updateTiming(s);
        return;
      }
      pitch(m.key, context.currentTime + ahead / 1000);
    }
  }

  const studio = studioTogether({
    ui, enableAudio, audio: () => context,
    link() {
      const s = session, best = s && clock(s);
      return {connected: !!s, leadMs: best ? outputLeadMs(now()) : 0, anchor: best && s.hostAnchor !== null ?
        s.hostAnchor - (s.host ? 0 : best.offset) : null};
    }
  });

  // Only public timing leaves the Jam owner. The guide has no channel or send callback.
  const guideClock = () => {
    const s = session;
    if (!s) return {linked: busy};
    const best = clock(s);
    if (busy || s.stream || s.micBusy || s.channel?.readyState !== "open" ||
        s.pc.connectionState !== "connected" || !best || best.rtt > 500 ||
        now() - best.at > 15000 || !Number.isFinite(s.hostAnchor)) return {linked: true};
    return {linked: true, bpm: s.bpm, anchor: s.hostAnchor - (s.host ? 0 : best.offset)};
  };
  const wave = echoelResonance(guideClock);
  if (typeof attachFlow === "function" && typeof createEchoWorlds === "function") {
    try { attachFlow(guideClock, createEchoWorlds); }
    catch { if (ui("flow-hint")) ui("flow-hint").textContent = "Grafik nicht verfügbar."; }
  }

  function wireChannel(s, channel) {
    if (session !== s) { channel.close(); return; }
    if (channel.label === JamSync.label) {
      if (s.score || !channel.ordered || channel.maxRetransmits !== null ||
          channel.maxPacketLifeTime !== null) { channel.close(); return; }
      s.score = channel;
      studio.attach(channel, () => s.quality?.bulkDelay() ?? 12);
      return;
    }
    if (s.channel || channel.label !== "echoel-jam-v1") { channel.close(); return; }
    s.channel = channel;
    channel.onmessage = event => receive(s, event.data);
    channel.onclose = () => { if (session === s) end("Your partner disconnected. Create a new invitation to rejoin."); };
    channel.onopen = () => {
      if (session !== s) return;
      if (s.host) s.hostAnchor = now() + 300;
      ui("incoming").value = "";
      ui("outgoing").value = "";
      ui("outbox").hidden = true;
      ui("incoming").disabled = true;
      ui("accept").disabled = true;
      ui("mic").disabled = !navigator.mediaDevices?.getUserMedia;
      status("Connected. Pads play locally. Waiting for the link timing.");
      probe(s);
      s.timer = setInterval(() => {
        if (canShare() && now() - s.lastProbe >= (s.probes.length < 4 ? 200 : 1500)) {
          s.lastProbe = now();
          probe(s);
          updateTiming(s);
        }
        scheduleClick(s);
      }, 50);
    };
  }

  function iceConfig() {
    if (ui("route").value === "local") return {iceServers: []};
    if (ui("route").value === "internet") return {iceServers: [{urls: "stun:stun.l.google.com:19302"}]};
    const urls = ui("relay").value.trim();
    if (!/^turns?:[^\s/@#]+(?:\?transport=(?:udp|tcp))?$/i.test(urls) || !ui("user").value || !ui("pass").value)
      throw new Error("Enter a TURN server URL, username and credential.");
    return {iceTransportPolicy: "relay", iceServers: [{urls, username: ui("user").value, credential: ui("pass").value}]};
  }

  function begin(host, bpm, mode) {
    if (!window.RTCPeerConnection) throw new Error("WebRTC is unavailable. Open World Jam in a supported browser.");
    const pc = new RTCPeerConnection(iceConfig());
    const s = {pc, host, bpm, mode, seenPads: new Set(), probes: [], pending: new Map(), serial: 0, lastProbe: 0, nextPad: 0,
               lastPad: 0, lastClick: -1, hostAnchor: null, late: 0, windowStart: now(), messages: 0};
    studio.tempoChanged();
    session = s;
    ui("setup").disabled = true;
    ui("host").disabled = true;
    ui("leave").hidden = false;
    pc.onconnectionstatechange = () => {
      if (session !== s) return;
      refreshDiagnostics();
      if (pc.connectionState === "failed") end("Connection failed. Try a TURN relay on both devices, then exchange fresh codes.");
      if (pc.connectionState === "disconnected") status("Link interrupted. Reconnecting…");
      if (pc.connectionState === "connected") status("Connected. Use headphones for live microphone audio.");
    };
    pc.ontrack = event => {
      if (session !== s || event.track.kind !== "audio") return;
      s.targeted = JamQuality.receive(event.receiver);
      const player = ui("partner-audio");
      player.srcObject = new MediaStream([event.track]);
      player.play().catch(() => { if (session === s) ui("listen").hidden = false; });
    };
    pc.ondatachannel = event => wireChannel(s, event.channel);
    return s;
  }

  async function localCode(s, description) {
    await s.pc.setLocalDescription(description);
    if (s.pc.iceGatheringState !== "complete") {
      // Only a complete, non-trickle offer/answer can be copied to the other player.
      await new Promise((resolve, reject) => {
        const finish = error => {
          clearTimeout(timer);
          s.pc.removeEventListener("icegatheringstatechange", changed);
          s.cancelGather = null;
          if (error) reject(error); else resolve();
        };
        const changed = () => { if (s.pc.iceGatheringState === "complete") finish(); };
        const timer = setTimeout(() => finish(new Error("Discovery timed out. Check the network settings and try again.")), 20000);
        s.cancelGather = () => finish(new Error("Connection ended."));
        s.pc.addEventListener("icegatheringstatechange", changed);
        changed();
      });
    }
    if (session !== s) return;
    const {type, sdp} = s.pc.localDescription;
    if (!sdp.includes("a=candidate:")) throw new Error("No usable network address was found. Check your discovery or TURN server.");
    ui("outgoing").value = JSON.stringify({v: 1, type, bpm: s.bpm, mode: s.mode, sdp});
    ui("outbox").hidden = false;
    ui("code-label").textContent = s.host ? "Your invitation" : "Your reply";
    status(s.host ? "Send your invitation privately. Then paste your partner’s reply and use their code." :
                    "Send your reply privately to the host to finish connecting.");
  }

  function readCode() {
    let code;
    const raw = ui("incoming").value.trim();
    if (raw.length <= 96000) {
      try { code = JSON.parse(raw); } catch { /* Show the same readable error for an incomplete code. */ }
    }
    if (code?.v !== 1 || !["offer", "answer"].includes(code.type) || typeof code.sdp !== "string" ||
        !Number.isInteger(code.bpm) || code.bpm < 40 || code.bpm > 240)
      throw new Error("Paste a complete World Jam invitation or reply.");
    if (!["bar", "beat", "live"].includes(code.mode)) throw new Error("Use the same World Jam version on both devices.");
    return code;
  }

  async function pair(host) {
    if (wave.active()) return status("Stop Resonance before connecting.");
    if (busy || !canShare()) return;
    const request = generation;
    busy = true;
    let owner = session;
    let created = false;
    try {
      const code = host ? null : readCode();
      const bpm = host ? Number(ui("tempo").value) : code.bpm;
      const mode = host ? ui("mode").value : code.mode;
      if (!Number.isInteger(bpm) || bpm < 40 || bpm > 240) throw new Error("Choose a whole tempo from 40 to 240 BPM.");
      await enableAudio();
      if (request !== generation || !canShare()) return;
      if (host || code.type === "offer") {
        if (session) throw new Error("End the current connection before using another invitation.");
        owner = begin(host, bpm, mode);
        created = true;
        status("Gathering connection details…");
        if (host) {
          owner.audio = owner.pc.addTransceiver("audio", {direction: "sendrecv"});
          wireChannel(owner, owner.pc.createDataChannel("echoel-jam-v1", {ordered: false, maxRetransmits: 0}));
          wireChannel(owner, owner.pc.createDataChannel(JamSync.label, {ordered:true}));
          await localCode(owner, await owner.pc.createOffer());
        } else {
          await owner.pc.setRemoteDescription({type: code.type, sdp: code.sdp});
          owner.audio = owner.pc.getTransceivers().find(t => t.receiver.track.kind === "audio");
          if (!owner.audio) throw new Error("The invitation has no audio connection.");
          owner.audio.direction = "sendrecv";
          ui("tempo").value = bpm;
          studio.tempoChanged();
          ui("mode").value = mode;
          await localCode(owner, await owner.pc.createAnswer());
        }
      } else {
        if (!owner?.host || owner.pc.signalingState !== "have-local-offer" || bpm !== owner.bpm || mode !== owner.mode)
          throw new Error("A reply belongs on the device that created its invitation.");
        await owner.pc.setRemoteDescription({type: code.type, sdp: code.sdp});
        if (session === owner && owner.channel?.readyState !== "open") status("Joining your partner…");
      }
    } catch (error) {
      if (created && session === owner) end(error.message);
      else if (session === owner) status(error.message);
    } finally { busy = false; }
  }

  function end(message = "Connection ended. Pads are local.") {
    const s = session;
    generation++;
    padGeneration++;
    wave.disconnect();
    session = null;
    refreshDiagnostics();
    studio.detach();
    if (s) {
      clearInterval(s.timer);
      s.cancelGather?.();
      s.quality?.stop();
      s.stream?.getTracks().forEach(track => track.stop());
      const player = ui("partner-audio");
      player.pause();
      player.srcObject = null;
      ui("listen").hidden = true;
      s.channel?.close();
      s.pc.close();
    }
    stopPadVoices();
    ui("setup").disabled = false;
    ui("host").disabled = false;
    ui("incoming").disabled = false;
    ui("accept").disabled = false;
    ui("leave").hidden = true;
    ui("outbox").hidden = true;
    ui("outgoing").value = "";
    ui("incoming").value = "";
    ui("pass").value = "";
    for (const id of ["mic", "click"]) {
      ui(id).disabled = true;
      ui(id).setAttribute("aria-pressed", "false");
    }
    ui("timing").textContent = "Link timing appears after connection.";
    status(message);
  }

  ui("listen").onclick = async () => {
    try { await ui("partner-audio").play(); ui("listen").hidden = true; }
    catch { status("Playback is paused by your browser. Allow audio and tap Hear partner again."); }
  };

  ui("mic").onclick = async () => {
    const s = session;
    if (wave.active()) return status("Stop Resonance before using a microphone.");
    if (!s?.audio || s.micBusy || !canShare()) return;
    s.micBusy = true;
    try {
      if (s.stream) {
        s.stream.getTracks().forEach(track => track.stop());
        s.stream = null;
        ui("mic").setAttribute("aria-pressed", "false");
        await s.quality?.stop();
        if (session !== s) return;
        await s.audio.sender.replaceTrack(null);
        if (session === s) status("Microphone off.");
      } else {
        const stream = await navigator.mediaDevices.getUserMedia({video: false, audio: {echoCancellation: false,
                                                                    noiseSuppression: false, autoGainControl: false}});
        if (session !== s || !canShare()) { stream.getTracks().forEach(track => track.stop()); return; }
        s.stream = stream;
        const track = stream.getAudioTracks()[0];
        await s.audio.sender.replaceTrack(track);
        if (session !== s) return;
        if (!canShare() || !track || track.readyState === "ended") throw Error("Input interrupted");
        track.onended = () => {
          if (session === s && s.stream === stream) {
            s.quality?.stop();
            s.stream = null;
            ui("mic").setAttribute("aria-pressed", "false");
            status("Microphone stopped on this device.");
          }
        };
        s.quality ??= JamQuality.control(s.pc, s.audio.sender, showQuality,
          () => (s.channel?.bufferedAmount ?? 0) + (s.score?.bufferedAmount ?? 0));
        s.quality.start(track);
        ui("mic").setAttribute("aria-pressed", "true");
        status("Microphone audio is going to your partner. Use headphones.");
      }
    } catch {
      s.stream?.getTracks().forEach(track => track.stop());
      s.stream = null;
      if (session === s) {
        s.quality?.stop();
        ui("mic").setAttribute("aria-pressed", "false");
        status("Microphone unavailable. Check browser permission and the audio input.");
      }
    } finally { s.micBusy = false; }
  };

  async function playPad(key) {
    if (!canShare()) return;
    const struck = now(), s = session, request = padGeneration;
    try {
      if (context?.state !== "running") await enableAudio();
      // A resume can resolve after returning to the same visible page or local session.
      if (request !== padGeneration || s !== session || !canShare()) return;
      pitch(key, context.currentTime);
      if (s && clock(s)) send(s, {type: "pad", key, at: struck, id: ++s.nextPad});
    } catch (error) {
      if (request === padGeneration && s === session && canShare()) status(error.message);
    }
  }
  for (const button of ui("pads").querySelectorAll("button")) {
    // Sound on contact. Native keyboard and accessibility activation uses click.
    button.onpointerdown = event => {
      if (event.button === 0) { event.preventDefault(); playPad(Number(button.dataset.key)); }
    };
    button.onclick = event => { if (event.detail === 0) playPad(Number(button.dataset.key)); };
  }
  diagnostics.addEventListener("toggle", refreshDiagnostics);
  ui("host").onclick = () => pair(true);
  ui("accept").onclick = () => pair(false);
  ui("leave").onclick = () => end();
  ui("click").onclick = () => {
    if (!session) return;
    session.click = !session.click;
    ui("click").setAttribute("aria-pressed", String(session.click));
    scheduleClick(session);
  };
  ui("copy").onclick = async () => {
    try {
      await navigator.clipboard.writeText(ui("outgoing").value);
      status("Code copied. Send it privately to your partner.");
    } catch {
      ui("outgoing").focus();
      ui("outgoing").select();
      status("Code selected. Use your device’s Copy command.");
    }
  };
  ui("route").onchange = () => {
    const route = ui("route").value;
    ui("relay-fields").hidden = route !== "relay";
    ui("network-note").textContent = {
      internet: "Creating or answering a code contacts Google’s discovery server with your IP address. Restricted networks may need a TURN relay on both devices.",
      local: "Direct discovery uses local network addresses only.",
      relay: "The TURN provider receives your IP address and relays the encrypted connection. Ask the operator for short-lived credentials."
    }[route];
  };
  // An invitation must survive switching to a messenger to copy the code.
  // Never resume capture automatically after a privacy interruption.
  function stopPadVoices() {
    // Includes notes and clicks already scheduled for a future bar.
    // The score editor and the local loop have independent audio graphs.
    for (const voice of voices) { try { voice.stop(); } catch { /* Already ended. */ } }
    voices.clear();
  }
  function resumePads() {
    if (session?.padsPaused && canShare()) {
      session.padsFrom = now();
      session.padsPaused = false;
      // Reacquire the remote clock with fresh probes before scheduling more
      // incoming notes. A short interruption does not hold up local contacts.
      if (session.pending && session.channel?.readyState === "open") {
        session.probes.length = 0;
        session.pending.clear();
        session.clockFit = null;
        session.lastProbe = session.padsFrom;
        probe(session);
        updateTiming(session);
      }
    }
  }
  function pauseSharing() {
    padGeneration++;
    stopPadVoices();
    if (session) session.padsPaused = true;
    if (session?.stream || (session?.micBusy && document.hidden))
      end("Sharing stopped. Your local loop is still here.");
  }
  window.addEventListener("echoelShield", () => {
    shielded = true;
    end("Sharing stopped. Your local loop is still here.");
  });
  window.addEventListener("echoelInactive", () => { inactive = true; pauseSharing(); });
  window.addEventListener("echoelActive", () => { inactive = shielded = false; resumePads(); });
  document.addEventListener("visibilitychange", () => {
    refreshDiagnostics();
    if (document.hidden) pauseSharing();
    else resumePads();
  });
  window.addEventListener("pagehide", () => { end(); if (context) context.close().catch(() => {}); });
})();
