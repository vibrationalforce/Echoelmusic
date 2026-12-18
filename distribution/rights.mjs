// Worker and clients use Web Crypto. Trusted keys come from configuration, never the token.
import { rights, isOffer } from './catalog.mjs'
const encoder = new TextEncoder()
export const bytes = text => encoder.encode(text)
export const hex = data => Array.from(new Uint8Array(data), x => x.toString(16).padStart(2, '0')).join('')
export const hash = async text => hex(await crypto.subtle.digest('SHA-256', bytes(text)))
export const uuid = value => typeof value === 'string' &&
  /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(value)
export const nowSeconds = () => Math.floor(Date.now()/1000)
const curve = {name: 'ECDSA', namedCurve: 'P-256'}
const suite = {name: 'ECDSA', hash: 'SHA-256'}
const issuer = 'echoelmusic:store:sandbox'
const maxAge = 7 * 86400
const encode = data => btoa(String.fromCharCode(...new Uint8Array(data)))
  .replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'')
function decode(s) {
  const b = Uint8Array.from(atob(s.replaceAll('-','+').replaceAll('_','/')), c => c.charCodeAt(0))
  if (encode(b) !== s) throw new Error('encoding')
  return b
}
export const googleAccount = id => hash('play-sandbox:' + id)
export async function signPass(privateJWK, account, owned, now) {
  if (!uuid(account) || !owned.length || rights(owned).join() !== owned.join()) throw new Error('account')
  const claims = {iss:issuer, sub:account, scope:owned, iat:now, exp:now+maxAge}
  const body = encode(bytes(JSON.stringify(claims)))
  const key = await crypto.subtle.importKey('jwk', privateJWK, curve, false, ['sign'])
  const sig = await crypto.subtle.sign(suite, key, bytes(body))
  return body + '.' + encode(sig)
}

// This verifies a sandbox receipt only. Never feed this result into a production unlock.
export async function verifyPass(publicJWK, token, account, feature, now = nowSeconds()) {
  try {
    if (!uuid(account) || typeof token !== 'string' || token.length > 1024 ||
        !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token) || publicJWK.d) return false
    const [body,signature] = token.split('.')
    const key = await crypto.subtle.importKey('jwk', publicJWK, curve, false, ['verify'])
    if (!await crypto.subtle.verify(suite, key, decode(signature), bytes(body))) return false
    const p = JSON.parse(new TextDecoder().decode(decode(body)))
    return p.iss === issuer && p.sub === account && Array.isArray(p.scope) &&
      rights(p.scope).join() === p.scope.join() && p.scope.includes(feature) &&
      Number.isSafeInteger(now) && Number.isSafeInteger(p.iat) && Number.isSafeInteger(p.exp) &&
      p.iat <= now && now < p.exp && p.exp - p.iat === maxAge
  } catch { return false }
}

// Atomic upsert, also for out-of-order webhooks. Never transfer an existing receipt.
// Refund is terminal for this receipt only. Repurchase has a different receipt.
export async function record(db, store, reference, account, product, revoked, now) {
  if (!reference || (!revoked && (!isOffer(product) || !uuid(account)))) throw new Error('invalid purchase')
  const digest = await hash(store + ':' + reference)
  const row = await db.prepare(`
    INSERT INTO sandbox_rights(store,receipt_hash,account,product,revoked,checked_at)
    VALUES(?,?,?,?,?,?)
    ON CONFLICT(store,receipt_hash) DO UPDATE SET
      revoked = MAX(sandbox_rights.revoked,excluded.revoked),
      checked_at = MAX(sandbox_rights.checked_at,excluded.checked_at)
    WHERE excluded.revoked=1 OR
      (sandbox_rights.revoked=0 AND sandbox_rights.account=excluded.account AND sandbox_rights.product=excluded.product)
    RETURNING revoked`).bind(store,digest,revoked ? null : account,product,+revoked,now).first()
  return row?.revoked === 0
}

export async function entitled(db, account, now) {
  // Mobile requires a fresh provider lookup before renewal. Stripe has signed refund events.
  const rows = await db.prepare(`
    SELECT DISTINCT product FROM sandbox_rights WHERE account=? AND revoked=0
    AND (store='stripe' OR checked_at>?)
    AND (store!='stripe' OR NOT EXISTS(
      SELECT 1 FROM sandbox_holds h WHERE h.payment_hash=sandbox_rights.receipt_hash)) `).bind(account,now-86400).all()
  return rights(rows.results.map(row => row.product))
}
