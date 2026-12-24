'use strict'

// This isolated test page has no access to the studio, projects or native licences.
const copy = {
  pilot: ['Simulation only · German terms', 'Nur Simulation · Testbedingungen'],
  market: ['Test billing country','Test-Rechnungsland'],
  choose: ['Select','Bitte wählen'],
  other: ['Other · unavailable','Anderes · nicht verfügbar'],
  receipt: ['Save test record','Testprotokoll sichern'],
  format: ['STEREO · GERMANY','STEREO · DEUTSCHLAND'],
  guest: ['Try a guest download','Gastdownload ausprobieren'],
  notice: ['Test mode only. No charge or purchase. Use only Stripe test data for Germany. No Echoelmusic account needed.',
    'Nur Testbetrieb. Kein Kauf und keine Abbuchung. Nur Stripe-Testdaten für Deutschland verwenden. Du brauchst kein Echoelmusic-Konto.'],
  start: ['Create a guest key','Gastschlüssel erstellen'],
  check: ['Check status','Status prüfen'],
  pay: ['Test with Stripe','Mit Stripe testen'],
  resume: ['Return to Stripe test','Zum Stripe-Test zurück'],
  file: ['Download WAV','WAV herunterladen'],
  key: ['Keep your access','Zugang behalten'],
  safe: ['This tab holds your key. Save it privately before leaving. Anyone with the file can access your download. Never share it.',
    'Dieser Tab hält deinen Schlüssel. Sichere ihn vor dem Verlassen privat. Wer die Datei hat, kann auf deinen Download zugreifen. Gib sie nicht weiter.'],
  save: ['Save key file','Schlüsseldatei sichern'],
  load: ['Open key file','Schlüsseldatei öffnen'],
  forget: ['Clear this tab','Tab-Schlüssel löschen'],
  confirm: ['Clear the key? You need your saved file to return as a guest.',
    'Schlüssel löschen? Für den Gastzugang brauchst du dann die gesicherte Datei.'],
  optional: ['Optional. Connect this download to the account currently signed in.',
    'Optional kannst du den Download mit dem aktuell angemeldeten Konto verbinden.'],
  connected: ['Already connected. You can disconnect from the linked account’s downloads.',
    'Bereits verbunden. Trennen kannst du den Download im zugehörigen Konto.'],
  link: ['Connect account','Konto verbinden'],
  unlink: ['Disconnect account','Konto trennen'],
  library: ['Show connected downloads','Verbundene Downloads zeigen'],
  hide: ['Hide downloads','Downloads ausblenden'],
  empty: ['No connected downloads.','Keine verbundenen Downloads.'],
  remove: ['Disconnect? You will need the original guest key to regain access.',
    'Verbindung trennen? Für den weiteren Zugriff brauchst du den ursprünglichen Gastschlüssel.'],
  identityError: ['Account access failed. Check your sign-in and retry.',
    'Kontozugriff fehlgeschlagen. Prüfe deine Anmeldung und versuche es erneut.'],
  working: ['Checking…','Prüfung läuft …'],
  failed: ['Could not confirm. Check status and retry with the same key.',
    'Keine Bestätigung. Status prüfen und mit demselben Schlüssel erneut versuchen.'],
  offline: ['The test service is unavailable. Try reloading this page.',
    'Testdienst nicht verfügbar. Bitte lade die Seite erneut.'],
  storage: ['Allow secure tab storage to continue.','Für diesen Test wird ein sicherer Tab-Speicher benötigt.'],
  invalid: ['Invalid key file.','Ungültige Schlüsseldatei.'],
  saved: ['Check that you have the key file before continuing.', 'Prüfe vor dem Fortfahren, ob du die Schlüsseldatei hast.'],
  ready: ['Save your key before continuing to Stripe.','Sichere deinen Schlüssel vor dem Wechsel zu Stripe.'],
  missing: ['No order found. Check again or clear this tab and create a fresh key.',
    'Keine Bestellung gefunden. Erneut prüfen oder Tab-Schlüssel löschen und einen neuen erstellen.'],
  pending: ['Confirmation is pending. Check again later.','Bestätigung steht aus. Prüfe den Status später erneut.'],
  review: ['Test payment received. Billing country could not be confirmed as Germany. No download. Do not retry payment.',
    'Testzahlung erhalten. Deutschland als Rechnungsland konnte nicht bestätigt werden. Download gesperrt. Bitte nicht erneut bezahlen.'],
  revoked: ['Access has been withdrawn.','Zugang wurde widerrufen.'],
  disputed: ['Payment under review.','Zahlung wird geprüft.'],
  expired: ['This test has expired.','Dieser Test ist abgelaufen.'],
  paid: ['Test payment confirmed. Your file is ready.','Testzahlung bestätigt. Deine Datei ist bereit.'],
  mismatch: ['File could not be verified. No download.','Dateiprüfung fehlgeschlagen. Download gestoppt.'],
  '': ['','']
}
const el = id => document.getElementById(id)
const storage = 'echoel.guest.test.v1'
const keyPattern = /^[a-f0-9]{64}$/
const hex = data => Array.from(new Uint8Array(data), b => b.toString(16).padStart(2,'0')).join('')
let de = navigator.language.startsWith('de')
const t = name => copy[name][Number(de)]
let generated = false, backedUp = false
let library, key, offer, linked, busy = false, phase = '', notice = ''

// An imported file may be known to someone else. It only retrieves an existing purchase.
const boxes=['licence','immediate','loss']
let displayedVersion, acceptedAt
function resetTerms() {
  el('country').value=''
  for(const name of boxes) el(name).checked=false
  displayedVersion=offer?.version
}
function confirmed() {
  return el('country').value==='DE' && boxes.every(name=>el(name).checked)
}
function mayPay() {
  return offer?.terms && generated && backedUp && ['ready','missing','pending'].includes(phase)
}
function paint() {
  document.documentElement.lang = de ? 'de' : 'en'
  el('lang').textContent = de ? 'English' : 'Deutsch'
  el('lang').lang = de ? 'en' : 'de'
  for (const x of document.querySelectorAll('[data-t]')) x.textContent = t(x.dataset.t)
  if (offer) {
    const locale = de ? 'de-DE' : 'en-GB'
    el('title').textContent = offer.title
    el('size').textContent = 'WAV · '+offer.bytes.toLocaleString(locale)+' bytes'
    el('price').textContent = (offer.amount/100).toLocaleString(locale,{style:'currency',currency:'EUR'})
  }
  el('status').textContent = t(busy ? 'working' : notice || (phase==='ready' && backedUp ? 'saved' : phase))
  el('status').toggleAttribute('data-paid',!busy && !notice && phase==='paid')
  el('start').hidden = !!key || !offer
  el('load').hidden = !!key
  for (const id of ['save','check','forget']) el(id).hidden = !key
  el('pay').textContent = t(phase==='pending' ? 'resume' : 'pay')
  if (displayedVersion!==offer?.version) resetTerms()
  el('terms').hidden=el('pay').hidden=!mayPay()
  if (offer?.terms) {
    for(const name of boxes) el(name+'Text').textContent=offer.terms[name]
  }
  el('receipt').hidden=phase!=='paid' || !offer?.accepted
  el('file').hidden = phase!=='paid'
  const signedIn = typeof window.echoelIdentity?.token==='function'
  el('account').hidden = phase!=='paid' || !signedIn
  el('collection').hidden = !signedIn
  el('hide').hidden = !library
  if (signedIn) renderLibrary()
  el('account').querySelector('p').textContent = t(linked ? 'connected' : 'optional')
  el('link').hidden = !!linked
  el('link').textContent = t('link')
  for (const b of document.querySelectorAll('button,fieldset')) b.disabled = busy
  el('pay').disabled=busy || !confirmed()
}

function action(fn) {
  return async () => {
    if (busy) return
    busy = true
    notice = ''
    paint()
    let next
    try { next = await fn() }
    catch { notice = key || offer ? 'failed' : 'offline' }
    finally { busy = false; paint() }
    // Key creation and backup reveal controls above or below the current section.
    if (next && !el(next).hidden && !el(next).disabled) el(next).focus()
  }
}

function validate(data) {
  if (!data || data.sandbox!==true || data.currency!=='eur' || data.country!=='DE' ||
      data.amount!==180 ||
      !Number.isSafeInteger(data.bytes) || data.bytes<44 || data.bytes>64*1024*1024 ||
      typeof data.title!=='string' || typeof data.filename!=='string' ||
      !/^[^/\\\x00-\x1f]+\.wav$/i.test(data.filename) ||
      !keyPattern.test(data.version) || !keyPattern.test(data.sha256) ||
      !['revision',...boxes].every(k=>typeof data.terms?.[k]==='string' && data.terms[k].trim())) throw Error()
  return data
}

async function post(route, body={}, authorization) {
  const headers = {'Content-Type':'application/json'}
  if (authorization) headers.Authorization = authorization
  // A no-referrer document can produce Origin: null on POST in WebKit and Firefox.
  // Limit this exception to same-origin API requests. External navigation stays private.
  const r = await fetch('/v1/guest/'+route, {
    method:'POST', mode:'same-origin', referrerPolicy:'same-origin', redirect:'error', credentials:'omit', cache:'no-store',
    headers, body:JSON.stringify(body), signal:AbortSignal.timeout(60000)
  })
  if (!r.ok && !(route==='status' && r.status===404)) throw Error()
  return r
}

async function current() {
  offer = validate(await (await post('offer')).json())
}

async function check() {
  phase = ''
  const r = await post('status',{},'Guest '+key)
  if (r.status===404) {
    await current()
    phase = 'missing'
    return
  }
  const s = await r.json()
  if (!['pending','paid','revoked','disputed','expired','review'].includes(s.status)) throw Error()
  if (s.offer) offer = validate(s.offer)
  if (['pending','paid'].includes(s.status) && !s.offer) throw Error()
  linked = s.linked===true
  acceptedAt=s.created
  phase = s.status
}

function remember(value, fresh=false) {
  // Consent belongs to one guest, even when the next guest selects the same offer.
  resetTerms()
  sessionStorage.removeItem(storage+'.local')
  generated = fresh
  backedUp = false
  sessionStorage.setItem(storage,value)
  key = value
}
function download(name,blob) {
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = name
  a.click()
  setTimeout(()=>URL.revokeObjectURL(a.href),60000)
}

el('lang').onclick = () => {
  de = !de
  try { sessionStorage.setItem(storage+'.language',de ? 'de' : 'en') } catch {}
  paint()
}
el('start').onclick = action(()=>{
  remember(hex(crypto.getRandomValues(new Uint8Array(32))), true)
  phase = 'ready'
  return 'save'
})
el('save').onclick = action(()=>{
  download('echoel-guest-key.txt',new Blob([key+'\n'],{type:'text/plain'}))
  if (generated) {
    sessionStorage.setItem(storage+'.local','saved')
    const first = !backedUp
    backedUp = true
    if (first && mayPay()) return 'country'
  }
})
el('load').onclick = () => el('input').click()
el('input').onchange = action(async()=>{
  const file = el('input').files[0]
  el('input').value = ''
  if (key || !file) return
  const value = file.size<=80 ? (await file.text()).trim() : ''
  if (!keyPattern.test(value)) { notice = 'invalid'; return }
  remember(value)
  await check()
})
el('forget').onclick = action(async()=>{
  if (!confirm(t('confirm'))) return
  sessionStorage.removeItem(storage)
  sessionStorage.removeItem(storage+'.language')
  sessionStorage.removeItem(storage+'.local')
  generated = backedUp = false
  key = offer = linked = library = undefined
  acceptedAt = undefined
  resetTerms()
  phase = ''
  for (const id of ['title','size','price']) el(id).textContent = id==='title' ? 'Echoelmusic' : ''
  await current()
  return 'start'
})
el('check').onclick = action(check)
el('terms').onchange=event=>{
  if (event.target===el('country')) {
    for (const name of boxes) el(name).checked=false
  }
  paint()
}
el('receipt').onclick=action(()=>{
  if (phase!=='paid' || !offer?.accepted) return
  const proof={simulation:true,notice:'Testprotokoll ohne Vertragswirkung',offer,
    acceptedAt:new Date(acceptedAt*1000).toISOString()}
  download('Echoel-Test.json',new Blob([JSON.stringify(proof,null,2)],{type:'application/json'}))
})
el('pay').onclick = action(async()=>{
  if (!mayPay() || !confirmed()) return
  const r = await post('checkout',{version:offer.version,country:el('country').value,
    licence:offer.terms.revision,immediate:el('immediate').checked,loss:el('loss').checked},'Guest '+key)
  const url = new URL((await r.json()).url)
  if (url.origin!=='https://checkout.stripe.com' || url.username || url.password) throw Error()
  phase = 'pending'
  location.assign(url.href)
})
async function checkedDownload(offer,body,auth) {
  const data = await (await post('file',body,auth)).arrayBuffer()
  if (data.byteLength!==offer.bytes || hex(await crypto.subtle.digest('SHA-256',data))!==offer.sha256) {
    notice = 'mismatch'
    return
  }
  download(offer.filename,new Blob([data],{type:'audio/wav'}))
}
el('file').onclick = action(async()=>{
  await check()
  if (phase==='paid') await checkedDownload(offer,{},'Guest '+key)
})

// This optional host integration never retains the account token.
function accountAction(fn) {
  return action(async()=>{
    try {
      const token = await window.echoelIdentity.token()
      if (typeof token!=='string' || !/^\S{16,4096}$/.test(token)) throw Error()
      await fn('Bearer '+token)
    } catch { library = undefined; notice = 'identityError' }
  })
}
el('link').onclick = accountAction(async auth=>{
  if (linked) return
  await post('link',{key},auth)
  library = undefined
  await check()
})
el('library').onclick = accountAction(async auth=>{
  const data = await (await post('library',{},auth)).json()
  library = data.downloads.map(row=>{
    if (!['paid','disputed','revoked'].includes(row.status)) throw Error()
    return {...row, offer:validate(row.offer)}
  })
})
el('hide').onclick = ()=>{ library = undefined; paint() }
function renderLibrary() {
  const list = el('list')
  list.replaceChildren()
  if (!library) return
  if (!library.length) list.textContent = t('empty')
  for (const {offer:item,order,status} of library) {
    const title = document.createElement('p')
    title.textContent = item.title+' · '+t(status)
    const buttons = document.createElement('div')
    buttons.className = 'buttons'
    function add(label,fn) {
      const button = document.createElement('button')
      button.textContent = t(label)
      button.setAttribute('aria-label', t(label)+' · '+item.title)
      button.onclick = accountAction(fn)
      buttons.append(button)
    }
    if (status==='paid') add('file',auth=>checkedDownload(item,{order},auth))
    add('unlink',async auth=>{
      if (!confirm(t('remove'))) return
      await post('unlink',{order},auth)
      library = library.filter(x=>x.order!==order)
      if (key) await check()
    })
    list.append(title,buttons)
  }
}

// Browser history can restore a stale page after leaving Stripe.
const init = action(async()=>{
  library = undefined
  resetTerms()
  try {
    if (!window.isSecureContext || !crypto.subtle) throw Error()
    const saved = sessionStorage.getItem(storage)
    const lang = sessionStorage.getItem(storage+'.language')
    if (lang) de = lang==='de'
    key = keyPattern.test(saved) ? saved : undefined
    generated = backedUp = !!key && sessionStorage.getItem(storage+'.local')==='saved'
  } catch { notice = 'storage'; return }
  if (key) await check()
  else await current()
})
window.addEventListener('pageshow',event=>{ if (event.persisted) init() })
init()
