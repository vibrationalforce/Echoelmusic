import { bytes, hash, uuid, record } from './rights.mjs'
import {grantDownload} from './guest.mjs'
import { isOffer } from './catalog.mjs'

const api = 'https://api.stripe.com/v1/checkout/sessions'
const pi = s => typeof s === 'string' && /^pi_[a-zA-Z0-9]+$/.test(s)

function options(env) {
  if (env.MODE!=='sandbox' || !/^(?:rk|sk)_test_[A-Za-z0-9]+$/.test(env.STRIPE_KEY || '')) throw new Error('test keys only')
  return {signal:AbortSignal.timeout(10000),redirect:'error',headers:{Authorization:'Bearer '+env.STRIPE_KEY}}
}

function priceFor(env, id) {
  const prices = JSON.parse(env.PRICE_IDS)
  const ids = Object.values(prices)
  if (!isOffer(id) || !Object.hasOwn(prices,id) || new Set(ids).size !== ids.length ||
      Object.keys(prices).some(k => !isOffer(k) || !/^price_[A-Za-z0-9]+$/.test(prices[k])))
    throw new Error('price mapping')
  return prices[id]
}

export async function checkout(env, account, id, now) {
  const price = priceFor(env,id)
  const op = await hash([account,id,price,Math.floor(now/1800)].join(':'))
  const session=await createSession(env,op,{
    mode:'payment', client_reference_id:account, 'metadata[offer]':id,
    'line_items[0][price]':price, 'line_items[0][quantity]':'1',
    success_url:'https://echoelmusic.com/', cancel_url:'https://echoelmusic.com/'
  })
  return {url:session.url}
}

export async function createSession(env,operation,fields) {
  const init=options(env)
  init.headers['Idempotency-Key']=operation
  init.method='POST'
  init.body=new URLSearchParams(fields)
  const r = await fetch(api,init)
  if (!r.ok) throw new Error('checkout unavailable')
  const s = await r.json()
  if (s.livemode !== false || !/^cs_test_[a-zA-Z0-9]+$/.test(s.id) ||
      typeof s.url!=='string' || !s.url.startsWith('https://checkout.stripe.com/') ||
      new URL(s.url).origin !== 'https://checkout.stripe.com') throw new Error('invalid session')
  return s
}

// Verify the exact UTF-8 bytes before parsing, including during webhook key rotation.
async function signed(raw, header, secret, now) {
  if (!header || !secret?.startsWith('whsec_') || secret.length < 24) return false
  const parts = header.split(',').map(p => p.trim())
  const times = parts.filter(p => /^t=\d+$/.test(p))
  if (times.length !== 1 || Math.abs(Number(times[0].slice(2))-now)>300) return false
  const key = await crypto.subtle.importKey('raw',bytes(secret),{name:'HMAC', hash:'SHA-256'},false,['verify'])
  for (const p of parts.filter(p => /^v1=[a-f0-9]{64}$/.test(p))) {
    const sig = Uint8Array.from(p.slice(3).match(/../g), x => parseInt(x,16))
    if (await crypto.subtle.verify('HMAC',key,sig,bytes(times[0].slice(2)+'.'+raw))) return true
  }
  return false
}

export async function webhook(env, raw, header, now) {
  if (!await signed(raw,header,env.STRIPE_WEBHOOK_SECRET,now)) return false
  const event = JSON.parse(raw)
  if (event.livemode !== false) return false
  const obj = event.data.object
  if (['charge.refunded','charge.dispute.created','charge.dispute.closed'].includes(event.type)) {
    if (!pi(obj.payment_intent)) return false
    const payment=await hash('stripe:'+obj.payment_intent)
    const refund=event.type==='charge.refunded'
    if (refund && typeof obj.refunded!=='boolean') return false
    if (!refund && !/^dp_[a-zA-Z0-9]+$/.test(obj.id)) return false
    const reason=refund?'refund':await hash('dispute:'+obj.id)
    const state=refund?(obj.refunded?'refunded':'partial'):
      event.type==='charge.dispute.created'?'open':obj.status==='won'?'won':'lost'
    // Track each dispute independently. A terminal refund or loss cannot be
    // undone by late payment, partial refund, or replaying an open dispute.
    await env.DB.prepare(`INSERT INTO sandbox_adjustments(payment_hash,reason,state)
      VALUES(?,?,?) ON CONFLICT(payment_hash,reason) DO UPDATE SET state=excluded.state
      WHERE sandbox_adjustments.state IN ('partial','open')
        OR (sandbox_adjustments.state='won' AND excluded.state='lost')
      RETURNING state`).bind(payment,reason,state).first()
    return true
  }
  if (!['checkout.session.completed','checkout.session.async_payment_succeeded'].includes(event.type)) return true
  if (!/^cs_test_[a-zA-Z0-9]+$/.test(obj.id)) return false
  // Checkout redirects carry no authority. Re-fetch the paid session, line item and amount.
  const response = await fetch(api+'/'+obj.id+'?expand[]=line_items',options(env))
  if (!response.ok) throw new Error('retry verify')
  const s = await response.json()
  if (s.id !== obj.id || s.mode !== 'payment' || s.livemode !== false) return false
  if (s.payment_status === 'unpaid') return event.type === 'checkout.session.completed'
  const id = s.metadata?.offer
  const lines = s.line_items
  if (s.payment_status !== 'paid' || s.status !== 'complete' || !pi(s.payment_intent) ||
      !uuid(s.client_reference_id) || !Number.isSafeInteger(s.amount_total) || s.amount_total <= 0 ||
      lines?.has_more !== false || !Array.isArray(lines.data) || lines.data.length!==1 ||
      lines.data[0]?.quantity!==1) return false
  if (id==='stereo_download') return grantDownload(env.DB,s)
  if (!isOffer(id) || lines.data[0].price?.id !== priceFor(env,id)) return false
  await record(env.DB,'stripe',s.payment_intent,s.client_reference_id,id,false,now)
  return true
}

// Validate the test catalog before reserving an order or creating Checkout.
export async function checkStereoPrice(env,p) {
  const res=await fetch('https://api.stripe.com/v1/prices/'+p.price+'?expand[]=product',options(env))
  if (!res.ok) throw Error('price lookup unavailable')
  return matchesStereoPrice(await res.json(),p)
}

export function matchesStereoPrice(price,p) {
  const product=price?.product
  if (!product || !p || p.amount!==180 || p.currency!=='eur' ||
      !/^price_[A-Za-z0-9]+$/.test(p.price) || !/^prod_[A-Za-z0-9]+$/.test(p.product)) return false
  return price.id===p.price && price.active===true && price.livemode===false &&
    price.type==='one_time' && price.billing_scheme==='per_unit' && price.custom_unit_amount===null &&
    price.unit_amount===p.amount && price.currency===p.currency &&
    product?.id===p.product && product.active===true && product.livemode===false
}
