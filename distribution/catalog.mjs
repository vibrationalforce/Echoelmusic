// Only proposed mappings. Only the Apple instrument identifier is present in the app today.
// Localized prices belong to each provider.
export const appleSKU = 'com.echoelmusic.app.pro'
export const bundle = 'com.echoelmusic.app'
export const offers = Object.freeze({
  instruments: {apple:appleSKU, google:'instruments_v1'},
  resonance: {apple:bundle+'.resonance', google:'resonance_v1'},
  complete: {apple:bundle+'.complete', google:'complete_v1'},
  addResonance: {apple:bundle+'.addresonance', google:'add_resonance_v1'},
  addInstruments: {apple:bundle+'.addinstruments', google:'add_instruments_v1'}
})
export const isOffer = id => typeof id === 'string' && Object.hasOwn(offers,id)

// Upgrades confer rights only with their underlying purchase. Receipt order is immaterial.
export function rights(ids) {
  const has = new Set(ids)
  const both = has.has('complete') || (has.has('resonance') && has.has('addInstruments')) ||
    (has.has('instruments') && has.has('addResonance'))
  return ['instruments','resonance'].filter(id => both || has.has(id))
}

export function storefront(owned) {
  if (owned.length === 2) return []
  if (owned.includes('instruments')) return ['addResonance']
  if (owned.includes('resonance')) return ['addInstruments']
  return ['instruments','resonance','complete']
}
