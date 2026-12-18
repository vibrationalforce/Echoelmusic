import {test,afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {createHmac,randomUUID,randomBytes} from 'node:crypto'
import {offers,rights,storefront,bundle,appleSKU} from '../catalog.mjs'
import {record,entitled,verifyPass,googleAccount,nowSeconds} from '../rights.mjs'
import {appleSandbox} from '../apple-adapter.mjs'
import worker from '../worker.mjs'

const keys = await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify'])
const pub = await crypto.subtle.exportKey('jwk',keys.publicKey)
const priv = await crypto.subtle.exportKey('jwk',keys.privateKey)
const account = randomUUID(), stranger = randomUUID()
const token = randomUUID()
const header = 'Bearer '+token
const webKey = 'whsec_'+randomBytes(20).toString('hex')
const stripeKey = 'sk_test_'+randomBytes(20).toString('hex')
const now = nowSeconds()
const databases = []
globalThis.fetch = () => { throw Error('unmocked network') }
afterEach(()=>{
  globalThis.fetch = () => { throw Error('unmocked network') }
  for(const db of databases.splice(0)) db.close()
})

function sandbox() {
  const d = new DatabaseSync(':memory:')
  databases.push(d)
  d.exec(readFileSync(new URL('../schema.sql',import.meta.url),'utf8'))
  return {
    MODE:'sandbox', IDENTITY:{subject:async t=>t===token ? account:null},
    DB:{prepare(sql) { const stmt=d.prepare(sql)
      return {bind:(...args)=>({first:async()=>stmt.get(...args),all:async()=>({results:stmt.all(...args)})})}
    }}, raw:d, SIGNING_JWK:JSON.stringify(priv),STRIPE_KEY:stripeKey,
    STRIPE_WEBHOOK_SECRET:webKey, PRICE_IDS:JSON.stringify(Object.fromEntries(
      Object.keys(offers).map(id=>[id,'price_'+id]))),
    PLAY_AUTH:{accessToken:async()=>randomUUID()}, PLAY_PACKAGE:'com.example.test'
  }
}
async function request(env,path,body={},auth=header,sig='') {
  const res = await worker.fetch(new Request('https://unit.invalid/v1/'+path,{method:'POST',
    headers:{'content-type':'application/json','Authorization':auth,'stripe-signature':sig},
    body:typeof body==='string'?body:JSON.stringify(body)}),env)
  assert.match(res.headers.get('cache-control'),/no-store/)
  return {status:res.status,...await res.json()}
}
const session = {id:'cs_test_Music',mode:'payment',livemode:false,status:'complete',
  payment_status:'paid',amount_total:1,payment_intent:'pi_Music',client_reference_id:account,
  metadata:{offer:'instruments'},line_items:{has_more:false,data:[{quantity:1,price:{id:'price_instruments'}}]}}
const complete = {type:'checkout.session.completed',livemode:false,data:{object:{id:session.id}}}
const refund = {type:'charge.refunded',livemode:false,data:{object:{refunded:true,payment_intent:session.payment_intent}}}
const stripe = (overrides={})=>{globalThis.fetch=async()=>Response.json({...session,...overrides})}
function send(env,event=complete,time=nowSeconds(),suffix='') {
  const s = JSON.stringify(event)
  const sig = createHmac('sha256',webKey).update(time+'.'+s).digest('hex')
  return request(env,'stripe-events',s+suffix,'','t='+time+',v1='+sig)
}
const apple = {environment:'Sandbox',bundleId:bundle,originalTransactionId:'7654321',transactionId:'7654321',
  type:'Non-Consumable',quantity:1,inAppOwnershipType:'PURCHASED',appAccountToken:account,productId:appleSKU}
function restoreApple(env,changes={}) {
  env.APPLE = {verifiedTransaction:async()=>({...apple,...changes})}
  return request(env,'apple',{transactionId:apple.transactionId})
}
const play = {purchaseStateContext:{purchaseState:'PURCHASED'},testPurchaseContext:{fopType:'TEST'},
  obfuscatedExternalAccountId:await googleAccount(account),acknowledgementState:'ACKNOWLEDGEMENT_STATE_PENDING',
  productLineItem:[{productId:offers.addResonance.google,productOfferDetails:{quantity:1,refundableQuantity:1,
    consumptionState:'CONSUMPTION_STATE_YET_TO_BE_CONSUMED'}}]}

test('two singles, one bundle and upgrades from either side, with no overlapping offer',()=>{
  const all=['instruments','resonance']
  for(const id of all) assert.deepEqual(rights([id]),[id])
  for(const extra of ['addResonance','addInstruments']) assert.deepEqual(rights([extra]),[])
  for(const ids of [['complete'],all,['instruments','addResonance'],['addInstruments','resonance']]) {
    assert.deepEqual(rights(ids),all)
    assert.deepEqual(storefront(rights(ids)),[])
  }
  assert.deepEqual(storefront(['instruments']),['addResonance'])
  assert.deepEqual(storefront(['resonance']),['addInstruments'])
  assert.deepEqual(storefront([]),['instruments','resonance','complete'])
})

test('SQLite enforces immutable owner and one row under retries',async()=>{
  const {DB,raw}=sandbox()
  const buy=(user,item)=>record(DB,'apple','12345678',user,item,false,now)
  await Promise.all(Array.from({length:10},()=>buy(account,'resonance')))
  assert.equal(await buy(stranger,'resonance'),false)
  assert.equal(await buy(account,'complete'),false)
  assert.equal(raw.prepare('select count(*) as n from sandbox_rights').get().n,1)
  assert.deepEqual(await entitled(DB,account,now+86400),[])
  assert.deepEqual(await entitled(DB,stranger,now),[])
})

test('no account supplied by the client, no live or disabled service',async()=>{
  const e=sandbox()
  for(const mode of [undefined,'live','production']) assert.equal((await request({...e,MODE:mode},'restore')).status,503)
  assert.equal((await request(e,'restore',{},'')).status,401)
  assert.equal((await request(e,'restore',{account:stranger})).status,404)
  assert.equal((await request(e,'checkout',{account,offer:'instruments'})).status,400)
  assert.equal((await request(e,'checkout',{offer:'addResonance'})).status,409)
  assert.equal((await request(e,'restore','x'.repeat(65537))).status,400)
  assert.equal((await request(e,'restore')).pass,null)
})

test('Stripe hosted checkout binds price to owner, deduplicates replay and never grants on redirect',async()=>{
  const e=sandbox(), calls=[]
  globalThis.fetch=async (url,init)=>{
    calls.push({url,init})
    return Response.json({id:session.id,livemode:false,url:'https://checkout.stripe.com/c/pay/test'})
  }
  for(let i=0;i<2;i++) assert.equal((await request(e,'checkout',{offer:'resonance'})).status,200)
  assert.equal(calls[0].init.body.get('line_items[0][price]'),'price_resonance')
  assert.equal(calls[0].init.body.get('client_reference_id'),account)
  assert.equal(calls[0].init.headers['Idempotency-Key'],calls[1].init.headers['Idempotency-Key'])
  assert.equal((await request(e,'restore')).pass,null)
  for(const change of [{STRIPE_KEY:'invalid'},{PRICE_IDS:'{}'},{PRICE_IDS:'{"a":"price_a"}'}])
    assert.equal((await request({...e,...change},'checkout',{offer:'resonance'})).status,503)
  assert.equal(calls.length,2)
})

test('Stripe rejects changed bytes, old signatures, live events and wrong prices',async()=>{
  const e=sandbox()
  stripe()
  assert.equal((await send(e,complete,now,' ')).status,400)
  assert.equal((await send(e,complete,now-360)).status,400)
  assert.equal((await send(e,{...complete,livemode:true})).status,400)
  for(const bad of [{livemode:true},{amount_total:0},{mode:'subscription'},{metadata:{offer:'complete'}},
    {line_items:{...session.line_items,has_more:true}},{client_reference_id:'not authenticated'}]) {
    stripe(bad)
    assert.equal((await send(e)).status,400)
  }
  assert.equal((await request(e,'restore')).pass,null)
})

test('delayed Stripe payment, refund and reversed arrival order',async()=>{
  for (const reversed of [true,false]) {
    const e=sandbox()
    stripe({payment_status:'unpaid'})
    assert.equal((await send(e)).status,200)
    assert.equal((await request(e,'restore')).pass,null)
    if(reversed) await send(e,refund)
    stripe()
    assert.equal((await send(e,{...complete,type:'checkout.session.async_payment_succeeded'})).status,200)
    if(!reversed) {
      assert.deepEqual((await request(e,'restore')).owned,['instruments'])
      assert.equal((await request(e,'checkout',{offer:'complete'})).status,409)
      await send(e,refund)
    }
    await send(e)
    assert.equal((await request(e,'restore')).pass,null)
  }
})

test('Apple adapter verifies Apple response and refuses absent roots',async()=>{
  assert.throws(()=>appleSandbox({},[],{}))
  const sdk={Environment:{SANDBOX:'Sandbox'},AppStoreServerAPIClient:class {
    getTransactionInfo(id){return {signedTransactionInfo:'fixture-'+id}}
  },SignedDataVerifier:class {
    verifyAndDecodeTransaction(data){assert.equal(data,'fixture-7654321');return apple}
  }}
  assert.deepEqual(await appleSandbox(sdk,['fixture'],{}).verifiedTransaction('7654321'),apple)
})

test('Apple verifies account, app, original transaction, type, status and product',async()=>{
  const e=sandbox()
  for(const bad of [{environment:'Production'},{bundleId:'x'},{appAccountToken:stranger},{productId:'x'},
    {inAppOwnershipType:'FAMILY_SHARED'},{type:'Consumable'},{transactionId:'111111'},{quantity:2}])
    assert.equal((await restoreApple(e,bad)).status,403)
  const result=await restoreApple(e)
  assert.deepEqual(result.owned,['instruments'])
  assert.equal((await restoreApple(e,{revocationDate:123})).status,403)
  assert.equal((await restoreApple(e)).status,403)
  assert.equal((await request(e,'restore')).pass,null)
})

test('Apple purchase plus Google upgrade restores on another client, then cancels independently',async()=>{
  const e=sandbox()
  await restoreApple(e)
  const body={purchaseToken:randomUUID()}
  let get=play, acknowledgements=0
  globalThis.fetch=async (url,init)=>{
    if (init.method==='POST') {
      assert.match(url,/products\/add_resonance_v1\/tokens\/.+:acknowledge$/)
      acknowledgements++
      return new Response(null,{status:204})
    }
    return Response.json(get)
  }
  for(const bad of [{testPurchaseContext:null},{obfuscatedExternalAccountId:await googleAccount(stranger)},
    {purchaseStateContext:{purchaseState:'PENDING'}},{productLineItem:[]}]) {
    get={...play,...bad}
    assert.equal((await request(e,'play',body)).status,403)
  }
  get=play
  assert.equal((await request(e,'play',body)).status,200)
  assert.equal(acknowledgements,1)
  assert.deepEqual((await request(e,'restore')).owned,['instruments','resonance'])
  get={...play,purchaseStateContext:{purchaseState:'CANCELLED'}}
  await request(e,'play',body)
  assert.deepEqual((await request(e,'restore')).owned,['instruments'])
  assert.equal(JSON.stringify(e.raw.prepare('select * from sandbox_rights').all()).includes(body.purchaseToken),false)
})

test('signed offline proof checks owner, signature, scope, validity and uses no network',async()=>{
  const e=sandbox()
  const result=await restoreApple(e)
  assert.equal(await verifyPass(pub,result.pass,account,'instruments'),true)
  for(const params of [[pub,result.pass,stranger,'instruments'],[pub,result.pass,account,'resonance'],
    [pub,result.pass+'x',account,'instruments'],[priv,result.pass,account,'instruments'],
    [pub,result.pass,account,'instruments',now+8*86400],[pub,result.pass,account,'instruments',now-60]])
    assert.equal(await verifyPass(...params),false)
})

test('after a refund, online restore stops and the last offline proof expires exactly at seven days',async()=>{
  const e=sandbox()
  stripe()
  await send(e)
  const {pass}=await request(e,'restore')
  const {iat}=JSON.parse(Buffer.from(pass.split('.')[0],'base64url'))
  await send(e,refund)
  assert.equal((await request(e,'restore')).pass,null)
  for(const [delta,valid] of [[0,true],[7*86400-1,true],[7*86400,false],[30*86400,false]])
    assert.equal(await verifyPass(pub,pass,account,'instruments',iat+delta),valid)
})

test('disputes are scoped to one payment and clearing one dispute cannot cancel a different hold',async()=>{
  const e=sandbox()
  stripe()
  await send(e)
  const change=(id,status)=>send(e,{type:'charge.dispute.'+(status?'closed':'created'),
    livemode:false,data:{object:{payment_intent:session.payment_intent,id,status}}})
  await change('dp_A')
  await change('dp_B')
  await change('dp_A','won')
  assert.equal((await request(e,'restore')).pass,null)
  await change('dp_B','won')
  assert.deepEqual((await request(e,'restore')).owned,['instruments'])
  await change('dp_C','lost')
  await change('dp_C','won')
  await send(e)
  assert.equal((await request(e,'restore')).pass,null)
  stripe({payment_intent:'pi_BoughtAgain'})
  await send(e)
  assert.deepEqual((await request(e,'restore')).owned,['instruments'])
})
