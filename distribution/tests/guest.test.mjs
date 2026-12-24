import {test,afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import worker from '../worker.mjs'
import {stereo,terms} from '../stereo.mjs'
import {fixture,cleanup,origin,sha,guestKey,auth,owner,other,wav,accept,offer} from './support/guest-fixture.mjs'

afterEach(cleanup)

test('sandbox-only same-origin guest, never a shortcut to software or private routes',async()=>{
  const {env,guest,call,creates}=fixture()
  for (const route of ['status','file','link','library','unlink','checkout'])
    assert.equal((await guest(route,{},'')).status,401)
  assert.equal((await call('restore')).status,401)
  assert.equal((await call('checkout',{offer:'instruments'})).status,401)
  assert.equal((await guest('status?key=hidden')).status,400)
  assert.equal((await guest('offer',{},'',{Origin:'https://other.invalid'})).status,403)
  const open=await (await guest('offer',{},'')).json()
  assert.equal(open.price,undefined)
  assert.equal((await guest('checkout',{version:open.version,amount:1})).status,400)
  assert.equal((await guest('checkout',accept('old'))).status,409)
  assert.equal((await guest('offer',{},'',{Origin:'null'})).status,403)
  env.GUEST_OFFER=JSON.stringify({...offer,amount:300})
  assert.equal((await guest('checkout',accept(open.version))).status,503)
  env.GUEST_OFFER=JSON.stringify(offer)
  env.GUEST_AUDIO.head=async()=>null
  assert.equal((await guest('offer')).status,503)
  env.MODE='live'
  assert.equal((await guest('offer')).status,503)
  assert.equal(creates.length,0)
})

test('double click, delayed capture, parallel replays and a catalog change deliver just the agreed artifact',async()=>{
  const {d,env,guest,start,status,creates,send,session}=fixture()
  for(const r of await Promise.all([start(),start()])) assert.equal(r.status,200)
  assert.equal(creates[0].headers['Idempotency-Key'],creates[1].headers['Idempotency-Key'])
  assert.equal(creates[0].body.get('success_url'),origin+'/guest/')
  assert.equal(creates[0].body.get('customer_creation'),'if_required')
  assert.equal(creates[0].body.get('billing_address_collection'),'required')
  assert.ok(!creates[0].body.toString().includes(auth.slice(6)))
  assert.equal((await guest('file')).status,403)
  assert.equal((await guest('status',{},'Guest '+guestKey())).status,404)
  session.payment_status='unpaid'
  assert.equal((await send()).status,200)
  assert.equal((await status()).status,'pending')
  session.payment_status='paid'
  env.GUEST_OFFER=JSON.stringify({...offer,title:'Changed revision'})
  for(const r of await Promise.all(Array.from({length:5},()=>send('checkout.session.async_payment_succeeded'))))
    assert.equal(r.status,200)
  const row=await status()
  assert.equal(row.status,'paid')
  assert.equal(row.offer.amount,180)
  assert.equal(row.linked,false)
  assert.equal((await start()).status,409)
  const records=d.prepare('select * from sandbox_downloads').all()
  assert.equal(records.length,1)
  for(const secret of [auth.slice(6),session.id,session.payment_intent]) assert.ok(!JSON.stringify(records).includes(secret))
  assert.equal(d.prepare('select count(*) as n from sandbox_rights').get().n,0)
  delete env.GUEST_OFFER
  const file=await guest('file')
  assert.match(file.headers.get('cache-control'),/no-store/)
  assert.equal(sha(Buffer.from(await file.arrayBuffer())),row.offer.sha256)
  env.GUEST_AUDIO.get=async()=>({size:wav.length,body:wav,checksums:{sha256:new Uint8Array(32)}})
  assert.equal((await guest('file')).status,503)
  env.GUEST_AUDIO.get=async()=>null
  assert.equal((await guest('file')).status,503)
})

test('missing match, bad amount, extra line, currency, replay under different session or payment never grant',async()=>{
  const {start,session,send,status}=fixture()
  await start()
  const original=structuredClone(session)
  for (const change of [{client_reference_id:randomUUID()},{id:'cs_test_Else'},{currency:'usd'},
      {amount_total:200},{metadata:{...session.metadata,version:'v2'}},
      {line_items:{...session.line_items,has_more:true}},
      {line_items:{has_more:false,data:[{quantity:1,price:{id:'price_Other',unit_amount:180,currency:'eur'}}]}}]) {
    Object.assign(session,change)
    assert.equal((await send()).status,400)
    assert.equal((await status()).status,'pending')
    Object.assign(session,original)
  }
  assert.equal((await send()).status,200)
  session.payment_intent='pi_Second'
  assert.equal((await send()).status,400)
})

test('linking is explicit and exclusive, recoverable without the key, reversible, and leaves original pickup intact',async()=>{
  const {guest,start,status,send}=fixture()
  const key={key:auth.slice(6)}
  await start()
  assert.equal((await guest('link',key,owner)).status,409)
  await send()
  assert.deepEqual(await (await guest('library',{},owner)).json(),{downloads:[]})
  for (const i of [1,2]) assert.equal((await guest('link',key,owner)).status,200)
  assert.equal((await guest('link',key,other)).status,409)
  assert.equal((await status()).linked,true)
  const rows=(await (await guest('library',{},owner)).json()).downloads
  assert.equal(rows.length,1)
  const input={order:rows[0].order}
  assert.equal((await guest('file',input,other)).status,404)
  assert.equal((await guest('file',input,owner)).status,200)
  assert.equal((await guest('unlink',key,other)).status,409)
  assert.equal((await guest('unlink',input,owner)).status,200)
  assert.equal((await guest('file',input,owner)).status,404)
  assert.equal((await guest('file')).status,200)
  assert.equal((await status()).linked,false)
})

test('refund before payment, partial refunds, disputes and out-of-order won events',async()=>{
  for (const reversalFirst of [true,false]) {
    const {guest,start,status,send,session}=fixture()
    await start()
    const payment_intent=session.payment_intent
    const refund=()=>send('charge.refunded',{payment_intent,refunded:true})
    if(reversalFirst) await refund()
    await send()
    await send('charge.refunded',{payment_intent,refunded:false})
    if(!reversalFirst){
      assert.equal((await status()).status,'paid')
      const dispute={payment_intent,id:'dp_One'}
      await send('charge.dispute.created',dispute)
      assert.equal((await status()).status,'disputed')
      assert.equal((await guest('file')).status,403)
      await send('charge.dispute.closed',{...dispute,status:'won'})
      await send('charge.dispute.created',dispute)
      assert.equal((await status()).status,'paid')
      await refund()
    }
    await send()
    assert.equal((await guest('file')).status,403)
    assert.equal((await status()).status,'revoked')
  }
})

test('test site serves only its three assets, no checkout effect and no external page access',async()=>{
  const {env,creates}=fixture()
  for(const file of ['','guest.js','guest.css']){
    const r=await worker.fetch(new Request(origin+'/guest/'+file,{headers:{authorization:auth}}),env)
    assert.equal(r.status,200)
    assert.match(r.headers.get('content-security-policy'),/frame-ancestors 'none'/)
    assert.ok((await r.text()).length>100)
  }
  for(const path of ['/guest/?paid=true','/guest/other','/guest/../stripe.mjs'])
    assert.notEqual((await worker.fetch(new Request(origin+path),env)).status,200)
  assert.equal(creates.length,0)
})

test('unexpected or absent billing country stops delivery, linking and additional charges, even on replay',async()=>{
  for (const country of ['GB',undefined]) {
    const {start,session,guest,status,send,creates}=fixture()
    await start()
    session.customer_details={address:{country}}
    for (let i=0;i<2;i++) assert.equal((await send()).status,200)
    assert.equal((await status()).status,'review')
    assert.equal((await start()).status,409)
    assert.equal(creates.length,1)
    assert.equal((await guest('file')).status,403)
    assert.equal((await guest('link',{key:auth.slice(6)},owner)).status,409)
    session.customer_details.address.country='DE'
    assert.equal((await send()).status,400)
    assert.equal((await status()).status,'review')
    await send('charge.refunded',{payment_intent:session.payment_intent,refunded:true})
    assert.equal((await status()).status,'revoked')
  }
})

test('expired orders cannot restart payment, delayed verified events can still complete',async()=>{
  const {start,send,d,status,creates}=fixture()
  await start()
  d.exec('UPDATE sandbox_downloads SET created_at=created_at-3601')
  assert.equal((await status()).status,'expired')
  assert.equal((await start()).status,409)
  assert.equal(creates.length,1)
  await send()
  assert.equal((await status()).status,'paid')
})

test('no checkout before explicit country, licence revision and two independent test declarations',async()=>{
  const {d,guest,creates}=fixture()
  const offer=await (await guest('offer')).json()
  assert.equal(offer.product,undefined)
  const data=accept(offer.version)
  for (const change of [{country:''},{country:'AT'},{licence:'old'},{loss:false},
      {immediate:false},{loss:1},{immediate:'true'},{price:180},{amount:180}])
    assert.equal((await guest('checkout',{...data,...change})).status,400)
  assert.equal((await guest('checkout',{version:offer.version})).status,400)
  assert.equal(creates.length,0)
  assert.equal(d.prepare('SELECT count(*) AS n FROM sandbox_downloads').get().n,0)
})

test('fixed 180 cent pilot rejects provider inconsistencies before session creation',async()=>{
  for(const change of [{id:'price_Other'},{unit_amount:181},{active:false},{livemode:true},
    {currency:'usd'},{type:'recurring'},{custom_unit_amount:{}},{billing_scheme:'tiered'},
    {product:{active:true,livemode:false,id:'prod_Other'}},{product:{active:false,id:offer.product,livemode:false}}]){
    const {start,price,creates}=fixture()
    Object.assign(price,change)
    assert.equal((await start()).status,409)
    assert.equal(creates.length,0)
  }
})

test('a different checkout total, order, state or revision never redirects',async()=>{
  for(const change of [{amount_total:181},{currency:'usd'},{client_reference_id:'other'},
      {metadata:{}},{status:'complete'},{mode:'setup'}]){
    const {start,opened}=fixture()
    Object.assign(opened,change)
    const r=await start()
    assert.equal(r.status,409)
    assert.equal((await r.json()).url,undefined)
  }
})

test('records immutable terms and rejects another product at fulfilment',async()=>{
  const {session,send,start,creates,status,guest}=fixture()
  await start()
  assert.equal(creates[0].body.get('adaptive_pricing[enabled]'),'false')
  session.line_items.data[0].price.product='prod_Other'
  assert.equal((await send()).status,400)
  assert.equal((await guest('file')).status,403)
  session.line_items.data[0].price.product=offer.product
  assert.equal((await send()).status,200)
  const row=await status()
  assert.ok(row.created>0)
  assert.deepEqual(row.offer.terms,terms)
  assert.deepEqual(row.offer.accepted,{country:'DE',licence:terms.revision,loss:true,immediate:true})
})

test('unverified or invalid audio never opens checkout',async()=>{
  for(const change of [{checksums:{}},{checksums:{sha256:new Uint8Array(32)}},
      {arrayBuffer:async()=>new ArrayBuffer(wav.length)},{range:{offset:1,length:wav.length}}]){
    const {guest,env,creates}=fixture()
    const get=env.GUEST_AUDIO.get
    env.GUEST_AUDIO.get=async(...args)=>({...await get(...args),...change})
    assert.equal((await guest('offer')).status,503)
    assert.equal(creates.length,0)
  }
})

test('PCM stereo parser rejects mono, compressed, truncated and inconsistent headers',()=>{
  const check=b=>stereo(Uint8Array.from(b).buffer,b.length)
  assert.equal(check(wav),true)
  assert.equal(check(wav.subarray(0,43)),false)
  for (const [at,v] of [[0,0],[4,1],[8,0],[16,8],[20,3],[22,1],[28,0],[32,2],[34,8],[40,1]]) {
    const b=Buffer.from(wav)
    b.writeUInt16LE(v,at)
    assert.equal(check(b),false)
  }
})

test('missing storage checksum blocks delivery even after valid webhook',async()=>{
  const {start,send,guest,env}=fixture()
  await start()
  await send()
  env.GUEST_AUDIO.get=async()=>({size:wav.length,body:wav})
  assert.equal((await guest('file')).status,503)
})

test('24-bit stereo beyond the prefix and 64 MiB limit are checked without reading the full asset',async()=>{
  const header=Buffer.alloc(65536)
  const size=44+48000*6*180
  wav.copy(header,0,0,44)
  header.writeUInt32LE(size-8,4)
  header.writeUInt32LE(288000,28)
  header.writeUInt16LE(6,32)
  header.writeUInt16LE(24,34)
  header.writeUInt32LE(size-44,40)
  assert.ok(stereo(Uint8Array.from(header).buffer,size))
  const {env,guest}=fixture()
  env.GUEST_OFFER=JSON.stringify({...offer,bytes:64*1024*1024+1})
  let calls=0
  env.GUEST_AUDIO.head=async()=>{calls++}
  assert.equal((await guest('offer')).status,503)
  assert.equal(calls,0)
})

test('missing webhook configuration or incorrect credential type cannot open a test checkout',async()=>{
  for(const change of [{STRIPE_WEBHOOK_SECRET:''},{STRIPE_KEY:''},{STRIPE_KEY:'wrong-mode'}]){
    const {env,creates,start,d}=fixture()
    Object.assign(env,change)
    assert.equal((await start()).status,503)
    assert.equal(creates.length,0)
    assert.equal(d.prepare('SELECT count(*) AS n FROM sandbox_downloads').get().n,0)
  }
})

test('temporary catalog outage leaves no order and permits a retry',async()=>{
  const {start,d,creates}=fixture()
  const provider=globalThis.fetch
  globalThis.fetch=async()=>new Response(null,{status:503})
  assert.equal((await start()).status,503)
  assert.equal(d.prepare('SELECT count(*) AS n FROM sandbox_downloads').get().n,0)
  globalThis.fetch=provider
  assert.equal((await start()).status,200)
  assert.equal(creates.length,1)
  assert.equal(creates[0].body.has('payment_method_types[0]'),false)
})

test('duplicate successful events and a delayed failure cannot regrant a disputed order',async()=>{
  const {send,guest,start,status,session}=fixture()
  await start()
  await send('checkout.session.async_payment_failed')
  assert.equal((await guest('file')).status,403)
  await send()
  await send('charge.dispute.closed',{id:'dp_Closed',payment_intent:session.payment_intent,status:'lost'})
  await send('checkout.session.async_payment_succeeded')
  await send('checkout.session.async_payment_failed')
  assert.equal((await status()).status,'disputed')
  assert.equal((await guest('file')).status,403)
})
