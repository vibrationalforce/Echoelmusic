"use strict";

// No audio graph access. Estimates stay on this device. The negotiated WebRTC
// codec and its own congestion control still decide the actual wire rate.
const JamQuality = (() => {
  const ceilings = [48000, 80000, 128000, 192000, 256000];
  const valid = n => Number.isFinite(n) && n >= 0;
  const audio = row => (row.kind ?? row.mediaType) === "audio";

  // Never use incoming audio loss as a measurement of our outgoing path.
  function read(report) {
    const rows = [...report.values()];
    const streams = rows.filter(r => r.type === "outbound-rtp" && audio(r) && r.active !== false);
    if (streams.length !== 1) return null;
    const out = streams[0];
    const remote = rows.find(r => r.type === "remote-inbound-rtp" &&
      (out.remoteId ? r.id === out.remoteId : r.localId === out.id));
    const transport = report.get(out.transportId);
    const pair = report.get(transport?.selectedCandidatePairId);
    const codec = report.get(out.codecId);
    return {
      id: out.id, pair: pair?.id, ssrc: out.ssrc, sent: out.packetsSent, time: out.timestamp,
      // remote-inbound timestamp is the arrival time of the last receiver report.
      stamp: remote?.reportsReceived ?? remote?.timestamp,
      loss: remote?.fractionLost, jitter: remote?.jitter, rtt: pair?.currentRoundTripTime,
      capacity: pair?.availableOutgoingBitrate, codec: codec?.mimeType?.toLowerCase()
    };
  }

  function policy() {
    let last, floor, feedbackAt, goodSince, level = 2, good = 0, streak = 0, lastCut = -Infinity;
    function reset() {
      last = floor = feedbackAt = undefined;
      good = streak = 0;
      lastCut = -Infinity;
    }
    function step(sample, backlog = 0) {
      const result = reason => ({rate:ceilings[level], reason, stressed:level < 2 || streak > 0});
      if (!sample || !valid(sample.time) || !valid(sample.sent)) {
        reset();
        return result("waiting");
      }
      const {id, pair, ssrc, time, sent, stamp, loss, jitter, rtt, capacity} = sample;
      const prev = last;
      if (!prev || prev.id !== id || prev.pair !== pair || prev.ssrc !== ssrc ||
          sent < prev.sent || time < prev.time || time - prev.time > 5000 ||
          (valid(stamp) && valid(prev.stamp) && stamp < prev.stamp)) {
        reset();
        // Keep the last safe ceiling until a fresh report on the new path.
        last = sample;
        if (valid(rtt)) floor = rtt;
        return result("waiting");
      }
      if (time === prev.time) return result("waiting");
      last = sample;
      const fresh = sent > prev.sent && valid(stamp) && valid(prev.stamp) && stamp > prev.stamp;
      // Chromium can space RTCP feedback 4–8 seconds apart even on a clean
      // link. Distinguish that cadence from a stall in our own 1 s sampler.
      if (feedbackAt !== undefined && time - feedbackAt > 15000) {
        good = streak = 0;
        feedbackAt = undefined;
      }
      if (fresh) feedbackAt = time;
      if (valid(rtt)) {
        // Slowly age the baseline. A long but steady route is not congestion.
        floor = floor === undefined ? rtt : Math.min(rtt, floor + (time - prev.time) * 0.0000005);
      }
      const rise = valid(rtt) ? rtt - floor : 0;
      const lossy = fresh && valid(loss) && loss <= 1;
      const shaky = fresh && valid(jitter);
      const constrained = valid(capacity) && capacity > 0 && capacity < ceilings[level] * 1.15;
      const severe = (lossy && loss >= 0.08) || (shaky && jitter >= 0.045) || rise >= 0.080 || backlog >= 65536;
      const pressure = severe || constrained || (lossy && loss >= 0.025) ||
        (shaky && jitter >= 0.020) || rise >= 0.030 || backlog >= 24576;
      if (pressure) {
        good = 0;
        streak = Math.min(2, streak + 1);
        if ((severe || streak >= 2) && time - lastCut >= 1800) {
          level = Math.max(0, level - (severe ? 2 : 1));
          lastCut = time;
          streak = 0;
        }
        return result("pressure");
      }
      if (fresh) streak = 0;
      if (!lossy || !shaky) {
        if (rise > 0.012 || backlog >= 8192) good = 0;
        return result("waiting");
      }
      const next = ceilings[level + 1];
      if (loss < 0.008 && jitter < 0.012 && rise < 0.012 && backlog < 8192 &&
          (!valid(capacity) || capacity >= next * 1.35) && time - lastCut >= 6000) {
        if (good === 0) goodSince = time;
        good = Math.min(10, good + 1);
        // At least three distinct healthy reports spanning nine seconds.
        // Fast feedback still needs ten one-second polling windows.
        if (next && good >= 3 && time - goodSince >= 9000) { level++; good = 0; }
      } else good = 0;
      return result("steady");
    }
    return {step, reset};
  }

  function receive(receiver) {
    try {
      if (!receiver || !("jitterBufferTarget" in receiver)) return false;
      receiver.jitterBufferTarget = 16;
      return receiver.jitterBufferTarget === 16;
    } catch { return false; }
  }

  // One owner per transceiver, including repeated mic on/off. Serialize changes
  // with track replacement and never let a late stats result affect a new take.
  function control(pc, sender, display, queued) {
    const governor = policy();
    let track = null, timer, epoch = 0, initial, applied, pending, slow = false;
    const live = token => token === epoch && track && track.readyState !== "ended" && sender.track === track;
    const fallback = "Browser controls microphone quality.";
    async function apply(rate, token) {
      if (typeof sender.getParameters !== "function" || typeof sender.setParameters !== "function") return false;
      const params = sender.getParameters();
      if (params.encodings?.length !== 1) return false;
      const enc = params.encodings[0];
      if (initial === undefined) initial = enc.maxBitrate ?? null;
      const limit = Math.min(rate, initial ?? Infinity);
      if (enc.maxBitrate !== limit) {
        enc.maxBitrate = limit;
        if (!live(token)) return false;
        await sender.setParameters(params);
        if (!live(token) || sender.getParameters().encodings?.[0]?.maxBitrate !== limit) return false;
      }
      applied = limit;
      return true;
    }
    async function sample(token) {
      if (!live(token)) return;
      try {
        if (pc.connectionState !== "connected") {
          governor.reset();
          slow = true;
          display("Waiting for the link.");
          return;
        }
        const report = await pc.getStats();
        if (!live(token) || pc.connectionState !== "connected") return;
        const reading = read(report);
        const decision = governor.step(reading, queued());
        slow = decision.stressed || decision.reason === "pressure";
        if (reading?.codec !== "audio/opus") {
          display(fallback);
          return;
        }
        pending = apply(decision.rate, token);
        const ok = await pending;
        if (!live(token)) return;
        if (!ok) {
          display(fallback);
          return;
        }
        const hint = decision.reason === "pressure" ? "Link under load. Try a wired connection." :
          decision.reason === "waiting" ? "Waiting for fresh feedback." : "Monitoring the link.";
        display("Auto · send limit " + applied / 1000 + " kb/s. " + hint);
      } catch {
        if (live(token)) { governor.reset(); display(fallback); }
      } finally {
        if (live(token)) timer = setTimeout(() => void sample(token), 1000);
      }
    }
    function stop() {
      ++epoch;
      clearTimeout(timer);
      track = null;
      slow = false;
      governor.reset();
      display("Auto · ready when you share your microphone.");
      return pending?.catch(() => {});
    }
    function start(input) {
      track = input;
      void sample(++epoch);
    }
    return {start, stop, bulkDelay: () => !track ? 12 : slow ? 320 : 80};
  }
  return {policy, read, receive, control};
})();
if (typeof module !== "undefined" && module.exports) module.exports = JamQuality;
