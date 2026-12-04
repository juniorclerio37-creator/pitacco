import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {verifyUberDirectTestWebhook} from '../supabase/functions/_shared/integration-uber-direct-webhook.mjs';
const now=1716535425000,signingKey='synthetic-fixture-webhook-key';
const config={signingKey,customerId:'cus_fixture',environment:'sandbox',environmentVerified:true,now};
const event={id:'evt_fixture',kind:'event.delivery_status',delivery_id:'del_fixture',customer_id:'cus_fixture',created:new Date(now).toISOString(),live_mode:false,status:'pickup',batch_id:'bat_fixture',data:{id:'del_fixture',status:'pickup',live_mode:false,batch_id:'bat_fixture',courier:{name:'Synthetic driver',phone_number:'private-fixture'}}};
const raw=e=>new TextEncoder().encode(JSON.stringify(e));
const sign=b=>createHmac('sha256',signingKey).update(b).digest('hex');
const verify=(e,overrides={})=>{const b=raw(e);return verifyUberDirectTestWebhook(b,{...config,signature:sign(b),...overrides})};
test('valid Uber Direct test event yields only reconciliation metadata',async()=>{
 const r=await verify(event);assert.equal(r.eventId,'evt_fixture');assert.equal(r.providerOrderId,'del_fixture');assert.equal(r.batchId,'bat_fixture');assert.equal(r.requiresReconciliation,true);assert.ok(!JSON.stringify(r).includes('private-fixture'));
});
test('reject changed body, wrong account and live event even with valid HMAC',async()=>{
 const b=raw(event);await assert.rejects(verifyUberDirectTestWebhook(raw({...event,status:'pending'}),{...config,signature:sign(b)}),/invalid_signature/);
 await assert.rejects(verify({...event,customer_id:'cus_other'}),/invalid_event/);
 await assert.rejects(verify({...event,live_mode:true}),/invalid_event/);
 await assert.rejects(verify(event,{environment:'production'}),/invalid_webhook_context/);
 await assert.rejects(verify({...event,data:{...event.data,id:'del_other'}}),/invalid_event/);
});
test('late events fail closed and reassignment batch reference is not an authorization',async()=>{
 await assert.rejects(verify({...event,created:new Date(now-86400001).toISOString()}),/invalid_event/);
 const r=await verify({...event,batch_id:'bat_replaced',data:{...event.data,batch_id:'bat_replaced'}});assert.equal(r.batchId,'bat_replaced');assert.equal(r.allowNewDispatch,undefined);
});
