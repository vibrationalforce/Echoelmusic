import {createInterface} from 'node:readline'
const input = createInterface({input:process.stdin,crlfDelay:Infinity})[Symbol.asyncIterator]()
import {fixture,cleanup} from '../distribution/tests/support/guest-fixture.mjs'
import worker from '../distribution/worker.mjs'
const f = fixture(Buffer.from((await input.next()).value,'base64'))
for await (const line of input) {
    const item = JSON.parse(line)
    let r
    if (item.event==='paid') r=await f.send()
    else if (item.event==='refund') r=await f.send('charge.refunded',{payment_intent:f.session.payment_intent,refunded:true})
    else r=await worker.fetch(new Request(item.url,item.options),f.env)
    console.log(JSON.stringify({status:r.status,headers:Object.fromEntries(r.headers),body:Buffer.from(await r.arrayBuffer()).toString('base64')}))
}
cleanup()
