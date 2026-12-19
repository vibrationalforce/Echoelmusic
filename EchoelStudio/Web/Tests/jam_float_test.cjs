"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const client = path.join(__dirname, "../WorldJam/WorldJamClient");
const media = vm.runInThisContext(fs.readFileSync(path.join(client,"package.js"),"utf8")+"\nJamMedia;");

function stereo(left,right) {
  const data = [new Float32Array(left),new Float32Array(right)];
  return {numberOfChannels:2, sampleRate:48000, length:data[0].length, getChannelData:c=>data[c]};
}

test("float mix preserves channel order, negative zero, sub-16-bit detail and finite overs",()=>{
  const source = stereo([1.25,2**-23,-0],[-0.625,-(2**-24),3.125]);
  const bytes = media.mixWav(source,32);
  const wav = Buffer.from(bytes);
  assert.equal(wav.readUInt16LE(20),3);
  assert.equal(wav.readUInt16LE(34),32);
  assert.equal(wav.readUInt32LE(24),48000);
  assert.equal(wav.readUInt32LE(46),3); // fact chunk, frames not samples
  assert.equal(wav.readUInt32LE(54),24);
  for (const c of [0,1]) for (let i=0;i<3;i++) {
    assert.equal(wav.readFloatLE(58+8*i+4*c),source.getChannelData(c)[i]);
  }
  assert.deepEqual(media.wav(media.parse(bytes,150)),bytes);
});

test("preview attenuation leaves float rendering and the canonical track untouched",()=>{
  const input = media.mixWav(stereo([2.5,-1.5],[1,-.25]),32);
  const clip = media.parse(input,150);
  const ctx = {createBuffer:(_,frames)=>stereo(frames,frames)};
  const preview = media.buffer(ctx,clip);
  const print = media.buffer(ctx,clip,{preserveHeadroom:true});
  assert.equal(preview.getChannelData(0)[0],1);
  assert.equal(preview.getChannelData(1)[0],Math.fround(.4));
  assert.equal(print.getChannelData(0)[0],2.5);
  assert.equal(print.getChannelData(1)[0],1);
  assert.deepEqual(media.mixWav(print,32),input);
  assert.deepEqual(media.wav(clip),input);
});

test("16-bit listening copy stays compatible and never clips the original",()=>{
  const source = stereo([1.25,2**-23],[-1.2,-.25]);
  const pcm = Buffer.from(media.mixWav(source,16));
  assert.equal(pcm.readUInt16LE(20),1);
  assert.equal(pcm.readUInt16LE(34),16);
  assert.deepEqual([44,46,48,50].map(i=>pcm.readInt16LE(i)),[32767,-32768,0,-8192]);
  assert.equal(source.getChannelData(0)[0],1.25);
  assert.equal(source.getChannelData(0)[1],2**-23);
});

test("fail closed on invalid samples, channel layout and unsupported mix format",()=>{
  for (const bits of [16,32]) for (const invalid of [NaN,Infinity,-Infinity]) {
    assert.throws(()=>media.mixWav(stereo([0],[invalid]),bits),/Invalid sample/);
  }
  assert.throws(()=>media.mixWav({...stereo([0],[0]),numberOfChannels:1},32),/format/);
  assert.throws(()=>media.mixWav(stereo([0],[0]),24),/format/);
});
