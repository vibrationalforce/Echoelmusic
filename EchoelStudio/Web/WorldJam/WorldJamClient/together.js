"use strict";

function studioTogether({ui,audio,enableAudio,link}) {
  const author = JamMedia.uid().replaceAll("-","").slice(0,24);
  const names = ["Lead","Bass"], history = [], renders = [null,null], picks = [0,0];
  let offered = 0;
  const note = p => ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][p%12]+(Math.floor(p/12)-1);
  const spell = value => value.length ? value.map(note).join(" + ") : "Rest";
  const track = () => Number(ui("lane").value);
  const start = () => 64*track()+16*Number(ui("bar").value);
  const notice = message => { ui("score-note").textContent = message; };
  const problem = error => notice(error.message || "Could not complete the edit.");
  const tempo = () => Number(ui("tempo").value);
  const validTempo = n => Number.isInteger(n) && n>=40 && n<=240;
  let state = JamScore.empty(), peer = null, mode = "closed", version = 0;
  let bouncing = false, playing = false, timer, last = -1, begins = 0, rejoin = false, localAnchor, request = 0;
  const voices = new Set(), steps = [];
  const signature = t => JamScore.conflicts(state).some(i => Math.floor(i/64)===t) ? null :
    JSON.stringify([tempo(),JamScore.lane(state,t)]);
  const sound = t => renders[t]?.media;
  const button = (label,fn) => {
    const b = document.createElement("button");
    b.textContent = label;
    b.onclick = fn;
    return b;
  };
  function stopVoices() {
    for (const voice of voices) { try { voice.stop(); } catch { /* ended */ } }
    voices.clear();
  }
  function stop() {
    ++request;
    clearInterval(timer);
    playing = false;
    stopVoices();
    ui("run-score").textContent = "Play loop";
    ui("run-score").setAttribute("aria-pressed","false");
    for (const b of steps) b.classList.remove("playing");
  }

  function playNode(node,at,duration,level,from = 0) {
    const ctx = node.context, gain = ctx.createGain(), end = at+duration;
    const fade = Math.min(0.005,duration/3);
    gain.gain.setValueAtTime(0,at);
    gain.gain.linearRampToValueAtTime(level,at+fade);
    gain.gain.setValueAtTime(level,end-fade);
    gain.gain.linearRampToValueAtTime(0,end);
    node.connect(gain).connect(ctx.destination);
    if (ctx === audio()) voices.add(node);
    node.onended = () => { voices.delete(node); node.disconnect(); gain.disconnect(); };
    node.start(at,from);
    node.stop(end);
  }
  function chord(notes,t,at,length,ctx=audio()) {
    if (ctx === audio() && voices.size>30) return;
    for (const p of notes) {
      const osc = ctx.createOscillator();
      osc.type = t ? "sine" : "triangle";
      osc.frequency.value = 440 * 2 ** ((p-69)/12);
      playNode(osc,at,length,0.085/Math.sqrt(notes.length));
    }
  }
  function playRender(ctx,buffer,at,seconds,from = 0) {
    if (from >= buffer.duration) return;
    const src = ctx.createBufferSource();
    src.buffer = buffer;
    playNode(src,at,Math.min(buffer.duration-from,seconds),0.38,from);
  }
  function schedule() {
    const ctx = audio(), clock = link();
    if (ctx?.state!=="running") {
      stop();
      return notice("Playback paused. Check the audio output.");
    }
    // The loop belongs to this player. Without the partner it goes on from the last shared beat.
    const now = performance.now(), stepMs = 15000/tempo();
    if (clock.anchor!==null) {
      // A device that slept counts the steps from elsewhere. Carry the last one over, or the loop
      // stays silent until the new count has caught up. Nothing of the old count sounds on: a chosen
      // sound goes on at its own place in the new count, not only with the next round.
      const moved = Math.round((localAnchor-clock.anchor)/stepMs);
      if (moved) { last += moved; begins += moved; stopVoices(); rejoin = true; }
      localAnchor = clock.anchor;
    }
    const relative = (now-localAnchor)/stepMs;
    const current = Math.floor(relative);
    // While the loop waits for bar 1 nothing sounds, so no step reads as playing.
    for (let i=0;i<16;i++) steps[i].classList.toggle("playing",current>=Math.max(0,begins) && current%64===(start()%64)+i);
    // Never replay an old tick when the browser wakes or the offset changes.
    const first = Math.max(last+1,0,Math.ceil(relative+4/stepMs));
    for (let tick=first; (tick-relative)*stepMs<=125; tick++) {
      const index = tick%64, at = ctx.currentTime+(tick-relative)*stepMs/1000;
      for (let t=0;t<2;t++) {
        const render = renders[t];
        if (render) {
          if (index===0 || rejoin) {
            playRender(ctx,render.buffer,at,stepMs*(64-index)/1000,stepMs*index/1000);
          }
        } else {
          const values = JamScore.choices(state,t*64+index);
          if (values.length===1) chord(values[0],t,at,stepMs*0.0009);
        }
      }
      rejoin = false;
      last = tick;
    }
  }
  ui("run-score").onclick = async () => {
    if (playing) return stop();
    if (!validTempo(tempo())) return notice("Choose a whole tempo from 40 to 240 BPM.");
    const id = ++request;
    try {
      await enableAudio();
      if (request!==id) return;
      for (const r of renders) if (r && !r.buffer) r.buffer = JamMedia.buffer(audio(),r.media);
      const clock = link();
      if (clock.connected && clock.anchor===null) return notice("Wait for the shared clock, then tap Play loop.");
      const step = 15000/tempo();
      localAnchor = clock.connected ? clock.anchor : performance.now()+70;
      const next = Math.max(0, Math.ceil((performance.now()+35-localAnchor)/step));
      // A render must start at its first sample on the next four-bar boundary.
      last = (renders.some(Boolean) ? Math.ceil(next/64)*64 : next)-1;
      begins = last+1;
      playing = true;
      ui("run-score").setAttribute("aria-pressed","true");
      ui("run-score").textContent = "Stop loop";
      notice(renders.some(Boolean) && clock.connected ? "Waiting for bar 1, then looping." : "Playing four bars locally.");
      timer = setInterval(schedule,25);
      schedule();
    } catch (e) { stop(); problem(e); }
  };
  function checkRenders() {
    for (const t of [0,1]) {
      if (renders[t] && renders[t].stamp!==signature(t)) {
        renders[t] = null;
        stop();
        notice(names[t]+" changed. Stopped the old render and restored the synth.");
      }
    }
  }
  function install(t,media) {
    const stamp = signature(t);
    if (!stamp) throw Error("Resolve this track’s conflicts before attaching audio.");
    stop();
    renders[t] = {media,buffer:null,stamp};
    draw();
    notice(names[t]+" render loaded. Start the loop to listen.");
  }
  function adopt(next) {
    if (JamScore.same(state,next)) return;
    state = next;
    version++;
    checkRenders();
    draw();
  }
  function commit(i,value,remember=true) {
    try {
      const before = JamScore.choices(state,i), next = JamScore.edit(state,author,i,value);
      if (remember && before.length===1) {
        history.push({i,before:before[0],predecessor:state.cells[i],after:next.cells[i]});
        if (history.length>128) history.shift();
      }
      notice(names[Math.floor(i/64)]+", bar "+(1+Math.floor(i%64/16))+", step "+(i%16+1)+": "+spell(value));
      adopt(next);
      peer?.change();
    } catch(e) { problem(e); }
  }
  ui("undo-score").onclick = () => {
    const action = history.pop();
    if (!action) return;
    if (!JamScore.same(action.after,state.cells[action.i])) {
      notice("This step has a newer edit. It was kept.");
      return draw();
    }
    commit(action.i,action.before,false);
    // A successive undo of the same step may target our replacement dot only
    // when it is a direct local predecessor, never a collaborator’s write.
    const previous = history.slice().reverse().find(h => h.i===action.i);
    if (previous && JamScore.same(previous.after,action.predecessor)) previous.after = state.cells[action.i];
  };
  function review(i) {
    const choices = JamScore.choices(state,i), t = Math.floor(i/64);
    ui("review-title").textContent = names[t]+" · Bar "+(1+Math.floor(i%64/16))+" · Step "+(i%16+1);
    const box = ui("versions");
    box.replaceChildren();
    for (const value of choices) {
      const row = document.createElement("div");
      row.className = "actions";
      if (value.length) row.append(button("Hear "+spell(value),async () => {
        try { await enableAudio(); chord(value,t,audio().currentTime,0.28); } catch(e) { problem(e); }
      }));
      row.append(button("Keep "+spell(value),() => commit(i,value)));
      box.append(row);
    }
    const both = [...new Set(choices.flat())].sort((a,b)=>a-b);
    if (both.length<=4 && !choices.some(v=>JamScore.same(v,both))) {
      box.append(button("Keep chord · "+spell(both),() => commit(i,both)));
    }
  }
  function draw() {
    const conflicts = JamScore.conflicts(state);
    ui("undo-score").disabled = !history.length;
    ui("export-score").disabled = !!conflicts.length;
    for (const id of ["save-float","bounce"]) ui(id).disabled = bouncing || !!conflicts.length;
    ui("review-count").textContent = conflicts.length ?
      conflicts.length+" steps to review. These steps stay silent until you choose." :
      Object.keys(state.cells).filter(i=>JamScore.choices(state,i)[0].length).length+" active steps · four bars";
    ui("conflict").hidden = !conflicts.length;
    if (conflicts.length) review(conflicts[0]);
    for (let j=0;j<16;j++) {
      const b = steps[j], values = JamScore.choices(state,start()+j);
      const conflict = values.length>1, active = !!values[0].length;
      const number = document.createElement("span");
      number.textContent = String(j+1).padStart(2,"0");
      b.replaceChildren(number,conflict ? "Review" : active ? spell(values[0]) : "·");
      b.classList.toggle("review",conflict);
      b.setAttribute("aria-label",names[track()]+", bar "+(1+Number(ui("bar").value))+", step "+(j+1)+", "+
        (conflict ? "review edits" : spell(values[0])));
      b.setAttribute("aria-pressed",conflict ? "mixed" : String(active));
    }
    const media = sound(track());
    ui("send-wav").disabled = !media || mode!=="sharing";
    ui("clear-wav").disabled = !media;
    ui("sound-note").textContent = names[track()] + (media ?
      " · Render · "+(media.frames/media.rate).toFixed(2)+" s · "+media.rate+" Hz · "+media.bits+" bit"+(media.peak>1 ? " · Preview level reduced" : "") : " · Local synth");
  }
  for (let j=0;j<16;j++) {
    const b = button("",() => {
      const i = start()+j, old = JamScore.choices(state,i), p = Number(ui("pitch").value);
      if (old.length>1) {
        review(i);
        ui("versions").querySelector("button").focus();
        return;
      }
      commit(i,JamScore.same(old[0],[p]) ? [] : [p]);
    });
    steps.push(b);
    ui("steps").append(b);
  }
  for (let p=24;p<=96;p++) ui("pitch").add(new Option(note(p),String(p)));
  ui("pitch").value = "60";
  ui("lane").onchange = () => { ui("pitch").value = track() ? "36" : "60"; draw(); };
  ui("bar").onchange = draw;
  const tempoChanged = () => { stop(); checkRenders(); draw(); };
  ui("tempo").addEventListener("input",tempoChanged);
  ui("wav").onchange = async event => {
    const input = event.target, file = input.files[0], t = track(), stamp = signature(t);
    input.value = "";
    if (!file) return;
    // The last choice for a track wins, not the file that loads slowest.
    const pick = ++picks[t];
    try {
      if (file.size>JamMedia.limit+65536 || !validTempo(tempo())) throw Error("Check the tempo and WAV length.");
      const media = JamMedia.parse(new Uint8Array(await file.arrayBuffer()),tempo());
      if (pick!==picks[t]) return;
      if (stamp!==signature(t)) return notice("The track changed. Select the matching render again.");
      install(t,media);
    } catch(e) { if (pick===picks[t]) problem(e); }
  };
  ui("clear-wav").onclick = () => { stop(); ++picks[track()]; renders[track()] = null; draw(); notice("Local synth restored."); };
  ui("send-wav").onclick = () => peer?.offer(track(),sound(track()));
  // Accepting is the choice for this track. Its transfer may end after a newer one was made.
  ui("accept-wav").onclick = () => { if (peer?.reply(true)) ++picks[offered]; };
  ui("decline-wav").onclick = () => peer?.reply(false);
  ui("share-score").onclick = () => peer?.invite();
  function setMode(next) {
    mode = next;
    const labels = {closed:"Private · connect above to share",available:"Connected · notes private",
      waiting:"Waiting for agreement",sharing:"Sharing edits · both tracks"};
    ui("sync-mode").textContent = labels[next];
    ui("share-score").disabled = next==="closed";
    ui("share-score").textContent = ["waiting","sharing"].includes(next) ? "Stop sharing notes" : "Merge & share notes";
    ui("load-score").disabled = next!=="closed";
    if (next==="closed") ui("offer-panel").hidden = true;
    draw();
  }
  function attach(channel, bulkDelay, held) {
    peer = JamSync.bind(channel,{
      read:()=>state, tempo, signature, sound, notice, install, mode:setMode, bulkDelay, held,
      merge(other) {
        if ((other?.clock?.[author]||0) > (state.clock[author]||0)) throw Error("Invalid writer.");
        adopt(JamScore.merge(state,other));
      },
      offer(p) {
        ui("offer-panel").hidden = !p;
        if (p) offered = p.t;
        if (p) ui("offer-text").textContent = "Replace your "+names[p.t]+" sound with your partner’s render ("+
          Math.ceil(p.size/1024)+" KiB)? You keep the notes.";
      }
    });
  }
  function detach(keepLoop) { if (!keepLoop) stop(); peer?.close(); peer = null; setMode("closed"); }
  function download(name,blob) {
    // Embedded Apple browsers can hand a local file to the native Share sheet.
    const appleTouch = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
      (navigator.platform==="MacIntel" && navigator.maxTouchPoints>1);
    if (navigator.share && navigator.canShare && appleTouch) {
      const files = [new File([blob],name,{type:blob.type})];
      if (navigator.canShare({files})) {
        navigator.share({files}).catch(e => notice(e.name==="AbortError" ? "Save cancelled." : "Share unavailable. Use the portable browser version."));
        return;
      }
    }
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = name;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(()=>URL.revokeObjectURL(a.href),60000);
  }
  ui("save-score").onclick = () => {
    if (!validTempo(tempo())) return notice("Choose a whole tempo from 40 to 240 BPM.");
    download("Together-"+Date.now()+".json",new Blob([JSON.stringify({bpm:tempo(),state})],{type:"application/json"}));
  };
  ui("load-score").onchange = async event => {
    const input = event.target, file = input.files[0], before = version;
    input.value = "";
    if (!file) return;
    try {
      if (file.size>16000) throw Error("Revision is too large.");
      const data = JSON.parse(await file.text());
      if (link().connected || peer || version!==before || !validTempo(data.bpm)) throw Error("Merge offline with a valid tempo.");
      if (Object.keys(state.cells).length && tempo()!==data.bpm) throw Error("Match the revision tempo before merging.");
      const next = JamScore.merge(state,data.state);
      ui("tempo").value = data.bpm;
      tempoChanged();
      adopt(next);
      notice("Revision merged locally. Audio stays separate.");
    } catch { notice("Could not merge. Check the revision and tempo, then disconnect and try again."); }
  };
  async function bounce(bits) {
    if (bouncing || JamScore.conflicts(state).length) return;
    if (!validTempo(tempo())) return notice("Choose a whole tempo from 40 to 240 BPM.");
    bouncing = true;
    draw();
    try {
      // Snapshot the graph before yielding. Future edits and live voices stay out.
      const bpm = tempo(), rate = 48000, step = 15/bpm, frames = Math.round(64*step*rate);
      const ctx = new OfflineAudioContext(2,frames,rate);
      for (const t of [0,1]) {
        const media = sound(t);
        if (media) playRender(ctx,JamMedia.buffer(ctx,media,{preserveHeadroom:bits===32}),0,64*step);
        else JamScore.lane(state,t).forEach((v,i)=>chord(v,t,i*step,0.9*step,ctx));
      }
      const result = await ctx.startRendering();
      const name = "Together-"+bpm+"bpm"+(bits===32 ? "-float32" : "")+".wav";
      download(name,new Blob([JamMedia.mixWav(result,bits)],{type:"audio/wav"}));
      notice(bits===32 ? "Rendered a 48 kHz float mix. Keep the song ZIP for the original audio." :
        "Rendered a 48 kHz, 16-bit listening copy.");
    } catch (e) { problem(e); }
    finally { bouncing = false; draw(); }
  }
  ui("save-float").onclick = () => bounce(32);
  ui("bounce").onclick = () => bounce(16);
  ui("export-score").onclick = () => {
    try {
      if (!validTempo(tempo())) throw Error("Choose a whole tempo from 40 to 240 BPM.");
      download("Together.echoel.zip",JamMedia.project(state,tempo(),[sound(0),sound(1)]));
    } catch(e) { problem(e); }
  };
  draw();
  return {attach,detach,tempoChanged,resume:() => peer?.change()};
}
