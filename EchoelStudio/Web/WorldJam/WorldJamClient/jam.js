"use strict";

(() => {
  const ui = id => document.getElementById(id);
  const pitches = [48, 50, 52, 55, 57, 60, 62, 64];
  const now = () => performance.now();
  const status = message => { ui("status").textContent = message; };
  const waiting = "Waiting for your microphone. Tap again to cancel.";
  const linkDown = "Link interrupted. Reconnecting… Pads play here only.";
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
      // A call can halt the audio clock. Notes planned before it would sound late after it.
      // So would one that still waits for the partner's clock, or one that arrives late.
      context.onstatechange = () => {
        if (context.state !== "running") stopPadVoices();
        else if (session) session.padsFrom = now();
      };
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

  function clock(s) {
    const fresh = s.probes.filter(p => now() - p.at <= 15000);
    if (fresh.length < 3) return null;
    const best = fresh.reduce((best, p) => p.rtt < best.rtt ? p : best);
    return {at: best.at, rtt: best.rtt, offset: settled(s, best.offset, best.rtt / 2)};
  }

  // Another path does not move the partner's clock, and its first answers can be slow in one
  // direction only. While three fresh answers agree with the clock from before, it stays until
  // they are about as sure, or enough. A device that slept disagrees, and its new clock counts.
  function settled(s, offset, sure) {
    const old = s.settled;
    if (!old || s.probes.length >= 12 || sure <= old.sure + 10 || Math.abs(offset - old.offset) > sure + old.sure)
      s.settled = {offset, sure};
    return s.settled.offset;
  }

  // The surest answer there was. An answer is never off by more than half its round trip, so a quick
  // one from before a loss says more than a slow one after it, until the clocks may have drifted
  // apart by as much (0.1 ms per second). Where the two contradict each other, the clock has jumped.
  function sharpen(s, offset, sure) {
    const old = s.sharp, since = old ? old.sure + (now() - old.at) / 10000 : 0;
    if (!old || sure <= since || Math.abs(offset - old.offset) > sure + since) s.sharp = {offset, sure, at: now()};
  }

  // How much later the partner's strike sounds here, so it keeps its place in the groove.
  const padDelay = s => s.mode === "live" ? 0 : (s.mode === "beat" ? 60000 : 240000) / s.bpm;

  // Where bar 1 lies on this device's clock. Without fresh probes the last answer still counts.
  function sharedBeat(s) {
    const best = clock(s);
    if (best && s.hostAnchor !== null) s.beat = s.hostAnchor - (s.host ? 0 : best.offset);
    return s.beat ?? null;
  }

  function probe(s) {
    const t0 = now();
    s.pending.set(++s.serial, t0);
    for (const [id, at] of s.pending) if (t0 - at > 4000) s.pending.delete(id);
    send(s, {type: "ping", id: s.serial});
  }

  // A phone that moves to another network, or a link that is back. What was measured before does
  // not speak for the new path, nor does an answer that is still on its way.
  function remeasure(s) {
    if (!s.pending || s.channel?.readyState !== "open") return;
    s.probes.length = 0;
    s.pending.clear();
    s.renewed = s.lastProbe = now();
    probe(s);
    updateTiming(s);
  }
  // Until three fresh answers are in, the link is in use and its clock is not: own strikes go out,
  // the partner's wait, and the loop and the metronome keep the last shared beat.
  const measuring = s => !clock(s) && now() - s.renewed < 3000;

  // Progress of the link replaces an older word about the link, never one about the microphone.
  function progress(s, message) {
    if (ui("status").textContent === s.told) status(s.told = message + (onAir(s) ? " Your microphone is on." : ""));
  }

  function updateTiming(s) {
    const best = clock(s);
    sharedBeat(s);
    if (!best) {
      if (measuring(s)) {
        ui("timing").textContent = "Measuring the link. Your loop and your pads play on.";
        return;
      }
      ui("timing").textContent = "Measuring the link. Pads play locally while the clock is unavailable.";
      ui("click").disabled = true;
      s.ready = false;
      return;
    }
    if (!s.ready) {
      progress(s, "Link ready. Your partner’s pads play " + (s.mode === "live" ? "on arrival." : "one " + s.mode + " later."));
      s.ready = true;
    }
    ui("timing").textContent = "Round trip " + Math.round(best.rtt) +
      " ms · clock estimate ±" + Math.ceil(best.rtt / 2) +
      " ms at the probe · " + (s.mode !== "live" ? "pad delay 1 " + s.mode + " (" + Math.round(padDelay(s)) + " ms at " + s.bpm + " BPM)" :
      "live pads on arrival") + " · late notes skipped " + s.late + ". Microphone audio follows the network.";
    ui("click").disabled = s.hostAnchor === null;
    for (const strike of s.waiting?.splice(0) ?? []) place(s, strike);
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
    if (!s.click || !canShare() || context?.state !== "running" || !(clock(s) || measuring(s))) return;
    const anchor = sharedBeat(s);
    if (anchor === null) return;
    const current = now();
    const beat = 60000 / s.bpm;
    const index = Math.max(0, Math.ceil((current - anchor) / beat));
    const at = anchor + index * beat;
    if (at < s.nextClick || at > current + 160) return;
    tone(index % 4 === 0 ? 1320 : 880, context.currentTime + (at - current) / 1000, true);
    s.nextClick = at + beat / 2;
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
      if (rtt < -1 || arrival - t0 > 4000) return;
      s.probes.push({at: arrival, rtt: Math.max(0, rtt), offset: (m.t1 - t0 + m.t2 - arrival) / 2});
      sharpen(s, s.probes.at(-1).offset, s.probes.at(-1).rtt / 2);
      if (s.probes.length > 12) s.probes.shift();
      // The loop counts its steps from here. A number from nowhere would keep it counting for ever.
      if (!s.host && Number.isFinite(m.anchor) && m.anchor >= 0 && m.anchor <= m.t2 + 500) s.hostAnchor = m.anchor;
      updateTiming(s);
    } else if (m.type === "pad" && Number.isInteger(m.key) && m.key >= 0 && m.key < pitches.length &&
               Number.isFinite(m.at) && Number.isSafeInteger(m.id) && m.id > 0) {
      // Unordered delivery keeps the next strike moving if a packet disappears.
      if (m.id <= s.lastPad - 128 || s.seenPads.has(m.id)) return;
      s.lastPad = Math.max(s.lastPad, m.id);
      s.seenPads.add(m.id);
      for (const id of s.seenPads) if (id <= s.lastPad - 128) s.seenPads.delete(id);
      if (!canShare() || s.lost || context?.state !== "running") return;
      // Only the clock of this path places a strike. One that arrives before it is measured waits.
      if (!clock(s)) {
        s.waiting ??= [];
        s.waiting.push(m);
        if (s.waiting.length > 32) s.waiting.shift();
      } else place(s, m);
    }
  }

  function place(s, m) {
    const best = clock(s), arrival = now();
    if (!best || context?.state !== "running") return;
    const bar = 240000 / s.bpm;
    // Keep deduplication above this guard. A delayed or repeated packet
    // must not bring a strike from before the interruption back to life.
    const playedAt = m.at - best.offset;
    if (!canShare() || m.at - (s.sharp ?? best).offset < (s.padsFrom ?? -Infinity)) return;
    // A line that stalls hands over everything at once. On arrival, half a second is jitter;
    // older strikes would sound together as one chord.
    if (s.mode === "live" && arrival - playedAt <= Math.min(bar, best.rtt / 2 + 500) &&
        playedAt <= arrival + best.rtt / 2 + 25) {
      pitch(m.key, context.currentTime);
      return;
    }
    const delay = padDelay(s), ahead = playedAt + delay - arrival;
    if (!delay || ahead < 12 || ahead > delay + best.rtt / 2 + 25) {
      s.late++;
      updateTiming(s);
      return;
    }
    pitch(m.key, context.currentTime + ahead / 1000);
  }

  const studio = studioTogether({
    ui, enableAudio, audio: () => context,
    link() {
      return {connected: !!session, anchor: session ? sharedBeat(session) : null};
    }
  });

  // Only public timing leaves the Jam owner. The guide has no channel or send callback.
  const wave = echoelResonance(() => {
    const s = session;
    if (!s) return {linked: busy};
    const best = clock(s);
    if (busy || s.stream || s.micBusy || s.channel?.readyState !== "open" ||
        s.pc.connectionState !== "connected" || !best || best.rtt > 500 ||
        now() - best.at > 15000 || !Number.isFinite(s.hostAnchor)) return {linked: true};
    return {linked: true, bpm: s.bpm, anchor: s.hostAnchor - (s.host ? 0 : best.offset)};
  });

  function wireChannel(s, channel) {
    if (session !== s) { channel.close(); return; }
    if (channel.label === JamSync.label) {
      if (s.score || !channel.ordered || channel.maxRetransmits !== null ||
          channel.maxPacketLifeTime !== null) { channel.close(); return; }
      s.score = channel;
      studio.attach(channel, () => s.quality?.bulkDelay() ?? 12, () => s.lost);
      return;
    }
    if (s.channel || channel.label !== "echoel-jam-v1") { channel.close(); return; }
    s.channel = channel;
    channel.onmessage = event => receive(s, event.data);
    channel.onclose = () => { if (session === s) end("Your partner disconnected. Create a new invitation to rejoin.", true); };
    channel.onopen = () => {
      if (session !== s) return;
      if (s.host) s.hostAnchor = now() + 300;
      ui("incoming").value = "";
      ui("outgoing").value = "";
      ui("outbox").hidden = true;
      ui("incoming").disabled = true;
      ui("accept").disabled = true;
      ui("mic").disabled = !navigator.mediaDevices?.getUserMedia;
      status(s.told = "Connected. Pads play locally. Waiting for the link timing.");
      probe(s);
      try {
        s.pc.sctp.transport.iceTransport.onselectedcandidatepairchange = () => remeasure(s);
      } catch { /* An older browser reports a loss, not a new path. */ }
      s.timer = setInterval(() => {
        // A new path is asked three times at once, then as often as any other.
        const pause = now() - s.renewed < 150 ? 50 : s.probes.length < 4 ? 200 : 1500;
        if (now() - s.lastProbe >= pause) {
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
               lastPad: 0, hostAnchor: null, late: 0, windowStart: now(), messages: 0};
    studio.tempoChanged();
    session = s;
    ui("setup").disabled = true;
    ui("host").disabled = true;
    ui("leave").hidden = false;
    pc.onconnectionstatechange = () => {
      if (session !== s) return;
      refreshDiagnostics();
      if (pc.connectionState === "failed") end("Connection failed. Try a TURN relay on both devices, then exchange fresh codes.", true);
      if (pc.connectionState === "disconnected") lose(s);
      if (pc.connectionState === "connected") {
        // As after a pause: what was struck before the return is over, however late it arrives.
        if (s.lost) s.padsFrom = now();
        s.lost = false;
        remeasure(s);
        studio.resume();
        status(s.told = onAir(s) ? "Connected again. Your microphone is on. Use headphones." :
          s.asked?.wanted ? "Connected. " + waiting :
          s.asked?.lost ? "Connected again. Your microphone request was cancelled. Tap Share microphone to renew it." :
          "Connected. Use headphones for live microphone audio.");
      }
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

  function end(message = "Connection ended. Pads are local.", keepLoop = false) {
    const s = session, on = s && onAir(s);
    generation++;
    padGeneration++;
    wave.disconnect();
    session = null;
    refreshDiagnostics();
    studio.detach(keepLoop);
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
    status(message + (on ? " Your microphone is off." : ""));
  }

  ui("listen").onclick = async () => {
    try { await ui("partner-audio").play(); ui("listen").hidden = true; }
    catch { status("Playback is paused by your browser. Allow audio and tap Hear partner again."); }
  };

  // The browser can answer minutes after the tap. Its answer opens the microphone only
  // while that wish still stands: a second tap or a lost link takes it back.
  const onAir = s => !!s.stream && !s.asked;
  function dropRequest(s, lost) {
    s.asked.wanted = false;
    s.asked.lost = lost;
    s.stream?.getTracks().forEach(track => track.stop());
  }
  function stayedOff(s, request) {
    if (session !== s || !(request.wanted || request.lost)) return;
    status("Your microphone stayed off. " + (s.lost ? "Share it when the link is back." : "Tap Share microphone to share it."));
  }
  // A lost link is no withdrawal. A microphone that is on stays on, and says so.
  function lose(s) {
    s.lost = true;
    const on = onAir(s), open = s.asked?.wanted;
    if (open) dropRequest(s, true);
    status(s.told = linkDown + (on ? " Your microphone stays on." : open ? " Your microphone request was cancelled." : ""));
  }

  ui("mic").onclick = async () => {
    const s = session;
    if (wave.active()) return status("Stop Resonance before using a microphone.");
    if (!s?.audio || !canShare()) return;
    if (s.asked?.wanted) {
      dropRequest(s, false);
      return status("Microphone request taken back.");
    }
    if (s.lost && !s.stream) return status("Share your microphone when the link is back.");
    if (s.micBusy) {
      // The browser still shows its first question. Renew the wish and ask no second one.
      if (s.asked && !s.stream) { s.asked.wanted = true; status(waiting); }
      return;
    }
    s.micBusy = true;
    try {
      if (s.stream) {
        s.stream.getTracks().forEach(track => track.stop());
        s.stream = null;
        ui("mic").setAttribute("aria-pressed", "false");
        await s.quality?.stop();
        if (session !== s) return;
        await s.audio.sender.replaceTrack(null);
        if (session === s) status("Microphone off." + (s.lost ? " " + linkDown : ""));
      } else {
        const request = s.asked = {wanted: true, lost: false};
        status(waiting);
        const stream = await navigator.mediaDevices.getUserMedia({video: false, audio: {echoCancellation: false,
                                                                    noiseSuppression: false, autoGainControl: false}});
        if (session !== s || !request.wanted || !canShare()) {
          stream.getTracks().forEach(track => track.stop());
          return stayedOff(s, request);
        }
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
            status("Microphone stopped on this device." + (s.lost ? " " + linkDown : ""));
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
        // A track that was closed while it was being attached ends here, too.
        if (s.asked && !s.asked.wanted) stayedOff(s, s.asked);
        else status("Microphone unavailable. Check browser permission and the audio input.");
      }
    } finally { s.micBusy = false; s.asked = null; }
  };

  async function playPad(key) {
    if (!canShare()) return;
    const struck = now(), s = session, request = padGeneration;
    try {
      if (context?.state !== "running") await enableAudio();
      // A resume can resolve after returning to the same visible page or local session.
      if (request !== padGeneration || s !== session || !canShare()) return;
      pitch(key, context.currentTime);
      if (s && !s.lost && (clock(s) || measuring(s))) send(s, {type: "pad", key, at: struck, id: ++s.nextPad});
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
      // This device's own clock can have stood still meanwhile.
      remeasure(session);
    }
  }
  function pauseSharing() {
    padGeneration++;
    stopPadVoices();
    if (session) session.padsPaused = true;
    if (session?.stream || (session?.asked?.wanted && document.hidden))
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
