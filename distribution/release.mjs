// No deployment privileges. Summarize launch evidence from a checkout for one UTC instant.
// Never turn preview observations into offers. A local candidate can be tested before publication.
import {readFileSync,existsSync} from 'node:fs'
import {join,resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {appleSKU,offers} from './catalog.mjs'

const families = {
  ios: ['apple','iphone','ipad','auv3'],
  macos: ['apple','mac','auv3'],
  android: ['google','android'],
  windows: ['desktop','windows','vst3'],
  linux: ['desktop','linux','vst3']
}
const evidence = ['release_evidence','fulfilment_evidence','approval_evidence']
const commit = s => typeof s === 'string' && /^[a-f0-9]{40}$/.test(s) && !/^0+$/.test(s)
const reviewed = row => row?.state === 'approved' && evidence.every(k=>commit(row[k]))
const listing = {
  ios: row=> row.kind === 'ios' && /^https:\/\/apps\.apple\.com\/app\/(?:echoelmusic[a-z0-9-]*\/)?id6757957358$/.test(row.checkout),
  macos: row=>/^[1-9][0-9]{6,11}$/.test(row.listing_id),
  android: row=>/^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/.test(row.listing_id),
  windows: row=>/^[A-Z0-9]{12}$/.test(row.listing_id),
  linux: row=>/^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*){2,}$/.test(row.listing_id)
}

export function inspect(root) {
  const read = path => readFileSync(join(root,path),'utf8')
  const shop = 'docs/sales-offer.json'
  const catalog = existsSync(join(root,shop)) ? JSON.parse(read(shop)) : null
  const config = JSON.parse(read('scripts/storefront.json'))
  const source = read('EchoelStudio/Plugins/Shared/PluginUnlock.swift')
  if (!source.includes('static let productID = "'+appleSKU+'"')) throw Error('Apple identity mismatch')
  if (!/^\s*static let isOnSale = false\s*$/m.test(source)) throw Error('Review sandbox isolation before enabling IAP')
  if (new Set(Object.values(offers).map(p=>p.apple)).size!==5 ||
      new Set(Object.values(offers).map(p=>p.google)).size!==5) throw Error('SKU collision')
  if (catalog) {
    for(const k of ['echoelmusic','plugins','echoelai']) {
      const row = catalog.offers?.[k]
      if (row?.state!=='closed' && !reviewed(row)) throw Error('Incomplete offer '+k)
    }
  }
  const channels = {}
  for(const key of Object.keys(families)) {
    const row = key==='ios' ? config : catalog?.platforms?.[key]
    // Main uses the exact informational object when there is no offer.
    if (key==='ios' && row?.state==='informational' && Object.keys(row).length===1) channels[key]='closed'
    else if (key==='ios' && row?.state==='invitation') channels[key]='beta'
    else if (key!=='ios' && !catalog && !row) channels[key]='unconfigured'
    else if (row?.state==='closed') channels[key]='closed'
    else if (reviewed(row) && (key==='ios'||typeof row.listing_id==='string') && listing[key](row))
      channels[key]='listed'
    else throw Error('Unknown or invalid channel '+key)
  }
  return {shop:catalog?'staged':'not in checkout',channels,commerce:'sandbox only'}
}

// A window is a report on a reviewed manifest, not a way to publish. Every route is independent.
// Receipts/credentials are never part of the evidence file. Inputs are supplied by release owners.
export function windowReport(snapshot, plan, now) {
  const when=plan?.launchUTC
  const validTime=typeof when==='string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(when) &&
    Number.isFinite(Date.parse(when)) && new Date(when).toISOString()===when.replace('Z','.000Z')
  const result={}
  for (const [platform,conditions] of Object.entries(families)) {
    const item=plan?.platforms?.[platform]
    const missing=[]
    if (snapshot.channels[platform]!=='listed') missing.push('listing')
    if (!validTime || !Number.isSafeInteger(now) || now < Date.parse(when)) missing.push('window')
    if (!item || !commit(item.commit)) missing.push('commit')
    for (const step of ['ci','privacy','signed','installation','storeLive',...conditions]) {
      const evidence=item?.checks?.[step]
      if (!commit(item?.commit) || evidence?.commit!==item.commit ||
          evidence.outcome!=='success' || !commit(evidence.proof)) missing.push(step)
    }
    const checks=['purchase','restore','offline','refund','relink','upgrade','regionalTerms','support']
    const commercial=checks.filter(step=>{
      const check=item?.checks?.[step]
      return !commit(item?.commit) || check?.commit!==item.commit ||
        check.outcome!=='success' || !commit(check.proof)
    })
    result[platform]={missing, commercial, installationEvidenceComplete:!missing.length,
      salesEnabled:false}
  }
  return result
}

if (process.argv[1] && import.meta.url===pathToFileURL(resolve(process.argv[1])).href) {
  const snapshot=inspect(resolve(process.argv[2]||'.'))
  const plan=process.argv[3] ? JSON.parse(readFileSync(process.argv[3],'utf8')) : {}
  console.log(JSON.stringify({snapshot,report:windowReport(snapshot,plan,Date.now())},null,2))
}
