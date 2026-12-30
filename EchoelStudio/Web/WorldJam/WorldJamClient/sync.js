"use strict";

// Keep live gestures on the existing unreliable channel. This independent,
// ordered channel only sends score data after BOTH musicians opt in.
const JamSync = (() => {
  const label = "echoel-score-v1", chunk = 8192;
  const digest = async data => Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",data)),
    x => x.toString(16).padStart(2,"0")).join("");
  const fail = () => { throw Error("Invalid transfer. Notes on this device are preserved."); };

  function bind(dc, app) {
    let mine = false, theirs = false, alive = true, dirty = false;
    let pending = null, receiving = null, sending = null, pumpTimer, deadline;
    let count = 0, windowStart = performance.now();
    const open = () => alive && dc.readyState === "open";
    const shared = () => open() && mine && theirs;
    const say = message => app.notice(message);
    function close(message = "Score link closed. Keep working offline.") {
      if (!alive) return;
      alive = false;
      clearTimeout(pumpTimer);
      clearTimeout(deadline);
      sending = pending = receiving = null;
      dc.close();
      app.mode("closed");
      say(message);
    }
    function send(item) {
      const text = JSON.stringify(item);
      if (!open() || text.length>15500) return false;
      try { dc.send(text); return true; }
      catch { close("Could not send. Reconnect and merge both copies."); return false; }
    }
    function pump() {
      clearTimeout(pumpTimer);
      // What waits here can still be taken back. What the line holds is delivered after it returns.
      if (!shared() || app.held?.()) return;
      if (dirty && dc.bufferedAmount < 32768) {
        if (!send({type:"score",state:app.read()})) return;
        dirty = false;
      }
      // The partner may accept a minute later. A sound that was replaced meanwhile does not go out,
      // nor does the rest of it. The slot is free again when the partner's wait ends.
      if (sending?.accepted && app.sound(sending.t) !== sending.media) {
        sending.accepted = false;
        say("You replaced the sound you offered. No more of it is sent.");
      }
      // Do not let a flurry of note changes bypass pacing of the large WAV chunks.
      const delay = app.bulkDelay?.() ?? 12;
      if (sending?.accepted && dc.bufferedAmount < (delay > 12 ? 8192 : 32768) &&
          performance.now() >= (sending.next ?? 0)) {
        const {bytes,at,id} = sending;
        const batch = bytes.subarray(at,at+chunk);
        if (!send({type:"pcm",id,at,data:btoa(String.fromCharCode(...batch))})) return;
        sending.at += batch.length;
        sending.next = performance.now() + delay;
        if (sending.at === bytes.length) sending.accepted = false;
      }
      if (dirty || sending?.accepted) pumpTimer = setTimeout(pump, dirty ? 12 : delay);
    }
    const change = () => { if (shared()) { dirty = true; pump(); } };
    function start() {
      app.mode("sharing");
      say("Sharing both tracks. Check the steps marked for review.");
      change();
    }
    function invite() {
      if (mine) { close("Sharing ended. Reconnect to share notes again."); return; }
      if (!send({type:"ready"})) return;
      mine = true;
      if (theirs) start();
      else { app.mode("waiting"); say("Waiting for your partner’s consent. No notes sent."); }
    }
    function expire() {
      clearTimeout(deadline);
      deadline = setTimeout(() => {
        if (receiving || pending) send({type:"decline",id:(receiving || pending).id});
        receiving = pending = null;
        app.offer(null);
        say("Audio offer expired. Your previous sound is intact.");
      },60000);
    }
    async function offer(t,media) {
      if (!shared() || sending || !media || !crypto.subtle) return say("Audio transfer needs a secure connection and a free transfer slot.");
      const bytes = JamMedia.wav(media), lane = app.signature(t);
      if (lane === null) return say("Resolve conflicts before sending audio.");
      const job = {bytes,at:0,accepted:false,t,media};
      sending = job;
      try {
        job.id = await digest(bytes);
        if (!shared() || sending !== job) return;
        if (app.held?.()) {
          sending = null;
          return say("Offer the sound again when the link is back.");
        }
        if (app.signature(t) !== lane || app.sound(t) !== media) {
          sending = null;
          return say("The track changed. Select the matching render again.");
        }
        if (send({type:"offer",id:job.id,t,lane,size:bytes.length})) say("Audio offered. Waiting for acceptance.");
      } catch { sending = null; say("Could not verify the WAV on this device."); }
    }
    function reply(accept) {
      if (!pending || !shared()) return;
      const {id,t,size,lane} = pending;
      pending = null;
      clearTimeout(deadline);
      app.offer(null);
      if (!accept || lane !== app.signature(t)) {
        send({type:"decline",id});
        say("Render declined. No audio loaded.");
        return;
      }
      receiving = {id,t,lane,previous:app.sound(t),bytes:new Uint8Array(size),at:0};
      expire();
      send({type:"accept",id});
      say("Receiving a rendered track…");
      return true;
    }
    async function finish(job) {
      try {
        const id = await digest(job.bytes);
        if (!shared() || receiving !== job) return;
        if (id !== job.id) fail();
        const media = JamMedia.parse(job.bytes,app.tempo());
        const canonical = JamMedia.wav(media);
        if (canonical.length!==job.bytes.length || !canonical.every((b,i)=>b===job.bytes[i])) fail();
        if (app.signature(job.t) !== job.lane || app.sound(job.t) !== job.previous) {
          send({type:"decline",id});
          say("The track changed during transfer. Request a fresh render.");
        } else {
          app.install(job.t,media);
          send({type:"done",id});
        }
        receiving = null;
        clearTimeout(deadline);
      } catch { if (alive && receiving === job) close("Audio verification failed. Your previous sound is intact."); }
    }
    function receive(raw) {
      if (!open()) return;
      const now = performance.now();
      if (now-windowStart >= 1000) { count = 0; windowStart = now; }
      if (++count>256 || typeof raw!=="string" || raw.length>15500) fail();
      const p = JSON.parse(raw);
      if (p.type === "ready" && !theirs) {
        theirs = true;
        if (mine) start();
        else say("Your partner wants to merge notes. Share only if you agree.");
        return;
      }
      if (!shared()) fail();
      if (p.type==="score") {
        app.merge(p.state);
      } else if (p.type==="offer") {
        if (pending || receiving || ![0,1].includes(p.t) || typeof p.id!=="string" ||
            !/^[a-f0-9]{64}$/.test(p.id) || !Number.isInteger(p.size) || p.size<46 ||
            p.size>JamMedia.limit+58 || typeof p.lane!=="string") fail();
        if (app.signature(p.t)!==p.lane || !crypto.subtle) {
          send({type:"decline",id:p.id});
          return say("No matching track or secure audio support. No WAV received.");
        }
        pending = p;
        app.offer(p);
        expire();
      } else if (p.type==="accept" && sending && sending.id===p.id && !sending.at) {
        sending.accepted = true;
        pump();
      } else if (p.type==="pcm" && receiving && receiving.id===p.id) {
        const job = receiving;
        if (p.at!==job.at || typeof p.data!=="string" || p.data.length>10924) fail();
        const binary = atob(p.data);
        if (!binary.length || binary.length!==Math.min(chunk,job.bytes.length-job.at)) fail();
        for (let i=0;i<binary.length;i++) job.bytes[job.at++] = binary.charCodeAt(i);
        expire();
        if (job.at===job.bytes.length) void finish(job);
      } else if ((p.type==="done" || p.type==="decline") && sending && sending.id===p.id) {
        sending = null;
        say(p.type==="done" ? "Partner verified and loaded the audio." : "Audio declined or out of date.");
      } else fail();
    }
    dc.onmessage = event => {
      try { receive(event.data); }
      catch { close("Score stopped. Invalid or incompatible edit. Local notes are intact."); }
    };
    dc.onclose = () => close();
    dc.onerror = () => close();
    dc.onopen = () => { if (alive) app.mode("available"); };
    if (open()) dc.onopen();
    return {change,invite,offer,reply,close};
  }
  return {label,bind};
})();
