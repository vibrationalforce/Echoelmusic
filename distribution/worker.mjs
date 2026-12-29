import {storefront} from './catalog.mjs'
import {uuid, entitled, googleAccount, nowSeconds, signPass} from './rights.mjs'
import {guest} from './guest.mjs'
import {checkout, webhook, createSession, checkStereoPrice} from './stripe.mjs'
import {restoreApple, restorePlay} from './stores.mjs'

const reply = (status, data={}) => Response.json(data,{status,
  headers:{'Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff'}})

async function body(request) {
  const reader = request.body?.getReader()
  if (!reader) return ''
  const decoder = new TextDecoder('utf-8',{fatal:true,ignoreBOM:true})
  let total = 0, text = ''
  while (true) {
    const {value,done} = await reader.read()
    if (done) return text + decoder.decode()
    if ((total += value.byteLength) > 65536) {
      await reader.cancel()
      return ''
    }
    text += decoder.decode(value,{stream:true})
  }
}

export default {
  async fetch(request, env) {
    if (env.MODE !== 'sandbox') return reply(503,{error:'disabled'})
    const url = new URL(request.url)
    if (url.protocol !== 'https:' || url.search) return reply(400)
    if (request.method==='GET' && url.origin===env.GUEST_ORIGIN &&
        ['/guest/','/guest/guest.css','/guest/guest.js'].includes(url.pathname)) {
      if (!env.GUEST_SITE) return reply(404)
      try {
        const path=url.pathname.slice('/guest'.length)
        // No forwarding headers, cookies, keys or referrer to the asset binding.
        const file=await env.GUEST_SITE.fetch(new Request(url.origin+path,{redirect:'manual'}))
        if (file.status!==200) return reply(404)
        return new Response(file.body,{headers:{
          'Content-Type':path==='/'?'text/html; charset=utf-8':path.endsWith('.css')?'text/css':'text/javascript',
          'Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff',
          'Referrer-Policy':'no-referrer','Permissions-Policy':'camera=(), microphone=(), geolocation=()',
          'Content-Security-Policy':"default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
        }})
      } catch {return reply(503)}
    }
    if (request.method !== 'POST' ||
        request.headers.get('content-type')?.split(';')[0] !== 'application/json') return reply(400)
    const now = nowSeconds()
    try {
      const raw = await body(request)
      if (!raw) return reply(400)
      if (url.pathname === '/v1/stripe-events') {
        return reply(await webhook(env,raw,request.headers.get('stripe-signature'),now) ? 200 : 400)
      }
      let data
      try { data = JSON.parse(raw) } catch { return reply(400) }
      if (!data || typeof data !== 'object' || Array.isArray(data)) return reply(400)
      if (url.pathname.startsWith('/v1/guest/')) {
        return await guest(request,env,data,now,createSession,reply,checkStereoPrice)
      }
      const auth = request.headers.get('authorization')
      if (!/^Bearer [^\s]{16,4096}$/.test(auth || '')) return reply(401)
      const account = await env.IDENTITY.subject(auth.slice(7))
      if (!uuid(account)) return reply(401)
      const only = key => Object.keys(data).length === 1 && Object.hasOwn(data,key)
      if (url.pathname === '/v1/checkout') {
        if (!only('offer')) return reply(400)
        const choices = storefront(await entitled(env.DB,account,now))
        if (!choices.includes(data.offer)) return reply(409)
        return reply(200,await checkout(env,account,data.offer,now))
      }
      if (url.pathname === '/v1/apple') {
        if (!only('transactionId')) return reply(400)
        if (!await restoreApple(env,account,data.transactionId,now)) return reply(403)
      } else if (url.pathname === '/v1/play') {
        if (!only('purchaseToken')) return reply(400)
        if (!await restorePlay(env,account,data.purchaseToken,now)) return reply(403)
      } else if (url.pathname !== '/v1/restore' || Object.keys(data).length) return reply(404)
      const owned = await entitled(env.DB,account,now)
      const pass = owned.length ? await signPass(JSON.parse(env.SIGNING_JWK),account,owned,now) : null
      return reply(200,{sandbox:true,owned,offers:storefront(owned),pass,
        appleAccountToken:account,googleAccountId:await googleAccount(account)})
    } catch {
      // Return a retryable failure, never leak upstream payment data or tokens.
      return reply(503,{error:'verification_unavailable'})
    }
  }
}
