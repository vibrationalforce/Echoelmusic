"use strict";
const vm=require("node:vm"), fs=require("node:fs"), assert=require("node:assert/strict"), test=require("node:test");
const html=fs.readFileSync(__dirname+"/index.html","utf8");
const script=html.match(/<script>([\s\S]*?)<\/script>/)[1];
const runtime={document:{getElementById:()=>({})},matchMedia:()=>({matches:false})};
vm.createContext(runtime);
const cutoff=script.indexOf(" function resize(");
assert.ok(cutoff>0);
vm.runInContext(script.slice(0,cutoff)+";this.unit={bessel,coefficients,parseWav};})();",runtime);
const {coefficients,parseWav}=runtime.unit;
function sample(channels=2){
 const r=24000,n=r,b=new ArrayBuffer(44+n*channels*2),v=new DataView(b);
 const code=(at,s)=>[...s].forEach((ch,i)=>v.setUint8(at+i,ch.charCodeAt(0)));
 for(const [at,s] of [[0,"RIFF"],[8,"WAVE"],[12,"fmt "],[36,"data"]])code(at,s);
 v.setUint32(4,b.byteLength-8,true);v.setUint32(16,16,true);v.setUint16(20,1,true);
 v.setUint16(22,channels,true);v.setUint32(24,r,true);v.setUint32(28,r*channels*2,true);
 v.setUint16(32,channels*2,true);v.setUint16(34,16,true);v.setUint32(40,n*channels*2,true);
 for(let i=0;i<n;i++)for(let c=0;c<channels;c++)v.setInt16(44+(i*channels+c)*2,i>=4800&&i<6200?(c?-13000:13000):0,true);
 return b;
}
test("anti-phase stereo is an energy onset, not silence",()=>{
 const a=parseWav(sample()),b=parseWav(sample(1));assert.ok(a.length);
 assert.equal(JSON.stringify(a),JSON.stringify(b));assert.equal(a[0].time,.2);
});
test("rejects malformed length, codec and excessive channel count",()=>{
 for(const [offset,bad] of [[4,12],[20,3],[22,3],[40,20000]]){
   const b=sample();new DataView(b).setUint16(offset,bad,true);assert.throws(()=>parseWav(b));
 }
 assert.throws(()=>parseWav(new ArrayBuffer(16)));
});
test("center radial, mirrored dipole reverses and quadrupole holds",()=>{
 const input={time:0,r:.5,angle:0,gain:.5}, a=coefficients(.13,[input],.02),
       b=coefficients(.13,[{...input,angle:Math.PI}],.02),
       c=coefficients(.13,[{...input,r:0}],.02);
 assert.notEqual(c[0],0);assert.ok(c.slice(1).every(x=>x===0));
 assert.notEqual(a[1],0);assert.equal(a[1],-b[1]);assert.equal(a[3],b[3]);
});
test("phase belongs to the event clock, exact equal times match",()=>{
 const input=[{time:.013,r:.5,angle:.5,gain:.4}];
 for(let i=0;i<30;i++)assert.equal(JSON.stringify(coefficients(i/30,input,.02)),
                                  JSON.stringify(coefficients(4*i/120,input,.02)));
 assert.notEqual(JSON.stringify(coefficients(.4,input,.02)),JSON.stringify(coefficients(.4,input,.01)));
});
test("no application network, local blob audio, no autoplay",()=>{
 assert.match(html,/connect-src 'none'/);assert.match(html,/media-src blob:/);
 assert.doesNotMatch(html,/<audio[^>]*\bautoplay\b/);assert.doesNotMatch(html,/getUserMedia|\bfetch\(/);
});
