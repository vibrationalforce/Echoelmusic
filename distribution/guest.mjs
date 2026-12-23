// One private stereo download per guest order. This never issues software rights.
import {terms,inspectAudio,matches} from './stereo.mjs'
import {hash,uuid} from './rights.mjs'

const maxAge = 3600
const isKey = k => typeof k==='string' && /^[a-f0-9]{64}$/.test(k)
const digest = key => hash('guest-download-v1:'+key)
const only = (data,key) => Object.keys(data).length===1 && Object.hasOwn(data,key)
const publicOffer = ({price,product,...offer}) => ({...offer,sandbox:true})

async function priceSnapshot(env) {
  const {product,price,title,filename,sha256,amount,bytes,country,currency}=JSON.parse(env.GUEST_OFFER)
  if (typeof product!=='string' || !/^prod_[a-zA-Z0-9]+$/.test(product) ||
      typeof price!=='string' || !/^price_[a-zA-Z0-9]+$/.test(price) ||
      typeof title!=='string' || !title.trim() || title.length>120 || /[\x00-\x1f]/.test(title) ||
      typeof filename!=='string' || !/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,80}\.wav$/.test(filename) ||
      !isKey(sha256) || amount!==180 ||
      !Number.isSafeInteger(bytes) || bytes<44 || bytes>64*1024*1024 ||
      country!=='DE' || currency!=='eur') throw Error('unapproved test offer')
  const offer={title,filename,amount,currency,country,bytes,sha256,price,product,terms}
  await inspectAudio(env.GUEST_AUDIO,offer)
  return {...offer,version:await hash(JSON.stringify(offer))}
}

const lookup = `SELECT d.*,h.severity FROM sandbox_downloads d
  LEFT JOIN sandbox_holds h ON d.payment_hash=h.payment_hash`
const state = (order,now) => {
  if (order.severity) return order.severity===2?'revoked':'disputed'
  if (order.review) return 'review'
  if (order.payment_hash) return 'paid'
  return now>=order.created_at+maxAge?'expired':'pending'
}

async function start(env,key,data,now,create,reply,checkPrice) {
  const {version,country,licence,immediate,loss}=data
  if (Object.keys(data).length!==5 || country!=='DE' || licence!==terms.revision ||
      immediate!==true || loss!==true) return reply(400)
  if (!/^whsec_.{18,}$/.test(env.STRIPE_WEBHOOK_SECRET || '')) return reply(503)
  const offer=await priceSnapshot(env)
  if (version!==offer.version || !await checkPrice(env,offer)) return reply(409)
  // Immutable declarations stored with the offer. created_at records initial acceptance.
  offer.accepted={country,licence,immediate,loss}
  const db=env.DB, keyHash=await digest(key)
  // Reserve one immutable order before contacting Stripe, including on concurrent retries.
  const row=await db.prepare(`INSERT INTO sandbox_downloads(key_hash,order_id,offer_json,created_at)
    VALUES(?,?,?,?) ON CONFLICT(key_hash) DO UPDATE SET key_hash=excluded.key_hash
    RETURNING order_id,offer_json,created_at,payment_hash`)
    .bind(keyHash,crypto.randomUUID(),JSON.stringify(offer),now).first()
  if (row.offer_json!==JSON.stringify(offer) || state(row,now)!=='pending') return reply(409)
  const back=env.GUEST_ORIGIN+'/guest/'
  const session=await create(env,'guest-'+row.order_id,{
    mode:'payment',customer_creation:'if_required',client_reference_id:row.order_id,
    billing_address_collection:'required','adaptive_pricing[enabled]':'false',
    expires_at:String(row.created_at+maxAge),
    'metadata[offer]':'stereo_download','metadata[version]':version,
    'line_items[0][price]':offer.price,'line_items[0][quantity]':'1',
    success_url:back,cancel_url:back
  })
  if (session.amount_total!==offer.amount || session.currency!==offer.currency ||
      session.mode!=='payment' || session.status!=='open' ||
      session.client_reference_id!==row.order_id || session.metadata?.version!==version ||
      session.metadata?.offer!=='stereo_download') return reply(409)
  // A verified payment can race the first HTTP response. Never replace another binding.
  const sessionHash=await hash(session.id)
  const bound=await db.prepare(`UPDATE sandbox_downloads SET session_hash=? WHERE key_hash=?
    AND (session_hash IS NULL OR session_hash=?) AND payment_hash IS NULL RETURNING order_id`)
    .bind(sessionHash,keyHash,sessionHash).first()
  return bound ? reply(200,{sandbox:true,url:session.url}) : reply(409)
}

// Called only after raw-body verification, session re-fetch and payment checks in stripe.mjs.
export async function grantDownload(db,s) {
  const order=await db.prepare('SELECT offer_json FROM sandbox_downloads WHERE order_id=?')
    .bind(s.client_reference_id).first()
  if (!order) return false
  const p=JSON.parse(order.offer_json), line=s.line_items.data[0]
  if ((p.product && line.price?.product!==p.product) || s.metadata.version!==p.version || line.price?.id!==p.price ||
      line.price.unit_amount!==p.amount || line.price.currency!==p.currency ||
      s.amount_total!==p.amount || s.currency!==p.currency) return false
  // A paid attempt outside the pilot stays visible for reconciliation. Never retry a charge.
  const review = Number(s.customer_details?.address?.country!==p.country)
  const session=await hash(s.id), payment=await hash('stripe:'+s.payment_intent)
  const row=await db.prepare(`UPDATE sandbox_downloads SET session_hash=?,payment_hash=?,review=?
    WHERE order_id=? AND (session_hash IS NULL OR session_hash=?)
    AND (payment_hash IS NULL OR (payment_hash=? AND review=?)) RETURNING order_id`)
    .bind(session,payment,review,s.client_reference_id,session,payment,review).first()
  return !!row
}

async function deliver(env,order,now,reply) {
  if (state(order,now)!=='paid') return reply(403)
  const p=JSON.parse(order.offer_json)
  const file=await env.GUEST_AUDIO.get(p.sha256)
  if (!matches(file,p) || !file.body) return reply(503)
  return new Response(file.body,{headers:{
    'Content-Type':'audio/wav','Content-Disposition':'attachment; filename="'+p.filename+'"',
    'Content-Length':String(p.bytes),'Cache-Control':'private, no-store',
    'X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer'
  }})
}

export async function guest(request,env,data,now,create,reply,checkPrice) {
  const url=new URL(request.url), path=url.pathname.slice('/v1/guest/'.length)
  if (url.origin!==env.GUEST_ORIGIN ||
      (request.headers.has('origin') && request.headers.get('origin')!==url.origin)) return reply(403)
  const auth=request.headers.get('authorization') || ''
  const empty=Object.keys(data).length===0
  if (path==='offer' && empty) return reply(200,publicOffer(await priceSnapshot(env)))
  const db=env.DB
  if (['library','link','unlink'].includes(path) || (path==='file' && only(data,'order'))) {
    if (!/^Bearer [^\s]{16,4096}$/.test(auth)) return reply(401)
    const account=await env.IDENTITY.subject(auth.slice(7))
    if (!uuid(account)) return reply(401)
    if (path==='library' && empty) {
      const rows=await db.prepare(lookup+' WHERE d.linked_account=? ORDER BY created_at DESC')
        .bind(account).all()
      return reply(200,{downloads:rows.results.map(row=>({order:row.order_id,
        status:state(row,now),offer:publicOffer(JSON.parse(row.offer_json))}))})
    }
    if (path==='file' && uuid(data.order)) {
      const row=await db.prepare(lookup+' WHERE d.linked_account=? AND d.order_id=?')
        .bind(account,data.order).first()
      return row ? deliver(env,row,now,reply) : reply(404)
    }
    if (path==='unlink' && only(data,'order') && uuid(data.order)) {
      const row=await db.prepare(`UPDATE sandbox_downloads SET linked_account=NULL
        WHERE linked_account=? AND order_id=? RETURNING order_id`).bind(account,data.order).first()
      return row ? reply(200,{linked:false}) : reply(404)
    }
    if (!only(data,'key') || !isKey(data.key) || !['link','unlink'].includes(path)) return reply(400)
    const bind=path==='link'
    const where=bind ? `(linked_account IS NULL OR linked_account=?) AND payment_hash IS NOT NULL AND review=0
      AND NOT EXISTS(SELECT 1 FROM sandbox_holds h WHERE h.payment_hash=sandbox_downloads.payment_hash)`
      : 'linked_account=?'
    const row=await db.prepare('UPDATE sandbox_downloads SET linked_account=? WHERE key_hash=? AND '+
      where+' RETURNING order_id').bind(bind?account:null,await digest(data.key),account).first()
    return row ? reply(200,{linked:bind}) : reply(409)
  }
  if (!/^Guest [0-9a-f]{64}$/.test(auth)) return reply(401)
  const key=auth.slice(6)
  if (path==='checkout') return start(env,key,data,now,create,reply,checkPrice)
  if (!empty || !['file','status'].includes(path)) return reply(400)
  const row=await db.prepare(lookup+' WHERE d.key_hash=?').bind(await digest(key)).first()
  if (!row) return reply(404)
  if (path==='file') return deliver(env,row,now,reply)
  return reply(200,{status:state(row,now),created:row.created_at,linked:!!row.linked_account,
    offer:publicOffer(JSON.parse(row.offer_json))})
}
