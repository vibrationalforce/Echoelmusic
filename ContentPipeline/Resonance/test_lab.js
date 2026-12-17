'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const sound=global.EchoelSound=require('./sound.js');
const lab=require('./scene.js'), wave=require('./wave.js');
const count=614400, rate=48000;
test('mono PCM16 round trip and seam fades',()=>{
  const input=new Float32Array(count).fill(0.5);
  const bytes=wave.write(lab.pcm(input));
  const result=wave.read(bytes);
  assert.equal(bytes.byteLength,1228844);
  assert.equal(result.length,count);
  assert.equal(result[0],0);assert.equal(result[count-1],0);
  assert.equal(result[240],0.5);assert.equal(result[120],0.25);
});
test('invalid headers, truncated RIFF, compressed data and non-finite samples fail',()=>{
  assert.throws(()=>lab.pcm([NaN]));
  assert.throws(()=>lab.pcm([Infinity]));
  assert.throws(()=>wave.write(new Uint8Array(30)));
  const ok=wave.write(new Uint8Array(count*2));
  for(const i of [0,4,8,12,16,20,22,24,28,32,34,36,40]){
    const bad=ok.slice(0);
    new Uint8Array(bad)[i]^=8;
    assert.throws(()=>wave.read(bad));
  }
  assert.throws(()=>wave.read(ok.slice(0,-1)));
  assert.throws(()=>wave.read(new ArrayBuffer(4194305)));
});
test('cues have no gaps and join on video frames',()=>{
  let t=0;
  for(const cue of lab.cues){
    assert.equal(cue.start,t);assert.ok(cue.end>t);
    assert.ok(Number.isInteger(cue.end*30));
    t=cue.end;
  }
  assert.equal(t,12.8);
});
test('video and audition use identical audio and reject a malformed replacement',()=>{
  const raw=x=>Buffer.from(lab.pcm(x));
  const input=new Float32Array(count);
  for(let i=0;i<count;i++)input[i]=Math.sin(i*2*Math.PI*180/rate)*0.25;
  const bytes=raw(input);
  const copy=wave.read(wave.write(bytes));
  lab.setSource(bytes.toString('base64'));
  assert.throws(()=>lab.setSource('xyz'));
  assert.throws(()=>lab.setSource('A'.repeat(1638398)+'=='));
  const actual=Buffer.from(lab.renderAudio(12.8,rate),'base64');
  assert.deepEqual(actual,raw(sound.render(12.8,rate,1,null,'studio',copy)));
});
