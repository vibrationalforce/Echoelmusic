import test from 'node:test'
import assert from 'node:assert/strict'
import {inspect,windowReport} from '../release.mjs'
import {fileURLToPath} from 'node:url'
const now = Date.parse('2026-01-01T10:00:00Z')
const commit = 'a'.repeat(40)
const steps = ['ci','privacy','signed','installation','storeLive','apple','iphone','ipad','auv3',
  'purchase','restore','offline','refund','relink','upgrade','regionalTerms','support']
const checks = Object.fromEntries(steps.map(k=>[k,{commit,proof:'b'.repeat(40),outcome:'success'}]))
const plan = {launchUTC:'2026-01-01T10:00:00Z',platforms:{ios:{commit,checks}}}
const listed = {channels:{ios:'listed'}}
test('same UTC window, independent native releases, no sale switch',()=>{
  const results=windowReport(listed,plan,now)
  assert.equal(results.ios.installationEvidenceComplete,true)
  assert.deepEqual(results.ios.commercial,[])
  assert.equal(results.android.installationEvidenceComplete,false)
  assert.ok(Object.values(results).every(r=>!r.salesEnabled))
  assert.equal(windowReport(listed,plan,now-1).ios.installationEvidenceComplete,false)
  assert.equal(windowReport(listed,{...plan,launchUTC:'2026-02-31T10:00:00Z'},now+1e10).ios.installationEvidenceComplete,false)
})
test('unrelated commits, skipped runs, stale entries and beta invitations cannot open a route',()=>{
  const stale=structuredClone(plan)
  stale.platforms.ios.checks.iphone.commit='c'.repeat(40)
  stale.platforms.ios.checks.ci.outcome='skipped'
  stale.platforms.ios.checks.upgrade.proof=null
  const row=windowReport(listed,stale,now).ios
  assert.deepEqual(row.missing,['ci','iphone'])
  assert.deepEqual(row.commercial,['upgrade'])
  assert.deepEqual(windowReport({channels:{ios:'beta'}},plan,now).ios.missing,['listing'])
})
test('real Apple purchase identifier and current checkout safe defaults',()=>{
  const result=inspect(fileURLToPath(new URL('../../',import.meta.url)))
  assert.equal(result.commerce,'sandbox only')
  assert.equal(result.channels.ios,'beta')
})
