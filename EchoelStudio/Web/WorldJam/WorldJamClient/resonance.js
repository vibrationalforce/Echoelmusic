"use strict";

// No send port, participant identity, file handle, sensor, model or persistent store.
// readClock is only provided in World Jam. The private standalone has no network code.
function echoelResonance(readClock) {
  const de = document.documentElement.lang === "de";
  const t = (en, german) => de ? german : en;
  const root = document.getElementById("resonance");
  const el = key => root.querySelector("#r-" + key);
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  const idle = t("Ready · no sensor needed", "Bereit · keine Sensoren nötig");
  const lost = t("Stopped. Check the clock and connection.", "Beendet. Prüfe Uhr und Verbindung.");
  const stopped = t("Stopped. Choices cleared.", "Beendet. Auswahl gelöscht.");
  const breathe = t("Breathe naturally", "Atme in deinem Tempo");
  root.innerHTML = `
    <header><span>Echoelmusic · ${t("Listening practice","Hörübung")}</span><h2 id="r-title">Echoel Resonance</h2></header>
    <div id="r-display">
      <div id="r-halo" aria-hidden="true"><div id="r-orb"></div></div>
      <div id="r-spectrum"></div>
      <div id="r-cue" role="status" aria-atomic="true"></div>
      <div id="r-anchor" hidden></div>
      <div id="r-time"></div>
      <button id="r-freeze" type="button" hidden>${t("Hold picture","Bild anhalten")}</button>
      <button id="r-stop" hidden>${t("Stop wave","Welle stoppen")}</button>
    </div>
    <form id="r-form" autocomplete="off">
      <label>${t("Picture","Bild")}
        <select id="r-picture">
          <option value="still">${t("Still colour","Ruhige Farbfläche")}</option>
          <option value="depth">${t("Still depth study","Räumliches Standbild")}</option>
          <option value="none">${t("Text only","Nur Text")}</option>
          <option value="wave">${t("Slow movement","Langsame Bewegung")}</option>
        </select>
      </label>
      <label id="r-tone-row">${t("Colour reference","Ton für die Farbe")}
        <select id="r-tone">
          <option value="147">D3 · 147 Hz</option>
          <option value="220">A3 · 220 Hz</option>
          <option value="330">E4 · 330 Hz</option>
          <option value="440">A4 · 440 Hz</option>
        </select>
      </label>
      <p id="r-description"></p>
      <p id="r-reduced" hidden>${t("Reduced motion is on. The picture stays still.","Bewegung ist systemweit reduziert. Das Bild bleibt ruhig.")}</p>
      <label>${t("Timing","Zeitbasis")}
        <select id="r-mode">
          <option value="solo">${t("Private solo","Privat · Solo")}</option>
          <option value="utc">${t("World wave · UTC","Weltwelle · UTC")}</option>
          ${readClock ? '<option value="jam">World Jam · 16 beats</option>' : ""}
        </select>
      </label>
      <p id="r-detail"></p>
      <label id="r-target-row">${t("Attention prompt","Aufmerksamkeit")}
        <select id="r-target">
          <option value="skip">${t("No prompt","Kein Hinweis")}</option>
          <option value="room">${t("Sounds around you","Klänge im Raum")}</option>
          <option value="hand">${t("Hands resting","Ruhende Hände")}</option>
          <option value="belly">${t("Lower belly if comfortable","Unterbauch, falls angenehm")}</option>
        </select>
      </label>
      <label id="r-pace-row">${t("Optional cues","Atemhinweis")}
        <select id="r-pace">
          <option value="free">${breathe}</option>
          <option value="long">${t("4 seconds in, 6 out","4 Sekunden ein, 6 aus")}</option>
          <option value="short">${t("3 seconds in, 4 out","3 Sekunden ein, 4 aus")}</option>
        </select>
      </label>
      <label>${t("Duration","Dauer")}
        <select id="r-length"><option value="2">2 min</option><option value="5">5 min</option><option value="10">10 min</option></select>
      </label>
      <label id="r-sound-row"><input id="r-sound" type="checkbox">${t("Quiet stereo wave","Leise Stereowelle")}</label>
      <p>${t("Use while stationary. Check your output and start quietly. Breathe comfortably without holding or forcing. Stop if uneasy, dizzy or short of breath. A listening exercise only. Seek care for symptoms.",
      "Nur in Ruhe nutzen. Ausgabe prüfen und leise beginnen. Atme bequem, ohne Druck oder Atempausen. Bei Unwohlsein, Schwindel oder Luftnot aufhören. Dies ist eine Hörübung. Beschwerden ärztlich abklären lassen.")}</p>
      <button id="r-start" type="submit">${t("Start wave","Welle starten")}</button>
    </form>`;
  const form = el("form");
  const mode = el("mode");
  const cue = text => { if (el("cue").textContent !== text) el("cue").textContent = text; };
  const time = text => { if (el("time").textContent !== text) el("time").textContent = text; };
  let run = null;

  // The actual frequencies in makeWave. sRGB from ToneLight.shade, saturation
  // 0.36, relative luminance 0.14. A3 and A4 fold to the same point.
  const colours = new Map([[147,"84 88 219"],[220,"154 84 89"],[330,"127 84 175"],[440,"154 84 89"]]);
  function picture() {
    const off = el("picture").value === "none";
    el("display").classList.toggle("depth", el("picture").value === "depth");
    const hz = Number(el("tone").value);
    const octaves = Math.ceil(Math.log2(299792458e9 / 780 / hz));
    const wavelength = Math.round(299792458e9 / (hz * 2 ** octaves));
    el("halo").hidden = el("spectrum").hidden = el("tone-row").hidden = el("description").hidden = off;
    el("orb").style.setProperty("--tone", colours.get(hz));
    el("display").style.setProperty("--tone", colours.get(hz));
    const unit = t("octaves","Oktaven");
    el("spectrum").textContent = off ? "" : hz + " Hz · +" + octaves + " " + unit + " · ≈ " + wavelength + " nm";
    el("description").textContent = t(
      "A colour based on a note in the stereo wave. The wavelength is calculated. The screen mixes RGB. Your choice changes only the picture.",
      "Ein Ton der Stereowelle bestimmt die Farbe. Die Wellenlänge ist berechnet. Das Display mischt RGB. Die Wahl ändert nur das Bild.");
    el("reduced").hidden = off || !reduce.matches;
    el("picture").querySelector('[value="wave"]').disabled = reduce.matches;
    if (el("picture").value === "depth") {
      el("description").textContent += t(" Depth comes from a flat illustration.", " Die Raumtiefe entsteht durch Licht und Schatten auf der Fläche.");
    }
    if (reduce.matches && el("picture").value === "wave") el("picture").value = "still";
  }
  function freeze() {
    if (run) run.moving = false;
    el("freeze").hidden = true;
  }
  function configure() {
    el("picture").value = "still";
    el("tone").value = "147";
    freeze();
    picture();
    el("sound").checked = false;
    el("target").value = "skip";
    el("target-row").hidden = mode.value !== "solo";
    el("anchor").textContent = "";
    el("anchor").hidden = true;
    el("pace").value = "free";
    el("length").value = "2";
    const jam = mode.value === "jam";
    el("pace-row").hidden = el("sound-row").hidden = jam;
    const short = el("pace").querySelector('[value="short"]');
    short.disabled = short.hidden = mode.value !== "solo";
    el("detail").textContent = jam ?
      "Connect first. Both players choose this view independently. Your Jam and pads stay live. The wave follows four bars. No guided breathing or microphone sharing. Stop wave keeps the Jam connected." :
      mode.value === "utc" ?
      t("Agree on a time and join shortly before it. Each device uses the next ten-second UTC mark. Clock errors and playback delay can differ. No network or attendance list.",
        "Vereinbart einen Zeitpunkt und startet kurz davor. Jedes Gerät folgt der nächsten Zehn-Sekunden-Marke seiner Uhr. Abweichungen sind möglich. Kein Netzwerk und keine Teilnehmerliste.") :
      t("Listen to your surroundings or notice a point of contact. The wave opens no connection and saves no session.",
        "Lausche der Umgebung oder nimm eine Kontaktfläche wahr. Die Welle öffnet keine Verbindung und speichert keinen Verlauf.");
    cue(idle);
    time("");
  }
  function stop(message, focus = true) {
    const previous = run;
    run = null;
    if (previous) {
      clearInterval(previous.interval);
      clearTimeout(previous.timeout);
      try { previous.source?.stop(); } catch { /* May still be preparing. */ }
      previous.audio?.close().catch(() => {});
    }
    form.reset();
    el("target").value = "skip";
    mode.value = "solo";
    configure();
    form.hidden = false;
    el("stop").hidden = true;
    el("orb").style.removeProperty("transform");
    cue(message);
    if (focus) mode.focus({preventScroll:true});
  }
  function shape(seconds, rise, period) {
    const x = seconds < rise ? seconds / rise : (period - seconds) / (period - rise);
    return 0.5 - 0.5 * Math.cos(Math.PI * x);
  }
  function makeWave(audio, rise, period) {
    const buffer = audio.createBuffer(2, 24000 * period, 24000);
    const l = buffer.getChannelData(0), r = buffer.getChannelData(1);
    for (let i = 0; i < l.length; i++) {
      const seconds = i / 24000, p = 2 * Math.PI * seconds;
      const base = 0.044 * Math.sin(147 * p) + 0.022 * Math.sin(220 * p);
      const top = 0.016 * Math.sin(330 * p) + 0.009 * Math.sin(440 * p);
      const level = 0.5 * (0.19 + 0.81 * shape(seconds, rise, period));
      const pan = 0.45 * Math.sin(p / period);
      l[i] = (base + top * (1 - pan)) * level;
      r[i] = (base + top * (1 + pan)) * level;
    }
    const source = audio.createBufferSource();
    source.buffer = buffer;
    source.loop = true;
    source.connect(audio.destination);
    return source;
  }
  function clock() { return readClock ? readClock() : {linked:false}; }
  function canUse(s, c, now) {
    if (s.mode !== "jam") return !c.linked;
    return c.linked && Number.isFinite(c.anchor) && c.anchor <= now + 500 && c.anchor > now - 86400000 &&
      Number.isInteger(c.bpm) && c.bpm >= 40 && c.bpm <= 240 &&
      (s.anchor === undefined || (c.bpm === s.bpm && Math.abs(c.anchor - s.anchor) <= 250));
  }
  function update(s) {
    if (s !== run) return;
    const now = performance.now(), c = clock();
    if (document.hidden || !canUse(s, c, now) || now < s.last || now - s.last > 1000 ||
        (s.mode === "utc" && Math.abs(Date.now() - s.utc - (now - s.origin)) > 250) ||
        (s.audio && s.audio.state !== "running")) return stop(lost);
    const dt = Math.min(0.1, (now - s.last) / 1000);
    s.last = now;
    const elapsed = (now - s.start) / 1000;
    if (elapsed >= s.duration) return stop(t("Finished. Choices cleared.", "Fertig. Auswahl gelöscht."));
    const jam = s.mode === "jam";
    const phase = jam ? (now - c.anchor) * c.bpm / 60000 / 16 : elapsed / s.period;
    const wait = phase < 0;
    const pos = wait ? 0 : (phase % 1) * s.period;
    if (wait) cue(t("Get ready", "Gleich geht es los"));
    else if (jam) {
      const phrase = pos < s.rise ? "Phrase · rising" : "Phrase · falling";
      if (s.cue !== phrase && (s.lastCue === undefined || now - s.lastCue >= 500)) {
        s.lastCue = now;
        s.cue = phrase;
        cue(phrase);
      }
    }
    else if (s.pace === "free") cue(breathe);
    else cue(pos < s.rise ? t("Breathe in","Einatmen") : t("Breathe out","Ausatmen"));
    const left = Math.ceil(wait ? -phase * s.period : s.duration - elapsed);
    time((wait ? t("Start in ", "Start in ") : "") + Math.floor(left / 60) + ":" + String(left % 60).padStart(2, "0"));
    if (reduce.matches) freeze();
    if (s.moving) {
      // Limit movement after a clock correction or a late browser callback.
      const desired = 0.35 + 0.62 * shape(pos,s.rise,s.period);
      const step = 0.35 * dt;
      s.scale = s.scale === undefined ? desired : s.scale + Math.min(step, Math.max(-step, desired - s.scale));
      el("orb").style.transform = "scale(" + s.scale + ")";
    }
  }

  async function start(event) {
    event.preventDefault();
    if (run || document.hidden) return;
    const pace = el("pace").value, sound = el("sound").checked;
    const s = {mode:mode.value, pace, duration:Number(el("length").value) * 60};
    const c = clock();
    if (!["solo","utc","jam"].includes(s.mode) || ![120,300,600].includes(s.duration) ||
        !["free","long","short"].includes(pace) || (s.mode !== "solo" && pace === "short") ||
        (s.mode === "jam" && (pace !== "free" || sound))) return stop(lost);
    if (!canUse(s,c,performance.now())) {
      cue(s.mode === "jam" ? "Wait for a stable link and stop microphone sharing first." :
        t("End the connection before starting a private wave.", "Zuerst die Verbindung beenden."));
      el("display").scrollIntoView({block:"center"});
      return;
    }
    s.anchor = c.anchor;
    s.bpm = c.bpm;
    s.period = s.mode === "jam" ? 960 / c.bpm : pace === "short" ? 7 : 10;
    s.rise = s.mode === "jam" ? s.period / 2 : pace === "short" ? 3 : 4;
    if (s.mode === "solo" && el("target").value !== "skip") {
      el("anchor").textContent = el("target").selectedOptions[0].textContent;
      el("anchor").hidden = false;
    }
    if (!colours.has(Number(el("tone").value))) return stop(lost);
    picture();
    s.moving = el("picture").value === "wave" && !reduce.matches;
    el("freeze").hidden = !s.moving;
    run = s;
    form.hidden = true;
    el("stop").hidden = false;
    el("stop").focus();
    el("display").scrollIntoView({block:"center"});
    cue(t("Preparing…", "Wird vorbereitet…"));
    try {
      if (sound) {
        s.audio = new (window.AudioContext || window.webkitAudioContext)();
        s.timeout = setTimeout(() => {
          if (s === run) stop(t("Audio unavailable. Try without sound.", "Audio nicht verfügbar. Versuche es ohne Ton."));
        }, 4000);
        await s.audio.resume();
        if (s !== run) return;
        clearTimeout(s.timeout);
        s.source = makeWave(s.audio, s.rise, s.period);
      }
      s.origin = s.last = performance.now();
      s.utc = Date.now();
      let delay = sound ? 250 : 0;
      if (s.mode === "utc") {
        delay = 10000 - s.utc % 10000;
        if (delay < 250) delay += 10000;
      }
      s.start = s.origin + delay;
      if (s.source) {
        const at = s.audio.currentTime + delay / 1000;
        s.source.start(at);
        s.source.stop(at + s.duration);
      }
      s.interval = setInterval(() => update(s), 50);
      update(s);
    } catch {
      if (s === run) stop(t("Audio unavailable. Try without sound.", "Audio nicht verfügbar. Versuche es ohne Ton."));
    }
  }

  el("picture").onchange = el("tone").onchange = picture;
  el("freeze").onclick = () => { freeze(); el("stop").focus({preventScroll:true}); };
  reduce.addEventListener("change", () => {
    if (reduce.matches) freeze();
    picture();
  });
  mode.onchange = configure;
  form.onsubmit = start;
  el("stop").onclick = () => stop(stopped);
  document.addEventListener("keydown", event => { if (run && event.key === "Escape") stop(stopped); });
  document.addEventListener("visibilitychange", () => { if (document.hidden) stop(stopped, false); });
  window.addEventListener("echoelShield", () => stop(stopped, false));
  window.addEventListener("pagehide", () => stop(stopped, false));
  window.addEventListener("pageshow", () => { if (!run) stop(idle,false); });
  navigator.mediaDevices?.addEventListener?.("devicechange", () => { if (run?.audio) stop(stopped); });
  configure();
  return {active: () => !!run, disconnect: () => { if (run) stop(lost, false); }};
}
