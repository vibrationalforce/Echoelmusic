'use strict'
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict')
const crypto=require('node:crypto')
const html=fs.readFileSync(__dirname+'/../DirectorVisuals.html','utf8')
function get(tag){
  const source=html.split('<'+tag+'>')[1].split('</'+tag+'>')[0]
  assert(html.includes(tag+"-src 'sha256-"+crypto.createHash('sha256').update(source).digest('base64')+"'"))
  return source
}
get('style')
const body=get('script').split('// Bundle-only entry point.')[0]
const context={assert,TextEncoder,ArrayBuffer,RangeError}
vm.runInNewContext(body,context)
vm.runInNewContext(`{
  const film=createEchoDirector(),fx=film.visual,w=fx.worlds
  const p={...film.defaults(),kind:'echoel.director.v2',fx:{...fx.defaults(),source:'world',world:w.defaults()}}
  const same=x=>assert.deepEqual(film.validate(JSON.parse(JSON.stringify(x))),x)
  same(film.defaults());same(p)
  for(const kind of ['echoel.director.v2','echoel.director.v3','echoel.director.v4']){
    const legacy={...film.defaults(),kind,stage:{look:'stack',yaw:8,shots:null}}
    if(kind.endsWith('4'))Object.assign(legacy,{object:'buoy',heading:-15})
    same(legacy)
    if(kind.endsWith('2'))continue
    for(const source of ['motifs','harbour','video','world']){
      const f={...fx.defaults(),source}
      if(source==='world')f.world=w.defaults()
      same({...legacy,fx:f})
      if(source==='video')same({...legacy,fx:{...f,world:w.defaults()}})
    }
  }
  for(const change of [
    f=>f.world.shots[0].id='constructor', f=>f.world.shots[1].fantasy=101,
    f=>f.world.shots[2].phase=384, f=>f.world.shots[3].id='ELBE',
    f=>f.world.shots[0].uri='file:', f=>f.world.shots.pop(), f=>f.world.clean=1,
    f=>f.world.mix=-1, f=>f.world.bands='aaaa', f=>f.world.bands='z'.repeat(2304),
    f=>f.world.bands='0'.repeat(2303)+'\\n',f=>delete f.world,
    f=>f.source='motifs', f=>f.match=true,f=>f.world.mix=NaN,
    f=>Object.defineProperty(f.world,'clean',{get:()=>true})]){
    const next=film.validate(p);change(next.fx)
    assert.throws(()=>film.validate(next),RangeError)
  }
  assert.deepEqual(w.ids,['weltatem','elbe','genesis','infinity'])
  assert.deepEqual(w.defaults().shots.map(s=>s.id),w.ids)
  for(const id of [...w.ids,'strom']){
    const settings=w.defaults(id)
    assert(w.fragment(id).includes('vec3 '+id+'('))
    const times=new Set()
    for(let i=0;i<384;i++){
      const n=(i*67)%384,s=w.sample(settings,n)
      assert.equal(s.id,id)
      assert.deepEqual(s.bands,[0,0,0])
      assert(s.t>=0&&s.t<2*Math.PI);times.add(s.t)
      assert.equal(w.sample(p.fx.world,n).id,w.ids[Math.floor(n/96)])
    }
    assert.equal(times.size,384)
    settings.bands='ff0080'.repeat(384)
    const b=w.sample(w.validate(settings),383).bands
    assert(Math.abs(b[0]-1)<1e-10&&b[1]===0&&Math.abs(b[2]-128/255)<1e-10)
    assert.throws(()=>w.sample(settings,384),RangeError)
  }
  const flow=film.validate(p)
  flow.fx.world=w.defaults('strom')
  same(flow)
  same({...flow,fx:{...flow.fx,source:'video'}})
  const cut=film.validate(flow)
  cut.fx.world.shots[2]={id:'genesis',fantasy:0,phase:0}
  cut.fx.world.shots[3].phase=1
  same(cut)
  assert.equal(w.sample(cut.fx.world,191).id,'strom')
  assert.equal(w.sample(cut.fx.world,192).id,'genesis')
  assert.equal(w.sample(cut.fx.world,383).t,0)
  assert.equal(w.sample(cut.fx.world,383).id,'strom')
  assert.notEqual(w.fragment('strom'),w.fragment('elbe'))
  for(const id of ['__proto__','stRom','strom ','valueOf',['strom'],null]){
    assert.throws(()=>w.fragment(id),RangeError)
    assert.throws(()=>w.prepare(id),RangeError)
    const bad=film.validate(flow);bad.fx.world.shots[0].id=id
    assert.throws(()=>film.validate(bad),RangeError)
  }
  const shelf=createEchoShelf(film.validate)
  const item={project:p,name:'Schnitt 01',note:'Nur im Entwurf',state:'Entwurf'}
  const list=shelf.collect([],[item]),raw=shelf.encode(list)
  assert.deepEqual(shelf.read(raw,list),list)
  assert.deepEqual(shelf.read(raw,[]),list)
  assert.throws(()=>shelf.collect(list,[{...item,name:'Schnitt 02'}]))
  assert.throws(()=>shelf.collect(list,[{...item,state:'Live'}]))
  assert.throws(()=>shelf.read('{"kind":"echoel.director.shelf.v1","items":[]}',list))
  const extra=Array.from({length:12},(_,i)=>({...item,name:'Fassung '+i,project:{...p,artist:'Auswahl '+i}}))
  assert.throws(()=>shelf.collect(list,extra))
  assert.equal(list.length,1)
  const variants=shelf.collect(list,[{...item,name:'Tiefenstrom',project:flow}])
  assert.deepEqual(shelf.read(shelf.encode(variants),[]),variants)
  const flowScroll=createEchoScroll(cut,'2'.repeat(32))
  assert(flowScroll.includes('vec3 strom(')&&flowScroll.includes('Elbe · Tiefenstrom'))
  assert(new TextEncoder().encode(flowScroll).length<=256*1024)
  const scroll=createEchoScroll(p,'1'.repeat(32))
  assert(!scroll.includes(item.note)&&!scroll.includes('echoel.director.shelf'))
  assert(new TextEncoder().encode(scroll).length<256*1024)
  assert(scroll.includes('function createEchoWorlds'))
  assert.throws(()=>createEchoScroll({...p,fx:{...p.fx,source:'video'}},'1'.repeat(32)))
}`,context)
const {echoelWavBands}=context
;(()=>{
  // Short synthetic fixtures, generated and discarded in memory.
  function wav(hz,{rate=12000,width=2,stereo=false,float=false,seconds=12.8,extended=false}={}){
    const stride=(stereo?2:1)*width,n=Math.ceil(rate*seconds),start=extended?68:44
    const buf=new ArrayBuffer(start+n*stride),v=new DataView(buf)
    const w=(p,x)=>v.setUint32(p,x,true),s=(p,x)=>v.setUint16(p,x,true)
    w(0,0x46464952);w(4,buf.byteLength-8);w(8,0x45564157);w(12,0x20746d66);w(16,start-28)
    s(20,extended?65534:float?3:1);s(22,stereo?2:1);w(24,rate);w(28,rate*stride);s(32,stride);s(34,width*8)
    if(extended){s(36,22);s(38,width*8);w(44,float?3:1);w(48,0x00100000);w(52,0xaa000080);w(56,0x719b3800)}
    w(start-8,0x61746164);w(start-4,n*stride)
    for(let i=0;i<n;i++){
      const x=i<rate*6?Math.sin(2*Math.PI*hz*i/rate)*.75:0
      for(let j=0;j<stride;j+=width){
        const p=start+i*stride+j,z=j?-x:x
        if(float)v.setFloat32(p,z,true)
        else{
          const y=Math.trunc(z*2**(width*8-1))
          for(let b=0;b<width;b++)v.setUint8(p+b,y>>(8*b))
        }
      }
    }
    return buf
  }
  const sample=(s,f,b)=>parseInt(s.slice(f*6+2*b,f*6+2*b+2),16)
  for(const [band,hz] of [55,850,5100].entries()){
    const s=echoelWavBands(wav(hz))
    assert(/^[0-9a-f]{2304}$/.test(s))
    assert(sample(s,90,band)>240)
    for(let b=0;b<3;b++)if(b!==band)assert(sample(s,90,b)<45)
    assert(sample(s,180,band)>0&&sample(s,180,band)<sample(s,179,band))
    assert(s.endsWith('000000'))
    assert(s===echoelWavBands(wav(hz,{stereo:true})))
    assert(s===echoelWavBands(wav(hz,{seconds:14})))
  }
  for(const options of [{rate:8000,width:3},{rate:44101,width:4},{rate:192000,width:4,stereo:true,float:true,extended:true}]){
    const s=echoelWavBands(wav(850,options))
    assert(s.length===2304&&sample(s,90,1)>230)
  }
  const silence=wav(0)
  assert(echoelWavBands(silence)==='0'.repeat(2304))
  // Simulate a 32 MiB prefix of a longer WAV with an odd-length metadata chunk.
  const prefix=new Uint8Array(32*1024*1024),head=new DataView(prefix.buffer)
  prefix.set(new Uint8Array(silence,0,36));prefix.set(new Uint8Array(silence,36),46)
  head.setUint32(36,0x4b4e554a,true);head.setUint32(40,1,true)
  head.setUint32(4,40000046,true);head.setUint32(50,40000000,true)
  assert(echoelWavBands(prefix.buffer)==='0'.repeat(2304))
  const bad=(buf,pattern)=>{let error;try{echoelWavBands(buf)}catch(e){error=e}assert(error instanceof RangeError&&pattern.test(error.message))}
  bad(wav(0,{seconds:12}),/12,8/)
  bad(silence.slice(0,-2),/unvollständig/)
  bad(new ArrayBuffer(33*1024*1024),/32 MiB/)
  const invalid=wav(0,{width:4,float:true})
  new DataView(invalid).setFloat32(44,NaN,true)
  bad(invalid,/Abtastwerte/)
  for(const [i,n] of [[0,0],[16,8],[20,6],[22,3],[24,7000],[28,0],[32,0],[34,8],[40,0xffffffff]]){
    const b=silence.slice()
    new DataView(b).setUint32(i,n,true)
    bad(b,/./)
  }
})()
console.log('PASS · project forms, 4 worlds + Elbe flow × 384 frames, import rejection, collections, scroll size and three-band PCM')
