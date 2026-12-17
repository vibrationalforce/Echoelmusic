// Strict RIFF PCM. Never fetch, evaluate, or preserve source metadata.
(function (root) {
  'use strict';
  const frames = 614400;
  const rate = 48000;
  function read(data) {
    const v = new DataView(data);
    const word = i=>v.getUint16(i,true);
    const size = i=>v.getUint32(i,true);
    const tag = i=>String.fromCharCode(...new Uint8Array(data,i,4));
    const reject = () => { throw new RangeError('Expected PCM16 WAV, 12.8 s, 48 kHz'); };
    if(data.byteLength<44||data.byteLength>4194304||tag(0)!=='RIFF'||tag(8)!=='WAVE'||
       size(4)!==data.byteLength-8) reject();
    let n=0, start=0, i=12;
    while(i+8<=data.byteLength){
      const id=tag(i), len=size(i+4), b=i+8;
      if(b+len>data.byteLength) reject();
      if(id==='fmt '){
        if(n || len<16 || word(b)!==1 || ![1,2].includes(word(b+2)) ||
           size(b+4)!==rate || word(b+14)!==16) reject();
        n=word(b+2);
        if(word(b+12)!==n*2||size(b+8)!==rate*n*2) reject();
      }
      if(id==='data'){
        if(!n||start||len!==frames*n*2) reject();
        start=b;
      }
      i=b+len+(len%2);
    }
    if(!start||i!==data.byteLength) reject();
    const out=new Float32Array(frames);
    for(let k=0;k<frames;k++){
      const j=start+k*n*2;
      const left=v.getInt16(j,true), right=n===2?v.getInt16(j+2,true):left;
      out[k]=(left+right)/65536*Math.min(1,k/240,(frames-k-1)/240);
    }
    return out;
  }
  function write(bytes) {
    if(!(bytes instanceof Uint8Array)||bytes.length!==frames*2) throw new RangeError('Expected mono loop');
    const data=new ArrayBuffer(44+bytes.length);
    const v=new DataView(data);
    const tag=(i,s)=>[...s].forEach((ch,j)=>v.setUint8(i+j,ch.charCodeAt(0)));
    tag(0,'RIFF'); v.setUint32(4,36+bytes.length,true);tag(8,'WAVE');tag(12,'fmt ');
    v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);
    v.setUint32(24,rate,true);v.setUint32(28,rate*2,true);v.setUint16(32,2,true);v.setUint16(34,16,true);
    tag(36,'data');v.setUint32(40,bytes.length,true);new Uint8Array(data,44).set(bytes);
    return data;
  }
  const api=Object.freeze({read,write});
  if(typeof module!=='undefined'&&module.exports)module.exports=api;
  else root.EchoelWave=api;
})(globalThis);
