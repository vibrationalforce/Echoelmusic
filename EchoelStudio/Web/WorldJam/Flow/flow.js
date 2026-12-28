"use strict";
// Only the clock already shared with Resonance is read. No media or pad payload.
function attachFlow(readClock, createWorlds) {
  const ui = id => document.getElementById(id);
  const surface = ui("flow-canvas"), button = ui("flow-button"), hint = ui("flow-hint");
  const motion = matchMedia("(prefers-reduced-motion: reduce)");
  let engine, scene, ctx, running = false, onScreen = true, linked = false, anchor, bpm;
  let request = 0, last = -Infinity, prior = -1;
  function show(text) {
    if (hint.textContent !== text) hint.textContent = text;
  }
  function stop(text = "Angehalten. Die Pads bleiben spielbar.") {
    running = false;
    cancelAnimationFrame(request);
    request = 0;
    button.setAttribute("aria-pressed", "false");
    button.textContent = "Strömung starten";
    surface.hidden = true;
    if (engine) engine.clear();
    show(text);
  }
  function ready(clock, time) {
    return Number.isInteger(clock.bpm) && clock.bpm >= 40 && clock.bpm <= 240 &&
      Number.isFinite(clock.anchor) && clock.anchor <= time + 500 && clock.anchor > time - 86400000;
  }
  function schedule() {
    if (running && onScreen && !request) request = requestAnimationFrame(paint);
  }
  function paint() {
    request = 0;
    if (!running || !onScreen) return;
    if (document.hidden || motion.matches) return stop();
    const t = performance.now();
    if (t - last >= 1000 / 15 - 0.1) {
      const current = readClock();
      if (current.linked !== linked || (linked && (!ready(current, t) ||
          current.bpm !== bpm || Math.abs(current.anchor - anchor) > 250))) {
        return stop("Die Zeitbasis hat sich geändert. Sobald die Jam-Uhr bereit ist, neu starten.");
      }
      const elapsed = Math.max(0, t - (linked ? current.anchor : anchor));
      // Calculate phase from the clock on each frame. Skipped draws never queue up.
      const frame = Math.floor(elapsed * bpm * 12 / 60000) % 384;
      if (prior !== frame) {
        try {
          engine.draw(ctx, scene, frame, false);
          surface.hidden = false;
        } catch { return stop("Grafik pausiert. WebGL 2 prüfen. Die Pads bleiben spielbar."); }
        prior = frame;
      }
      last = t;
    }
    schedule();
  }
  button.addEventListener("click", () => {
    if (running) return stop();
    if (document.hidden) return;
    if (motion.matches) return show("Bewegung reduzieren ist aktiv. Das Bild bleibt still.");
    const current = readClock(), t = performance.now();
    linked = current.linked;
    if (linked && !ready(current, t)) return show("Gemeinsame Jam-Uhr noch nicht bereit. Mikrofonfreigabe beenden oder die Verbindung prüfen.");
    bpm = linked ? current.bpm : Number(ui("tempo").value);
    if (!Number.isInteger(bpm) || bpm < 40 || bpm > 240) return show("Unter „Zu zweit“ ein Tempo von 40 bis 240 BPM eingeben.");
    anchor = linked ? current.anchor : t;
    try {
      engine ??= createWorlds();
      scene ??= engine.validate(engine.defaults("strom"));
      ctx ??= surface.getContext("2d", {alpha:false});
      if (!ctx) throw Error();
    } catch { return stop("Keine Grafik verfügbar. Die Pads bleiben spielbar."); }
    prior = -1; last = -Infinity; running = true;
    button.setAttribute("aria-pressed", "true");
    button.textContent = "Strömung stoppen";
    show((linked ? "Gemeinsame Jam-Uhr" : "Solo") + " · " + bpm + " BPM · 8 Takte");
    schedule();
  });
  const pause = () => { if (running) stop(); };
  for (const event of ["pagehide","echoelShield","echoelInactive"]) window.addEventListener(event, pause);
  document.addEventListener("visibilitychange", () => { if (document.hidden) pause(); });
  motion.addEventListener("change", pause);
  if ("IntersectionObserver" in window) {
    const observer = new IntersectionObserver(([entry]) => {
      onScreen = entry.isIntersecting;
      if (onScreen) schedule();
      else { cancelAnimationFrame(request); request = 0; }
    });
    observer.observe(ui("flow-screen"));
  }
}
