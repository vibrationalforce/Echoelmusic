// Local rehearsal. Provider calls are intercepted by the test fixture.
// No deployment, network credentials, catalog writes or real Checkout Sessions.
import assert from 'node:assert/strict'
import {mkdirSync,readFileSync,writeFileSync} from 'node:fs'
import {join} from 'node:path'
import {cleanup,fixture,offer,sha,wav} from './tests/support/guest-fixture.mjs'
import {matchesStereoPrice} from './stripe.mjs'

const args=process.argv.slice(2)
if (args.length>2) throw Error('Usage: node distribution/rehearse-stereo.mjs [new-directory [expanded-price.json]]')
const [dir,file]=args
const f=fixture()
try {
  const snapshot=file ? JSON.parse(readFileSync(file,'utf8')) : f.price
  const p={...offer,product:snapshot?.product?.id,price:snapshot?.id}
  assert.ok(matchesStereoPrice(snapshot,p),'Expected one active EUR 1.80 sandbox Price with expanded test Product')
  // Only copy allowlisted fields. An input file is a snapshot, never proof of payment.
  f.env.GUEST_OFFER=JSON.stringify(p)
  f.price.id=p.price
  f.price.product.id=p.product
  const item=f.session.line_items.data[0].price
  item.id=p.price
  item.product=p.product
  assert.equal((await f.start()).status,200)
  assert.equal(f.creates[0].body.get('line_items[0][price]'),p.price)
  assert.equal((await f.guest('file')).status,403)
  f.session.payment_status='unpaid'
  assert.equal((await f.send()).status,200)
  assert.equal((await f.status()).status,'pending')
  assert.equal((await f.guest('file')).status,403)
  f.session.payment_status='paid'
  for(const reply of await Promise.all([f.send('checkout.session.async_payment_succeeded'),f.send()]))
    assert.equal(reply.status,200)
  const order=await f.status()
  assert.equal(order.status,'paid')
  assert.equal(f.d.prepare('SELECT count(*) AS n FROM sandbox_downloads').get().n,1)
  const download=await f.guest('file')
  assert.equal(download.status,200)
  const data=Buffer.from(await download.arrayBuffer())
  assert.deepEqual(data,wav)
  assert.equal(sha(data),p.sha256)
  assert.equal((await f.send('charge.refunded',{payment_intent:f.session.payment_intent,refunded:true})).status,200)
  assert.equal((await f.send()).status,200)
  assert.equal((await f.status()).status,'revoked')
  assert.equal((await f.guest('file')).status,403)
  const result={mode:'offline',catalog:file?'supplied snapshot':'synthetic',charged:false,
    amount:p.amount,currency:p.currency,bytes:data.length,sha256:p.sha256,version:order.offer.version,
    states:['pending','paid','revoked'],duplicateOrders:0,delivery:'byte-identical',accessAfterRefund:false}
  if (dir) {
    mkdirSync(dir,{mode:0o700})
    const write=(name,body)=>writeFileSync(join(dir,name),body,{mode:0o600,flag:'wx'})
    write(p.filename,data)
    write('GUEST_OFFER.json',JSON.stringify(p,null,2)+'\n')
    write('result.json',JSON.stringify(result,null,2)+'\n')
  }
  console.log(JSON.stringify(result,null,2))
} finally {
  cleanup()
}
