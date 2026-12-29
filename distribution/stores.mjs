import {bundle, offers} from './catalog.mjs'
import {googleAccount,record} from './rights.mjs'

const bySKU = (store,sku) => Object.keys(offers).find(k=>offers[k][store] === sku)
const transactionID = id => typeof id === 'string' && /^[0-9]{6,32}$/.test(id)

// Only server bindings can supply verified Apple data and short-lived Google access tokens.
// The HTTP client never supplies claims, product identifiers, or a store authorization header.
export async function restoreApple(env,account,id,now) {
  if (!transactionID(id)) return false
  const p = await env.APPLE.verifiedTransaction(id)
  const offer = bySKU('apple',p?.productId)
  if (!offer || p.environment !== 'Sandbox' || p.bundleId !== bundle || p.transactionId !== id ||
      !transactionID(p.originalTransactionId) || p.type !== 'Non-Consumable' || p.quantity !== 1 ||
      p.inAppOwnershipType !== 'PURCHASED' || p.appAccountToken?.toLowerCase() !== account) return false
  return record(env.DB,'apple',p.originalTransactionId,account,offer,p.revocationDate != null,now)
}

export async function restorePlay(env,account,token,now) {
  if (typeof token !== 'string' || !/^[a-zA-Z0-9_.:-]{12,2048}$/.test(token) ||
      !/^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$/.test(env.PLAY_PACKAGE || '')) return false
  const key = await env.PLAY_AUTH.accessToken()
  if (!key) throw new Error('missing access')
  const init = {headers:{Authorization:'Bearer '+key},redirect:'error'}
  const api = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/'+env.PLAY_PACKAGE+'/purchases/'
  const t = encodeURIComponent(token)
  const r = await fetch(api+'productsv2/tokens/'+t,init)
  if (!r.ok) throw new Error('retry play')
  const p = await r.json()
  if (p.testPurchaseContext?.fopType !== 'TEST' || p.obfuscatedExternalAccountId !== await googleAccount(account) ||
      p.productLineItem?.length !== 1) return false
  const line = p.productLineItem[0]
  const id = bySKU('google',line.productId)
  if (!id) return false
  const state = p.purchaseStateContext?.purchaseState
  if (state === 'CANCELLED') return record(env.DB,'google',token,account,id,true,now)
  const details = line.productOfferDetails
  if (state !== 'PURCHASED' || details?.quantity !== 1 || details.refundableQuantity !== 1 ||
      details.rentOfferDetails || details.consumptionState !== 'CONSUMPTION_STATE_YET_TO_BE_CONSUMED' ||
      !['ACKNOWLEDGEMENT_STATE_PENDING','ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED'].includes(p.acknowledgementState)) return false
  if (!await record(env.DB,'google',token,account,id,false,now)) return false
  if (p.acknowledgementState === 'ACKNOWLEDGEMENT_STATE_PENDING') {
    const ack = await fetch(api+'products/'+line.productId+'/tokens/'+t+':acknowledge',
      {...init,method:'POST',headers:{...init.headers,'Content-Type':'application/json'},body:'{}'})
    if (!ack.ok) throw new Error('retry acknowledgment')
  }
  return true
}
