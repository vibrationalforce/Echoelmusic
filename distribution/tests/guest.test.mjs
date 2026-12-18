import {test,afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {createHash,createHmac,randomUUID,randomBytes} from 'node:crypto'
import worker from '../worker.mjs'

const origin='https://studio.invalid'
const sha=data=>createHash('sha256').update(data).digest('hex')
const guestKey=()=>randomBytes(32).toString('hex')
const auth='Guest '+guestKey(), owner='Bearer '+randomUUID(), other='Bearer '+randomUUID()
const wav=randomBytes(128)
const offer={title:'Stereo Test',filename:'Test.wav',price:'price_Stereo',
  amount:180,country:'DE',currency:'eur',sha256:sha(wav),bytes:wav.length}
const dbs=[]
afterEach(()=>{for(const d of dbs.splice(0)) d.close()})

function fixture() {
  const d=new DatabaseSync(':memory:')
  dbs.push(d)
  d.exec(readFileSync(new URL('../schema.sql',import.meta.url),'utf8'))
  const env={MODE:'sandbox',GUEST_ORIGIN:origin,GUEST_OFFER:JSON.stringify(offer),
    GUEST_AUDIO:{
      head:async k=>k===sha(wav)?{size:wav.length}:null,
      get:async k=>k===sha(wav)?{size:wav.length,body:wav}:null
    },
    GUEST_SITE:{fetch:async r=>{
      assert.equal(r.headers.has('authorization'),false)
      return new Response(readFileSync(new URL('../guest-site'+(new URL(r.url).pathname==='/'?
        '/index.html':new URL(r.url).pathname),import.meta.url)))
    }},
    DB:{prepare(sql){const stmt=d.prepare(sql)
      return {bind:(...args)=>({first:async()=>stmt.get(...args),all:async()=>({results:stmt.all(...args)})})}
    }},
    IDENTITY:{subject:async token=>[owner,other].includes('Bearer '+token)?token:null},
    STRIPE_KEY:'sk_test_'+guestKey(),STRIPE_WEBHOOK_SECRET:'whsec_'+guestKey()}
  const call=(path,input={},authorization=auth,headers={})=>worker.fetch(new Request(origin+'/v1/'+path,{
    method:'POST',headers:{'Content-Type':'application/json',authorization,...headers},body:JSON.stringify(input)
  }),env)
  const guest=(path,input,who,headers)=>call('guest/'+path,input,who,headers)
  const status=async()=> (await guest('status')).json()
  async function start(key=auth) {
    const {version}=await (await guest('offer',{},'')).json()
    return guest('checkout',{version},key)
  }
  const session={id:'cs_test_One',mode:'payment',livemode:false,status:'complete',
    payment_status:'paid',payment_intent:'pi_First',amount_total:offer.amount,currency:'eur',
    customer_details:{address:{country:'DE'}},line_items:{has_more:false,data:[{
      quantity:1,price:{id:offer.price,unit_amount:offer.amount,currency:'eur'}}]}}
  const creates=[]
  globalThis.fetch=async (url,init)=>{
    assert.equal(url.startsWith('https://api.stripe.com/v1/checkout/sessions'),true)
    assert.equal(init.redirect,'error')
    if(init.method==='POST') {
      creates.push(init)
      session.client_reference_id=init.body.get('client_reference_id')
      session.metadata={offer:init.body.get('metadata[offer]'),version:init.body.get('metadata[version]')}
      return Response.json({id:session.id,livemode:false,url:'https://checkout.stripe.com/c/pay/fixture'})
    }
    return Response.json(session)
  }
  const send=(type='checkout.session.completed',object={id:session.id})=>{
    const input={type,livemode:false,data:{object}}
    const ts=Math.floor(Date.now()/1000)
    const sig=createHmac('sha256',env.STRIPE_WEBHOOK_SECRET).update(ts+'.'+JSON.stringify(input)).digest('hex')
    return call('stripe-events',input,'',{'stripe-signature':'t='+ts+',v1='+sig})
  }
  return {d,env,call,guest,status,start,session,creates,send}
}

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
  assert.equal((await guest('checkout',{version:'old'})).status,409)
  env.GUEST_OFFER=JSON.stringify({...offer,amount:300})
  assert.equal((await guest('checkout',{version:open.version})).status,409)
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
  env.GUEST_OFFER=JSON.stringify({...offer,amount:500,price:'price_Changed'})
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
