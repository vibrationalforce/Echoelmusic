"use strict";
const fs = require("node:fs"), vm = require("node:vm"), path = require("node:path");
const assert = require("node:assert/strict");
const dir = path.join(__dirname,"../WorldJam/WorldJamClient");
const S = vm.runInThisContext(fs.readFileSync(path.join(dir,"score.js"),"utf8")+"\nJamScore;");
const [a,b,c] = ["a","b","c"].map(k=>k.repeat(24));
const base = S.edit(S.empty(),a,0,[60]);
const left = S.edit(base,a,0,[]), right = S.edit(base,b,0,[62]);
const conflict = S.merge(left,right);
assert.deepEqual(S.choices(conflict,0),[[],[62]]);
const decided = S.edit(conflict,c,0,[62]);
assert.deepEqual(S.merge(decided,base),decided);
assert.deepEqual(S.merge(decided,conflict),decided);
assert.deepEqual(S.merge(left,base),left);
assert.deepEqual(S.conflicts(S.merge(base,S.edit(S.empty(),b,0,[60]))),[]);
for (const bad of [null, [], {v:2,clock:{},cells:{}}, {...left,clock:{}},
    {...left,cells:{0:[[a,2,[99]]]}},{...left,cells:{0:left.cells[0],1:left.cells[0]}},
    {...left,cells:{128:left.cells[0]}},{...base,cells:{2:[[a,1,[60]]]}},
    {...base,clock:{[a]:1.1}}, {...base,clock:{[b]:0}}, {...base,secret:true}]) {
  assert.throws(()=>S.merge(base,bad));
}
let seed = 13471;
function rand(max) {
  seed = (Math.imul(seed,1664525)+1013904223)>>>0;
  return Math.floor(seed*max/2**32);
}
const writers = [a,b,c], copies = writers.map(S.empty);
const samples = [];
for (let run=0;run<1000;run++) {
  const x = rand(3), y = (x+1+rand(2))%3;
  copies[x] = rand(4) ? S.edit(copies[x],writers[x],rand(128),rand(3)?[24+rand(73)]:[]) :
    S.merge(copies[x],copies[y]);
  const [A,B,C] = copies;
  const before = performance.now();
  const AB = S.merge(A,B);
  samples.push(performance.now()-before);
  assert.deepEqual(AB,S.merge(B,A));
  assert.deepEqual(S.merge(A,A),A);
  assert.deepEqual(S.merge(AB,C),S.merge(A,S.merge(B,C)));
  assert.deepEqual(S.checked(JSON.parse(JSON.stringify(AB))),AB);
}
samples.sort((a,b)=>a-b);
console.log("1000 deterministic three-writer histories · convergence, idempotence, associativity, round trip");
console.log("Node",process.version,"pair merge in ms · p50",samples[500].toFixed(3),"p99",samples[990].toFixed(3),"max",samples.at(-1).toFixed(3));
