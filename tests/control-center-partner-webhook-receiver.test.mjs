import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {createPartnerWebhookReceiver} from '../supabase/functions/integration-partner-webhook/handler.mjs';
import {LALAMOVE_SANDBOX_PATH} from '../supabase/functions/_shared/integration-lalamove-webhook.mjs';
const now=1775027622000,id='fd200000-0000-0000-0000-000000000001',apiKey='pk_test_fixture',apiSecret='sk_test_fixture';
const base={id,provider:'lalamove',environment:'sandbox',environmentVerified:true,enabled:true,credentialRevision:1,apiKey,apiSecret};
const data={order:{orderId:'12345678901234567890',market:'BR_RIO',status:'ON_GOING'},updatedAt:new Date(now).toISOString()};
const signature=createHmac('sha256',apiSecret).update(now/1000+'\r\nPOST\r\n'+LALAMOVE_SANDBOX_PATH+'\r\n\r\n'+JSON.stringify(data)).digest('hex');
const event={apiKey,eventVersion:'v3',timestamp:now/1000,signature,data};
const request=(body=JSON.stringify(event),headers={'content-type':'application/json'})=>new Request('https://fixture.invalid/'+base.provider,{method:'POST',headers,body});
test('only durable verified receipt is acknowledged; duplicate receipt is safe',async()=>{
 let calls=0;
 const handler=createPartnerWebhookReceiver({provider:'lalamove',loadAccount:async()=>base,now:()=>now,record:async p=>{calls++;assert.equal(p.p_account,id);assert.equal(p.p_revision,1);assert.equal(p.p_order,data.order.orderId);assert.match(p.p_event_key,/^[0-9a-f]{64}$/);return {recorded:true,duplicate:calls>1,state:'pending_reconciliation'}}});
 assert.equal((await handler(request())).status,200);assert.equal((await handler(request())).status,200);assert.equal(calls,2);
 assert.equal((await handler(request(JSON.stringify({...event,signature:'a'.repeat(64)})))).status,401);assert.equal(calls,2);
 const fail=createPartnerWebhookReceiver({provider:'lalamove',loadAccount:async()=>base,now:()=>now,record:async()=>{throw Error('database unavailable')}});
 assert.equal((await fail(request())).status,503);
});
test('registration probe cannot persist an event or acknowledge unconfigured receiver',async()=>{
 let calls=0;
 const build=account=>createPartnerWebhookReceiver({provider:'lalamove',loadAccount:async()=>account,now:()=>now,record:async()=>{calls++;}});
 assert.equal((await build(null)(request('',{}))).status,503);
 assert.equal((await build(base)(request('',{}))).status,415);
 assert.equal((await build({...base,handshakeUntil:now+60000})(request('',{}))).status,200);assert.equal(calls,0);
});
