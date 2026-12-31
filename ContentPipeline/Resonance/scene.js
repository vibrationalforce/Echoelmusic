// The audio clock, numerical readout and video share the same control model.
(function (root) {
  'use strict';
  const sound = root.EchoelSound;
  const tau = Math.PI * 2;
  const ink = '#0c1117', paper = '#f7f5ea', aqua = '#8ff2da', red = '#ff9274';
  const cues = [
    {start: 0, end: 3.2, text: 'Eine Kurve simuliert den Atem.'},
    {start: 3.2, end: 6.4, text: 'Am höchsten Punkt öffnet sich der Filter.'},
    {start: 6.4, end: 9.6, text: 'Bei halbem Signal wirken nur 4,5 Punkte.'},
    {start: 9.6, end: 12.8, text: 'Die Klangfarbe folgt. Das Tempo bleibt.'}
  ];
  let source = null;
  let portrait;
  function setSource(base64) {
    if (typeof base64 !== 'string' || base64.length !== 1638400)
      throw new RangeError('Expected eight bars of mono PCM16 at 48 kHz');
    const raw = atob(base64);
    if (raw.length !== 1228800) throw new RangeError('Wrong sample count');
    const x = new Float32Array(raw.length / 2);
    for (let i = 0; i < x.length; ++i)
      x[i] = ((raw.charCodeAt(2*i) | (raw.charCodeAt(2*i+1)<<8)) << 16 >> 16) / 32768 *
        Math.min(1,i/240,(x.length-i-1)/240);
    source = x;
  }

  function pcm(samples) {
    const bytes = new Uint8Array(samples.length * 2);
    const view = new DataView(bytes.buffer);
    for (let i = 0; i < samples.length; ++i) {
      if (!Number.isFinite(samples[i])) throw new RangeError('Invalid sample');
      view.setInt16(i*2, Math.round(32767*Math.max(-1, Math.min(1, samples[i]))), true);
    }
    return bytes;
  }
  function renderAudio(duration, rate) {
    const bytes = pcm(sound.render(duration, rate, 1, null, 'studio', source));
    let binary = '';
    for (let i=0; i<bytes.length; i+=8192)
      binary += String.fromCharCode(...bytes.subarray(i,i+8192));
    return btoa(binary);
  }

  // A slice stack of a small record deck. Each layer has the same rotation
  // and a different lift. The stylus indicates the position within the loop.
  function deck(g, t, open) {
    const angle = -0.46 + 0.18*Math.sin(t*tau/12.8);
    const layer = (h, f) => {
      g.save(); g.translate(0,-h); g.scale(1,0.64); g.rotate(angle); f(); g.restore();
    };
    for(let i=0;i<34;i++) layer(i,()=>{
      g.fillStyle = i===33 ? '#c1e3d8' : i<8 ? '#354450' : i%5===0 ? '#466269':'#617d81';
      g.fillRect(-168,-133,336,266);
    });
    for (let i=34;i<=43;i++) layer(i,()=>{
      g.fillStyle=i===43 ? '#192933':'#0e171c';
      g.beginPath(); g.arc(-31,0,121,0,tau); g.fill();
    });
    layer(44,()=>{
      g.translate(-31,0);
      for(let i=45;i<=116;i+=6) {
        g.strokeStyle=i%3?'#5e797a':'#41525c'; g.lineWidth=1.6;
        g.beginPath(); g.arc(0,0,i,0,tau); g.stroke();
      }
      g.rotate(tau*t/6.4);
      g.fillStyle=red; g.beginPath(); g.arc(0,0,39,0,tau); g.fill();
      g.fillStyle=ink; g.fillRect(-4,-4,8,8); g.fillRect(12,-7,14,7);
    });
    layer(51,()=>{
      g.fillStyle=ink; g.fillRect(111,-108,32,32); g.fillRect(128,12,10,98);
      g.strokeStyle='#7d969e'; g.lineWidth=9;
      g.beginPath(); g.moveTo(126,-92);g.lineTo(93,20);g.lineTo(39+23*Math.cos(t*tau/12.8),52); g.stroke();
      g.fillStyle=red;g.fillRect(26+23*Math.cos(t*tau/12.8),44,23,20);
      g.fillStyle='#17546a';g.fillRect(118,95-82*open,30,16);
    });
  }

  // Orthographic projection of contour lines. Every point is constructed
  // here, including occluded back edges. Nothing depends on a frame counter.
  function contours(g,t,open, style) {
    const phase=tau*t/6.4;
    for(let ring=0;ring<48;ring++){
      const v=ring/47;
      const r=style==='tide'?181*(1-0.65*v):144+36*Math.sin(tau*(v-0.25));
      const height=(v-0.5)*(102+122*open);
      g.beginPath();
      for(let j=0;j<=120;j++){
        const a=tau*j/120;
        const wave= Math.sin(3*a+phase+v*2.7)+0.4*Math.cos(5*a-phase*2-v*6);
        const radial=r+(5+open*10)*wave;
        const x=radial*Math.cos(a);
        const y=radial*Math.sin(a)*0.37-height+
          (style==='tide'?1:-1)*wave*(12+10*open)+x*0.1;
        if(!j) g.moveTo(x,y); else g.lineTo(x,y);
      }
      g.closePath();
      g.fillStyle='rgba(12,17,23,0.80)'; g.fill();
      g.strokeStyle=ring===47?red:
        'rgba(143,242,218,'+(0.26+v*0.71)+')';
      g.lineWidth=ring===47?2.3:1.12;g.stroke();
    }
  }

  function draw(g,w,h,t,model,style='shell') {
    g.save();g.translate(w/2,h/2);const scale=Math.min(w/490,h/435);g.scale(scale,scale);
    const open = model.offset===null ? Math.log2(model.cutoff/220)/4 : model.offset/0.18;
    g.strokeStyle='#29353c';g.lineWidth=1;
    g.beginPath();g.arc(0,0,201,0,tau);g.stroke();
    for(let i=0;i<80;i++){
      const a=i/80*tau;
      g.beginPath();g.moveTo(207*Math.cos(a),207*Math.sin(a));
      const r=i%5?210:216;
      g.lineTo(r*Math.cos(a),r*Math.sin(a));g.stroke();
    }
    if(style==='deck') deck(g,t,open);
    else contours(g,t,open,style);
    const a= -Math.PI/2 + tau*(0.1+0.8*open);
    g.fillStyle=red;g.beginPath();g.arc(201*Math.cos(a),201*Math.sin(a),5,0,tau);g.fill();
    g.restore();
  }

  function renderFrame(seconds,width,height) {
    if(!Number.isFinite(seconds)||seconds<0||seconds>12.8||
       ![540,1080].includes(width)||height*9!==width*16) throw new RangeError('Bad frame');
    if(!portrait) portrait=document.createElement('canvas');
    const c=portrait;
    if(c.width!==width||c.height!==height){c.width=width;c.height=height;}
    const g=c.getContext('2d');
    const m=sound.sampleAt(seconds,1,null,'studio');
    g.save();g.scale(width/1080,height/1920);
    g.fillStyle=ink;g.fillRect(0,0,1080,1920);
    function label(s,x,y,size,color=paper,bold=false,max=850){
      g.fillStyle=color;
      g.font=(bold?'bold ':'')+size+'px "DejaVu Sans", sans-serif';
      g.fillText(s,x,y,max);
    }
    const idx=Math.min(3,Math.floor(seconds*10/32));
    label('Echoelmusic',90,156,46,paper,true);
    label(source?'LOKALE SPUR':'TESTSIGNAL',690,154,26,aqua,false,278);
    label('Atem und Filter',88,289,88,paper,true);
    label('Simulation    /    150 BPM    /    8 Takte',92,355,36,'#afc6c8');
    g.save();g.translate(20,394);draw(g,984,854,seconds,m,'shell');g.restore();
    label('ATEMKURVE',96,1317,27,'#afc6c8');
    label('FILTERVERSATZ',530,1317,27,'#afc6c8');
    label(Math.round(100*m.breath)+' %',90,1406,69,aqua,true);
    label('+'+(100*m.offset).toFixed(1).replace('.',',')+' Pkt.',526,1406,69,red,true);
    for(let i=0;i<4;i++){g.fillStyle=i===idx?aqua:'#324149';g.fillRect(92+i*207,1470,191,6);}
    const lines=[
      ['Eine Kurve simuliert','den Atem.'],
      ['Am höchsten Punkt','öffnet sich der Filter.'],
      ['Bei halbem Signal wirken','nur 4,5 Punkte.'],
      ['Die Klangfarbe folgt.','Das Tempo bleibt.']
    ][idx];
    label(lines[0],90,1575,52,paper,true,828);label(lines[1],90,1643,52,paper,true,828);
    g.restore();
    return c.toDataURL('image/jpeg',0.96);
  }
  const api=Object.freeze({draw,renderFrame,renderAudio,pcm,cues,setSource});
  if(typeof module!=='undefined'&&module.exports) module.exports=api;
  else root.EchoelLab=api;
})(globalThis);
