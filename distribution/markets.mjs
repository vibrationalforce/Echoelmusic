// Local inventory of missing evidence. Never used to authorize a purchase or an upload.
import {createHash} from 'node:crypto'
import {readFileSync, statSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// ISO 3166-1 alpha-2 identifies a territory, not commercial eligibility.
const territories=new Set(`AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW
BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI
FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN
IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME
MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF
PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV
SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE
YT ZA ZM ZW`.split(/\s+/))
const common=['seller','tax','consumerRights','accessibility','privacy','rights','price','support','fulfilmentTest']
const kinds={
  stereo:['composition','master','stereoQC'],
  atmos:['composition','master','stereoQC','admValidation','multitrackSource','sync','lfe','isrcAssignment'],
  samples:['recordingOrigin','reuseLicence'],
  software:['signing','installation','updates','hardware','offline','projectExport','restore'],
  plugin:['signing','installation','updates','hardware','offline','projectExport','restore','hostTest'],
  ebook:['textRights','artworkRights','bookPricing','depositReview'],
  image:['imageLicence','subjectConsentReview']
}
const channels={
  direct:['guestDelivery','verifiedPayment','refund','recovery'],
  'apple-iap':['storeTerms','listing','storeKit','refund','relink'],
  'google-play':['storeTerms','listing','playBilling','refund','relink'],
  'apple-music':['territorialMandate','distributorDelivery','royaltyStatement']
}
const platforms={
  'apple-iap':['ios','ipados','macos','tvos','visionos'],
  'google-play':['android'],
  direct:['macos','windows','linux','android','web']
}
const object=x=>x!==null && typeof x==='object' && !Array.isArray(x)
const exact=(x,fields)=>object(x) && Object.keys(x).length===fields.length && fields.every(k=>Object.hasOwn(x,k))
const digest=x=>typeof x==='string' && /^[a-f0-9]{64}$/.test(x) && !/^0+$/.test(x)
const tag=x=>typeof x==='string' && /^[a-z0-9][a-z0-9._-]{0,62}$/.test(x)
const isrc=x=>typeof x==='string' && /^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$/.test(x)
const admFields=['stereoISRC','atmosISRC','format','bits','hz','lkfs','dbtp']
function admProfile(a) {
  return isrc(a.stereoISRC) && isrc(a.atmosISRC) && a.stereoISRC!==a.atmosISRC &&
    a.format==='BWF-ADM-LPCM' && a.bits===24 && [48000,96000].includes(a.hz) &&
    Number.isFinite(a.lkfs) && a.lkfs<=-18 && Number.isFinite(a.dbtp) && a.dbtp<=-1
}

function review(row,index,seen) {
  const invalid={row:index+1,status:'invalid'}
  if (!object(row)) return invalid
  const {sku,kind,revision,territory,channel,checks}=row
  if (!tag(sku) || !digest(revision) || !territories.has(territory) ||
      !tag(kind) || !Object.hasOwn(kinds,kind) || !tag(channel) || !Object.hasOwn(channels,channel)) return invalid
  const fields=['sku','kind','revision','territory','channel']
  const app=['software','plugin'].includes(kind)
  if (app) {
    fields.push('platform','device','os')
    if (!platforms[channel]?.includes(row.platform) || !tag(row.device) ||
        typeof row.os!=='string' || !/^\d{1,4}(\.\d{1,4}){0,3}$/.test(row.os)) return invalid
  } else if (channel==='apple-music') {
    if (!['stereo','atmos'].includes(kind)) return invalid
  } else if (channel!=='direct' || kind==='atmos') return invalid
  if (kind==='atmos') {
    fields.push(...admFields)
    if (!admProfile(row)) return invalid
  }
  if (channel!=='apple-music') {
    fields.push('currency','minor')
    if (!Number.isSafeInteger(row.minor) || row.minor<=0 ||
        typeof row.currency!=='string' || !/^[A-Z]{3}$/.test(row.currency)) return invalid
  }
  const required=[...common,...kinds[kind],...channels[channel]]
  if (!exact(row,[...fields,'checks']) || !object(checks) ||
      Object.keys(checks).some(k=>!required.includes(k))) return invalid
  // Conflicting prices/revisions for one destination require a separate inventory.
  const key=JSON.stringify([sku,territory,channel,row.platform,row.device,row.os])
  if (seen.has(key)) return invalid
  seen.add(key)
  const scope=createHash('sha256').update(JSON.stringify(['markets-v1',...fields.map(k=>[k,row[k]])])).digest('hex')
  const missing=required.filter(k=>{
    const ref=checks[k]
    return !exact(ref,['scope','sha256']) || ref.scope!==scope || !digest(ref.sha256)
  })
  return {row:index+1,scope,missing,status:missing.length?'incomplete':'unverified'}
}

export function marketReport(manifest) {
  const invalid={salesEnabled:false,status:'invalid',rows:[]}
  if (!exact(manifest,['version','rows']) || manifest.version!==1 || !Array.isArray(manifest.rows) ||
      !manifest.rows.length || manifest.rows.length>10000) return invalid
  const seen=new Set()
  const rows=manifest.rows.map((r,i)=>review(r,i,seen))
  if (rows.some(row=>row.status==='invalid')) return invalid
  return {salesEnabled:false,status:rows.some(r=>r.missing.length)?'incomplete':'unverified',rows}
}

if (process.argv[1] && import.meta.url===pathToFileURL(resolve(process.argv[1])).href) {
  const file=process.argv[2]
  let report={salesEnabled:false,status:'no-manifest',rows:[]}
  if (file!==undefined) {
    try {
      const fileInfo=statSync(file)
      if (process.argv.length!==3 || !fileInfo.isFile() || fileInfo.size>8*1024*1024) throw Error()
      report=marketReport(JSON.parse(readFileSync(file,'utf8')))
    } catch { report=marketReport(null) }
  }
  console.log(JSON.stringify(report,null,2))
  if (report.status==='invalid') process.exitCode=2
  else if (report.status==='incomplete') process.exitCode=1
}
