(function(){
  'use strict';
  const byId = id=>document.getElementById(id);
  const duration=12.8, rate=48000;
  const canvas=byId('figure'), g=canvas.getContext('2d');
  const media=matchMedia('(prefers-reduced-motion: reduce)');
  const steps=Array.from(document.querySelectorAll('article'));
  const lines=[
    'Bei 50 % Eingang öffnet sich der Filter um 4,5 Prozentpunkte.',
    'Bei 100 % Eingang sind es 18 Prozentpunkte. Schalte die Modulation zum Vergleich aus.',
    'Ohne Eingang bleibt der Filter bei seinem Ausgangswert. Die Frequenz im Beispiel beträgt 220 Hertz.'
  ];
  let ctx, playing=null, origin=0, paused=0, timer, raf, currentStep=0;
  let generation=0, fileRequest=0, active=true, input=null, lastDraw=-1;
  const status=s=>{ byId('status').textContent=s; };
  const time=()=> playing ? Math.max(0,ctx.currentTime-origin)%duration : paused;
  const isLost=()=>byId('source').value==='lost';
  function settings(){
    const manual=byId('source').value==='hand' ? Number(byId('manual').value)/100 : isLost()?0:null;
    return [active&&!isLost()?Number(byId('depth').value)/100:0,manual,byId('mode').value];
  }
  function draw(force=false){
    const t=time(), state=EchoelSound.sampleAt(t,...settings());
    const still=byId('still').checked;
    if(force||(!still && t!==lastDraw)){
      g.clearRect(0,0,canvas.width,canvas.height);
      EchoelLab.draw(g,canvas.width,canvas.height,still?0:t,state,trial||byId('style').value);
      lastDraw=t;
    }
    const set=(id,x)=>{if(byId(id).textContent!==x)byId(id).textContent=x;};
    set('amount',isLost()?'Fehlt':Math.round(100*state.breath)+' %');
    set('hz',Math.round(state.cutoff)+' Hz');
    set('effect',state.offset===null?'Abstand':'Versatz');
    const semis=12*Math.log2(state.cutoff/880);
    set('offset',state.offset===null ? (semis>0?'+':'')+semis.toFixed(1).replace('.',',')+' HT' :
      '+'+(100*state.offset).toFixed(1).replace('.',',')+' Pkt.');
  }
  function tick(now){
    if(!playing)return;
    const reduce=byId('still').checked;
    if(!tick.previous||now-tick.previous>=(reduce?300:40)){
      draw();tick.previous=now;
    }
    raf=requestAnimationFrame(tick);
  }
  function audio(){return EchoelSound.render(duration,rate,...settings(),input);}
  function fade(node,at){
    if(!node)return;
    const gain=node.level.gain;
    if(typeof gain.cancelAndHoldAtTime==='function')gain.cancelAndHoldAtTime(at);
    else {
      const current=gain.value;
      gain.cancelScheduledValues(at);gain.setValueAtTime(current,at);
    }
    gain.linearRampToValueAtTime(0,at+0.022);
    node.src.stop(at+0.024);
  }
  function swap(){
    const samples=audio();
    const src=ctx.createBufferSource(), level=ctx.createGain();
    src.buffer=ctx.createBuffer(1,samples.length,rate);
    src.buffer.getChannelData(0).set(samples);
    src.loop=true;src.connect(level);level.connect(ctx.destination);
    const start=ctx.currentTime+0.012;
    if(!playing) origin=start-paused;
    level.gain.value=0;
    level.gain.setValueAtTime(0,start);
    level.gain.linearRampToValueAtTime(0.65,start+0.022);
    src.onended=()=>{src.disconnect();level.disconnect();};
    src.start(start,(start-origin)%duration);
    fade(playing,start);playing={src,level};
  }
  function stop(message='Pausiert.'){
    ++generation;clearTimeout(timer);timer=null;cancelAnimationFrame(raf);
    if(playing){paused=time();fade(playing,ctx.currentTime);playing=null;}
    byId('play').textContent='Abspielen';status(message);draw(true);
  }
  async function toggle(){
    if(playing || byId('play').textContent==='Abbrechen'){stop();return;}
    if(window.speechSynthesis)window.speechSynthesis.cancel();
    const attempt=++generation;
    byId('play').textContent='Abbrechen';status('Audio wird vorbereitet …');
    try{
      if(!ctx||ctx.state==='closed'){
        const Engine=window.AudioContext||window.webkitAudioContext;
        ctx=new Engine();
        ctx.onstatechange=()=>{if(playing && ctx.state!=='running')stop('Audio unterbrochen. Zum Fortsetzen abspielen.');};
      }
      await ctx.resume();
      if(attempt!==generation||document.hidden)return;
      if(ctx.state!=='running')throw Error('Audio unavailable');
      swap();byId('play').textContent='Pause';
      status(input?'Deine Spur läuft lokal.':'Das Testsignal läuft.');
      raf=requestAnimationFrame(tick);
    }catch(e){if(attempt===generation)stop('Audio ist nicht verfügbar. Bitte im Browser erneut abspielen.');}
  }
  function sync(){
    byId('manualBox').hidden=byId('source').value!=='hand';
    byId('depthValue').value=byId('depth').value+' %';
    byId('handValue').value=byId('manual').value+' %';
    byId('ab').setAttribute('aria-pressed',String(active));
    byId('ab').textContent='Modulation '+(active?'an':'aus');
    draw(true);
    // A continuous drag must still update the sound before release.
    if(playing && !timer)timer=setTimeout(()=>{
      timer=null;
      try{swap();}catch(e){stop('Klangwechsel fehlgeschlagen. Bitte erneut abspielen.');}
    },85);
  }
  function graph(index){
    const c=byId('curve'), plot=c.getContext('2d');
    plot.clearRect(0,0,c.width,c.height);
    plot.strokeStyle='#36454e'; plot.lineWidth=2;
    for(let i=0;i<5;i++){plot.beginPath();plot.moveTo(20,18+i*57);plot.lineTo(780,18+i*57);plot.stroke();}
    const y=x=>246-228*EchoelSound.sampleAt(0,1,x).offset/0.18;
    const value=[0.5,1,0][index];
    plot.strokeStyle='#8ff2da';plot.lineWidth=6;
    plot.beginPath();
    for(let i=0;i<=100;i++) plot.lineTo(20+7.6*i,y(i/100));
    plot.stroke();plot.fillStyle='#ff9274';plot.beginPath();
    plot.arc(20+760*value,y(value),13,0,Math.PI*2);plot.fill();
    plot.fillStyle='#f7f5ea';plot.font='bold 34px sans-serif';
    plot.fillText(['50 %  →  +4,5','100 %  →  +18,0','–  →  +0,0'][index],30,67);
  }
  function select(index){
    graph(index);
    currentStep=index;
    byId('explain').textContent=lines[index];
    steps.forEach((s,i)=>{
      byId('meter').children[i].classList.toggle('active',i===index);
      if(i===index)s.setAttribute('aria-current','step');else s.removeAttribute('aria-current');
    });
    if(window.speechSynthesis)window.speechSynthesis.cancel();
    byId('speechStatus').textContent='';
  }
  function example(index){
    select(index);active=true;
    byId('source').value=index===2?'lost':'hand';
    byId('mode').value='studio';byId('depth').value='100';
    if(index!==2)byId('manual').value=index===1?'100':'50';
    sync();
    byId('play').focus();
    byId('name').scrollIntoView({block:'center'});
    status(lines[index]);
  }
  byId('play').onclick=toggle;
  byId('ab').onclick=()=>{active=!active;sync();};
  for(const name of ['manual','depth'])byId(name).oninput=sync;
  for(const name of ['source','mode'])byId(name).onchange=sync;
  const styles=['shell','tide','deck'];
  let trial=null, prior=null;
  function showTrial(name){
    trial=name;
    byId('decision').hidden=!name;
    byId('try').hidden=!!name;
    byId('idea').textContent=name?({
      tide:'Gezeiten. Die Schichten ziehen sich wie Wasserlinien zusammen.',
      deck:'Plattenspieler. Am Regler lässt sich die Filterbewegung ablesen.',
      shell:'Schallkörper. Die Kontur wächst mit dem Filterversatz.'
    })[name]:'';
    draw(true);
  }
  byId('try').onclick=()=>{
    const current=byId('style').value;
    const options=styles.filter(name=>name!==current&&name!==prior);
    const choice=options.includes('deck')&&byId('source').value==='hand'?'deck':options[0];
    prior=choice;showTrial(choice);byId('keep').focus();
    canvas.scrollIntoView({block:'center'});
  };
  byId('keep').onclick=()=>{byId('style').value=trial;showTrial(null);byId('try').focus();};
  byId('discard').onclick=()=>{showTrial(null);byId('try').focus();};
  byId('style').onchange=()=>showTrial(null);
  byId('still').onchange=()=>draw(true);
  byId('still').checked=media.matches;
  const motion=()=>{if(media.matches){byId('still').checked=true;byId('scroll').checked=false;draw(true);}};
  if(media.addEventListener)media.addEventListener('change',motion);else media.addListener(motion);
  byId('reset').onclick=()=>{
    fileRequest++;byId('save').disabled=false;byId('fileStatus').textContent='';
    stop('Zurückgesetzt. Deine Audioquelle bleibt ausgewählt.');
    paused=0;active=true;byId('depth').value=100;byId('source').value='auto';
    byId('manual').value=50;byId('mode').value='studio';byId('style').value='shell';
    byId('scroll').checked=false;prior=null;showTrial(null);select(0);sync();byId('play').focus();
  };
  byId('file').onchange=async e=>{
    const f=e.target.files[0];if(!f)return;
    const request=++fileRequest;e.target.value='';
    byId('save').disabled=true;byId('fileStatus').textContent='Datei wird geprüft …';
    try{
      if(f.size>4194304)throw Error('Too large');
      const samples=EchoelWave.read(await f.arrayBuffer());
      if(request!==fileRequest)return;
      byId('fileStatus').textContent='';stop('Deine Spur ist bereit.');input=samples;paused=0;
      byId('origin').textContent='Lokal geladen · '+f.name;
      byId('clear').disabled=false;sync();
    }catch(err){
      if(request===fileRequest)byId('fileStatus').textContent='Quelle bleibt erhalten. Bitte 12,8 s PCM16-WAV mit 48 kHz wählen.';
    }
    finally{if(request===fileRequest)byId('save').disabled=false;}
  };
  byId('clear').onclick=()=>{
    fileRequest++;byId('save').disabled=false;byId('fileStatus').textContent='';stop('Testsignal bereit.');input=null;paused=0;byId('clear').disabled=true;
    byId('origin').textContent='Aktiv ist das technische Testsignal. Nur für die interne Probe.';sync();
  };
  byId('save').onclick=()=>{
    try{
      const data=EchoelWave.write(EchoelLab.pcm(audio()));
      const a=document.createElement('a');
      a.href=URL.createObjectURL(new Blob([data],{type:'audio/wav'}));
      a.download=input?'Echoelmusic-Filter.wav':'Echoelmusic-Pruefsignal.wav';
      document.body.appendChild(a);a.click();a.remove();
      setTimeout(()=>URL.revokeObjectURL(a.href),60000);
      byId('fileStatus').textContent='WAV zum Speichern vorbereitet. 48 kHz, Mono, 16 Bit.';
    }catch(e){byId('fileStatus').textContent='WAV konnte hier nicht gespeichert werden.';}
  };
  steps.forEach((el,i)=>el.querySelector('button').onclick=()=>example(i));
  function focusStep(){
    if(!byId('scroll').checked)return;
    const mid=innerHeight/2;
    const boxes=steps.map(s=>s.getBoundingClientRect());
    if(boxes[0].top>mid||boxes[2].bottom<mid)return;
    const next=boxes.findIndex(b=>b.bottom>mid);
    if(next>=0&&next!==currentStep)select(next);
  }
  window.addEventListener('scroll',focusStep,{passive:true});
  byId('scroll').onchange=focusStep;
  byId('speak').onclick=()=>{
    const s=window.speechSynthesis, label=byId('speechStatus');
    if(s&&s.speaking){s.cancel();label.textContent='Vorlesen beendet.';return;}
    const voice=s&&s.getVoices().find(v=>v.localService&&/^de(-|_|$)/i.test(v.lang));
    if(!voice){label.textContent='Keine lokale deutsche Stimme verfügbar. Der Text steht darüber.';return;}
    if(playing||byId('play').textContent==='Abbrechen')stop('Zum Vorlesen pausiert.');
    const msg=new SpeechSynthesisUtterance(lines[currentStep]);
    msg.lang=voice.lang;msg.voice=voice;
    msg.onerror=()=>{label.textContent='Vorlesen ist auf diesem Gerät nicht verfügbar.';};
    s.speak(msg);
  };
  function hide(){
    stop('Pausiert. Zum Fortsetzen abspielen.');
    if(window.speechSynthesis)window.speechSynthesis.cancel();
  }
  document.addEventListener('visibilitychange',()=>{if(document.hidden)hide();});
  window.addEventListener('pagehide',hide);
  select(0);sync();
})();
