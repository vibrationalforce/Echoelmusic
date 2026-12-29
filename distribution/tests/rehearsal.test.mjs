import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync,readFileSync,writeFileSync,existsSync,rmSync} from 'node:fs'
import {spawnSync} from 'node:child_process'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {syntheticWav} from './support/stereo-fixture.mjs'

test('offline export binds the expanded test price and never overwrites an existing directory',t=>{
  const root=mkdtempSync(join(tmpdir(),'stereo-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const cli=fileURLToPath(new URL('../rehearse-stereo.mjs',import.meta.url))
  const dir=join(root,'asset'), file=join(root,'price.json')
  const run=()=>spawnSync(process.execPath,[cli,dir,file],{encoding:'utf8',env:{}})
  const p={id:'price_Example',active:true,livemode:false,type:'one_time',unit_amount:180,
    billing_scheme:'per_unit',custom_unit_amount:null,currency:'eur',
    product:{id:'prod_Example',active:true,livemode:false},metadata:{ignored:'do-not-copy'}}
  for(const bad of [{livemode:true},{product:p.product.id},{currency:'usd'},{unit_amount:179}]){
    writeFileSync(file,JSON.stringify({...p,...bad}))
    assert.notEqual(run().status,0)
    assert.equal(existsSync(dir),false)
  }
  writeFileSync(file,JSON.stringify(p))
  const result=run()
  assert.equal(result.status,0,result.stderr)
  assert.deepEqual(JSON.parse(result.stdout).states,['pending','paid','revoked'])
  const raw=readFileSync(join(dir,'GUEST_OFFER.json'),'utf8')
  assert.equal(JSON.parse(raw).price,p.id)
  assert.equal(JSON.parse(raw).product,p.product.id)
  assert.ok(!raw.includes('do-not-copy'))
  assert.deepEqual(readFileSync(join(dir,'Test.wav')),syntheticWav())
  assert.notEqual(run().status,0)
})
