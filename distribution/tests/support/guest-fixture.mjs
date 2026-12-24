import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {createHash,createHmac,randomUUID,randomBytes} from 'node:crypto'
import worker from '../../worker.mjs'

import {syntheticWav} from './stereo-fixture.mjs'
import {terms} from '../../stereo.mjs'
const origin='https://studio.invalid'
const sha=data=>createHash('sha256').update(data).digest('hex')
const guestKey=()=>randomBytes(32).toString('hex')
const auth='Guest '+guestKey(), owner='Bearer '+randomUUID(), other='Bearer '+randomUUID()
const wav=syntheticWav()
const accept=version=>({version,country:'DE',licence:terms.revision,immediate:true,loss:true})
const offer={product:'prod_Stereo',title:'Stereo Test',filename:'Test.wav',price:'price_Stereo',
  amount:180,country:'DE',currency:'eur',sha256:sha(wav),bytes:wav.length}
const dbs=[]
const initialFetch=globalThis.fetch
function cleanup() {
  globalThis.fetch=initialFetch
  for(const d of dbs.splice(0)) d.close()
}

function fixture(audio=wav) {
  const wav=audio
  const info={size:wav.length,checksums:{sha256:Buffer.from(sha(wav),'hex')}}
  const item={...offer,bytes:wav.length,sha256:sha(wav)}
  const d=new DatabaseSync(':memory:')
  dbs.push(d)
  d.exec(readFileSync(new URL('../../schema.sql',import.meta.url),'utf8'))
  const env={MODE:'sandbox',GUEST_ORIGIN:origin,GUEST_OFFER:JSON.stringify(item),
    GUEST_AUDIO:{
      head:async k=>k===sha(wav)?info:null,
      get:async (k,{range}={})=>k===sha(wav)?{...info,range,body:wav,
        arrayBuffer:async()=>Uint8Array.from(wav.subarray(0,range.length)).buffer}:null
    },
    GUEST_SITE:{fetch:async r=>{
      assert.equal(r.headers.has('authorization'),false)
      return new Response(readFileSync(new URL('../../guest-site'+(new URL(r.url).pathname==='/'?
        '/index.html':new URL(r.url).pathname),import.meta.url)))
    }},
    DB:{prepare(sql){const stmt=d.prepare(sql)
      return {bind:(...args)=>({first:async()=>stmt.get(...args),all:async()=>({results:stmt.all(...args)})})}
    }},
    IDENTITY:{subject:async token=>[owner,other].includes('Bearer '+token)?token:null},
    STRIPE_KEY:'rk_test_'+guestKey(),STRIPE_WEBHOOK_SECRET:'whsec_'+guestKey()}
  const call=(path,input={},authorization=auth,headers={})=>worker.fetch(new Request(origin+'/v1/'+path,{
    method:'POST',headers:{'Content-Type':'application/json',authorization,...headers},body:JSON.stringify(input)
  }),env)
  const guest=(path,input,who,headers)=>call('guest/'+path,input,who,headers)
  const status=async()=> (await guest('status')).json()
  async function start(key=auth) {
    const {version}=await (await guest('offer',{},'')).json()
    return guest('checkout',accept(version),key)
  }
  const session={id:'cs_test_One',mode:'payment',livemode:false,status:'complete',
    payment_status:'paid',payment_intent:'pi_First',amount_total:offer.amount,currency:'eur',
    customer_details:{address:{country:'DE'}},line_items:{has_more:false,data:[{
      quantity:1,price:{product:offer.product,id:offer.price,unit_amount:offer.amount,currency:'eur'}}]}}
  const price={id:offer.price,active:true,livemode:false,type:'one_time',unit_amount:180,
    billing_scheme:'per_unit',custom_unit_amount:null,currency:'eur',
    product:{id:offer.product,active:true,livemode:false}}
  const opened={}
  const creates=[]
  globalThis.fetch=async (url,init)=>{
    if(url==='https://api.stripe.com/v1/prices/'+JSON.parse(env.GUEST_OFFER).price+'?expand[]=product') {
      assert.equal(init.redirect,'error')
      assert.equal(init.method,undefined)
      return Response.json(price)
    }
    assert.equal(url.startsWith('https://api.stripe.com/v1/checkout/sessions'),true)
    assert.equal(init.redirect,'error')
    if(init.method==='POST') {
      creates.push(init)
      session.client_reference_id=init.body.get('client_reference_id')
      session.metadata={offer:init.body.get('metadata[offer]'),version:init.body.get('metadata[version]')}
      return Response.json({...session,status:'open',payment_status:'unpaid',
        url:'https://checkout.stripe.com/c/pay/fixture',...opened})
    }
    return Response.json(session)
  }
  const send=(type='checkout.session.completed',object={id:session.id})=>{
    const input={type,livemode:false,data:{object}}
    const ts=Math.floor(Date.now()/1000)
    const sig=createHmac('sha256',env.STRIPE_WEBHOOK_SECRET).update(ts+'.'+JSON.stringify(input)).digest('hex')
    return call('stripe-events',input,'',{'stripe-signature':'t='+ts+',v1='+sig})
  }
  return {d,env,call,guest,status,start,session,creates,send,price,opened}
}

export {fixture,cleanup,origin,sha,guestKey,auth,owner,other,wav,accept,offer}
