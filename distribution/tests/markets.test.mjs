import test from 'node:test'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {marketReport} from '../markets.mjs'

const base={sku:'demo',revision:'a'.repeat(64),territory:'DE',checks:{}}
const sale={...base,kind:'stereo',channel:'direct',minor:900,currency:'EUR'}
const app={...sale,kind:'plugin',channel:'apple-iap',platform:'ios',device:'iphone-16',os:'18.3'}
const mix={...base,kind:'atmos',channel:'apple-music',stereoISRC:'DEAAA2600001',atmosISRC:'DEAAA2600002',
  format:'BWF-ADM-LPCM',bits:24,hz:48000,lkfs:-18,dbtp:-1}
const run=(...rows)=>marketReport({version:1,rows})
function populate(row) {
  const [{scope,missing}]=run(row).rows
  return {...row,checks:Object.fromEntries(missing.map(k=>[k,{scope,sha256:'b'.repeat(64)}]))}
}

test('even a complete reference inventory stays unverified and cannot enable sales',()=>{
  const ready=populate(sale)
  const report=run(ready)
  assert.equal(report.status,'unverified')
  assert.equal(report.salesEnabled,false)
  for(const diff of [{territory:'AU'},{revision:'f'.repeat(64)},{minor:899},{currency:'USD'},{sku:'demo-v2'}]) {
    const changed=run({...ready,...diff})
    assert.equal(changed.status,'incomplete')
    assert.ok(changed.rows[0].missing.includes('tax'))
  }
  ready.checks.tax.sha256='0'.repeat(64)
  assert.deepEqual(run(ready).rows[0].missing,['tax'])
})

test('distinct direct products keep their own checks',()=>{
  for (const [kind,check] of [['image','subjectConsentReview'],['ebook','bookPricing'],['samples','reuseLicence'],['stereo','master']]) {
    const [row]=run({...sale,kind}).rows
    for(const k of ['guestDelivery','consumerRights','privacy','rights','price','support','fulfilmentTest','accessibility',check])
      assert.ok(row.missing.includes(k))
  }
})

test('unsupported territory, conflicting revisions, unknown fields and physical goods fail closed',()=>{
  for(const diff of [{territory:'EU'},{territory:'ZZ'},{territory:'*'},{kind:'oil'},{kind:'constructor'},
    {channel:'apple-iap'},{checks:{worldwide:true}},{minor:0},{minor:9.55},{enabled:true}])
    assert.equal(run({...sale,...diff}).status,'invalid')
  assert.equal(run(sale,{...sale,revision:'b'.repeat(64)}).status,'invalid')
  assert.equal(run(sale,{...sale,territory:'CA'}).rows.length,2)
  assert.equal(run().status,'invalid')
})

test('native checks remain device, version and channel specific',()=>{
  const linked=populate(app)
  assert.ok(run({...linked,os:'18.4'}).rows[0].missing.includes('hostTest'))
  assert.ok(run({...linked,device:'ipad'}).rows[0].missing.includes('storeKit'))
  assert.equal(run({...app,platform:'android'}).status,'invalid')
  assert.ok(run({...app,platform:'android',channel:'google-play'}).rows[0].missing.includes('playBilling'))
  assert.ok(run({...app,platform:'windows',channel:'direct'}).rows[0].missing.includes('installation'))
})

test('Apple immersive metadata requires a distinct ISRC and still needs an independent source and sync review',()=>{
  const [row]=run(mix).rows
  for (const k of ['admValidation','sync','lfe','multitrackSource','royaltyStatement']) assert.ok(row.missing.includes(k))
  for (const diff of [{format:'IAMF'},{atmosISRC:mix.stereoISRC},{hz:44100},{lkfs:-17.9},{dbtp:-0.9},{bits:16},{channel:'direct'}])
    assert.equal(run({...mix,...diff}).status,'invalid')
})

test('CLI emits only a generic result on file errors',()=>{
  const cli=fileURLToPath(new URL('../markets.mjs',import.meta.url))
  const result=spawnSync(process.execPath,[cli,'private/customer@example.invalid'],{encoding:'utf8'})
  assert.equal(result.status,2)
  assert.equal(result.stderr,'')
  assert.deepEqual(JSON.parse(result.stdout),{salesEnabled:false,status:'invalid',rows:[]})
})
