"use strict";

// Read only PCM samples. Never transfer WAV tags, file paths or plug-in data.
const JamMedia = (() => {
  const limit = 9216000; // 4 bars, 40 BPM, 48 kHz, stereo, float32
  const assert = ok => { if (!ok) throw Error("Use a mono or stereo PCM16, PCM24 or float32 WAV, 22.05–48 kHz, up to four bars."); };
  function parse(bytes,bpm) {
    const view = new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
    const u32 = i => view.getUint32(i,true), u16 = i => view.getUint16(i,true);
    const tag = i => String.fromCharCode(...bytes.subarray(i,i+4));
    assert(bytes.length >= 44 && bytes.length <= limit+65536 && tag(0)==="RIFF" &&
           u32(4)===bytes.length-8 && tag(8)==="WAVE");
    let channels, rate, pcm, bits, alignment;
    for (let i=12; i+8<=bytes.length;) {
      const type = tag(i), len = u32(i+4), p = i+8;
      assert(p+len <= bytes.length);
      if (type==="fmt ") {
        assert(!channels && len>=16);
        bits = u16(p+14);
        assert((u16(p)===1 && [16,24].includes(bits)) || (u16(p)===3 && bits===32));
        channels = u16(p+2);
        rate = u32(p+4);
        alignment = channels*bits/8;
        assert([1,2].includes(channels) && rate>=22050 && rate<=48000 &&
               u16(p+12)===alignment && u32(p+8)===rate*alignment);
      } else if (type==="data") {
        assert(!pcm && len>0 && len<=limit);
        pcm = bytes.slice(p,p+len);
      }
      i = p + len + (len%2);
    }
    assert(channels && pcm && !(pcm.length%alignment));
    const frames = pcm.length/alignment;
    assert(frames <= Math.ceil(960*rate/bpm));
    // Keep overs in the project and float mix. Only the live audition and
    // 16-bit listening copy reduce peaks, with one factor for both channels.
    let peak = 1;
    if (bits===32) {
      const samples = new DataView(pcm.buffer);
      for (let i=0;i<pcm.length;i+=4) peak = Math.max(peak,Math.abs(samples.getFloat32(i,true)));
      assert(Number.isFinite(peak));
    }
    return {channels,rate,frames,bits,pcm,peak};
  }
  function wav({channels,rate,pcm,bits=16}) {
    const float = bits===32, offset = float ? 58 : 44, align = channels*bits/8;
    const out = new Uint8Array(offset+pcm.length+(pcm.length%2)), v = new DataView(out.buffer);
    const tag = (i,s) => out.set(new TextEncoder().encode(s),i);
    const u32 = (i,x) => v.setUint32(i,x,true), u16 = (i,x) => v.setUint16(i,x,true);
    tag(0,"RIFF"); u32(4,out.length-8); tag(8,"WAVEfmt "); u32(16,float ? 18 : 16);
    u16(20,float ? 3 : 1); u16(22,channels); u32(24,rate); u32(28,rate*align);
    u16(32,align); u16(34,bits);
    if (float) { tag(38,"fact"); u32(42,4); u32(46,pcm.length/align); }
    tag(offset-8,"data"); u32(offset-4,pcm.length); out.set(pcm,offset);
    return out;
  }
  function buffer(ctx,media,{preserveHeadroom=false}={}) {
    const {channels,frames,rate,pcm,bits,peak} = media, out = ctx.createBuffer(channels,frames,rate);
    const view = new DataView(pcm.buffer,pcm.byteOffset,pcm.byteLength);
    for (let c=0;c<channels;c++) {
      const samples = out.getChannelData(c);
      for (let i=0;i<frames;i++) {
        const j = (i*channels+c)*bits/8;
        if (bits===16) samples[i] = view.getInt16(j,true)/32768;
        else if (bits===24) samples[i] = (view.getInt8(j+2)*65536+view.getUint16(j,true))/8388608;
        else samples[i] = view.getFloat32(j,true)/(preserveHeadroom ? 1 : peak);
      }
    }
    return out;
  }

  // Only for the offline mix. No input from the microphone or a network decoder.
  // Keep the exact finite float32 values, including over-range samples. A new
  // four-bar mix can differ from its sources. The ZIP always uses the source PCM.
  function mixWav(render,bits) {
    if (render.numberOfChannels!==2 || ![16,32].includes(bits)) throw Error("Invalid mix format.");
    const bytes = bits/8, pcm = new Uint8Array(render.length*2*bytes);
    const view = new DataView(pcm.buffer);
    for (const c of [0,1]) {
      const channel = render.getChannelData(c);
      for (let i=0;i<render.length;i++) {
        const x = channel[i], offset = (2*i+c)*bytes;
        if (!Number.isFinite(x)) throw Error("Invalid sample. Mix not saved.");
        if (bits===32) view.setFloat32(offset,x,true);
        else view.setInt16(offset,Math.max(-32768,Math.min(32767,Math.round(32768*x))),true);
      }
    }
    return wav({channels:2,rate:render.sampleRate,pcm,bits});
  }

  // Small stored ZIP for local exports. Fixed ASCII names only. No untrusted
  // archive input, path parsing, external scripts or network dependencies.
  const crcTable = Uint32Array.from({length:256},(_,x) => {
    for(let i=0;i<8;i++) x = (x>>>1) ^ ((x&1) ? 0xedb88320 : 0);
    return x;
  });
  function zip(files) {
    let offset = 0, central = 0;
    const body = [], directory = [];
    for (const [path,bytes] of files) {
      const name = new TextEncoder().encode("Together.echoel/"+path);
      let crc = -1;
      for (const b of bytes) crc = crcTable[(crc^b)&255] ^ (crc>>>8);
      for (const index of [false,true]) {
        const length = index ? 46 : 30, header = new Uint8Array(length+name.length);
        const v = new DataView(header.buffer), p = index ? 6 : 4;
        v.setUint32(0,index ? 0x02014b50 : 0x04034b50,true);
        if (index) { v.setUint16(4,20,true); v.setUint32(42,offset,true); }
        v.setUint16(p,20,true);
        v.setUint16(p+8,33,true); // 1980-01-01
        v.setUint32(p+10,~crc,true);
        v.setUint32(p+14,bytes.length,true);
        v.setUint32(p+18,bytes.length,true);
        v.setUint16(p+22,name.length,true);
        header.set(name,length);
        if (index) { directory.push(header); central+=header.length; }
        else body.push(header,bytes);
      }
      offset += 30+name.length+bytes.length;
    }
    const end = new DataView(new ArrayBuffer(22));
    end.setUint32(0,0x06054b50,true);
    for (const i of [8,10]) end.setUint16(i,files.length,true);
    end.setUint32(12,central,true); end.setUint32(16,offset,true);
    return new Blob([...body,...directory,end.buffer],{type:"application/zip"});
  }
  const uid = () => {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    bytes[6] = 64 | (bytes[6]&15); bytes[8] = 128 | (bytes[8]&63);
    return [...bytes].map((x,i) => ([4,6,8,10].includes(i)?"-":"")+x.toString(16).padStart(2,"0")).join("");
  };
  function project(state,bpm,sounds) {
    if (JamScore.conflicts(state).length) throw Error("Choose a version for each conflict first.");
    const mix = (isMuted=false) => ({isMuted,isSoloed:false,volumeDB:-6,pan:0});
    const song = {formatVersion:5,name:"Together",tempo:bpm,timeSignature:{numerator:4,denominator:4},
      master:mix(),scenes:[],modRoutes:[],media:[],tracks:[]};
    const files = [];
    for (const [t,name] of ["Lead","Bass"].entries()) {
      const notes = JamScore.lane(state,t).flatMap((step,i) =>
        step.map(pitch => ({id:uid(),pitch,start:i*240,length:216,velocity:96})));
      const clip = {id:uid(),name,length:15360,notes};
      const sound = sounds[t];
      song.tracks.push({id:uid(),name,kind:"instrument",colorIndex:t,mixer:mix(!!sound),
        clips:[clip],slots:[],placements:[{id:uid(),clip:clip.id,start:0}]});
      if (sound) {
        const path = "Media/"+name+".wav", media = uid();
        files.push([path,wav(sound)]);
        song.media.push({id:media,path,name:name+".wav",frameCount:sound.frames,sampleRate:sound.rate});
        song.tracks.push({id:uid(),name:name+" render",kind:"audio",colorIndex:t,mixer:mix(),
          clips:[],placements:[],slots:[],regions:[{id:uid(),media,start:0,offset:0,length:sound.frames}]});
      }
    }
    files.push(["project.json",new TextEncoder().encode(JSON.stringify(song,null,2))]);
    return zip(files);
  }
  return {limit,parse,wav,buffer,mixWav,project,uid};
})();
