import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {verifyLalamoveTestWebhook,registerLalamoveTestWebhook,LALAMOVE_SANDBOX_PATH} from '../supabase/functions/_shared/integration-lalamove-webhook.mjs';
const now=1775027622000,apiKey='pk_test_fixture',apiSecret='sk_test_fixture';
const config={apiKey,apiSecret,environment:'sandbox',environmentVerified:true,now};
const data={order:{orderId:'12345678901234567890',market:'BR_RIO',status:'ON_GOING'},driver:{name:'Synthetic driver',phone:'private-fixture'},updatedAt:new Date(now).toISOString()};
const sign=(d,t=now/1000,path=LALAMOVE_SANDBOX_PATH)=>createHmac('sha256',apiSecret).update(t+'\r\nPOST\r\n'+path+'\r\n\r\n'+JSON.stringify(d)).digest('hex');
const event={apiKey,eventVersion:'v3',eventId:'synthetic-event',eventType:'DRIVER_ASSIGNED',timestamp:now/1000,data,signature:sign(data)};
const verify=(e,override={})=>verifyLalamoveTestWebhook(new TextEncoder().encode(JSON.stringify(e)),{...config,...override});
test('Lalamove validates signed data and preserves long numeric string order IDs',async()=>{
 const r=await verify(event);assert.equal(r.providerOrderId,data.order.orderId);assert.equal(r.providerStatus,'ON_GOING');assert.equal(r.requiresReconciliation,true);assert.ok(!JSON.stringify(r).includes('private-fixture'));
 const changed=await verify({...event,eventId:'untrusted-different-id',eventType:'ORDER_REPLACED'});assert.deepEqual(changed,r);
 const retry=await verify({...event,timestamp:event.timestamp+1,signature:sign(data,event.timestamp+1)});assert.equal(retry.dedupeKey,r.dedupeKey);
});
test('Wrong key, path, timestamp, body, and environment fail closed',async()=>{
 await assert.rejects(verify({...event,apiKey:'pk_test_other'}),/invalid_event/);
 await assert.rejects(verify({...event,signature:sign(data,event.timestamp,'/wrong')}),/invalid_signature/);
 await assert.rejects(verify({...event,data:{...data,order:{...data.order,status:'COMPLETED'}}}),/invalid_signature/);
 await assert.rejects(verify({...event,timestamp:event.timestamp-86401,signature:sign(data,event.timestamp-86401)}),/invalid_event/);
 await assert.rejects(verify(event,{environment:'production'}),/invalid_context/);
});
test('Replacement is only a signed reconciliation hint, never a new dispatch authorization',async()=>{
 const d={order:{orderId:'12345678901234567891'},prevOrderId:data.order.orderId,updatedAt:data.updatedAt};
 const r=await verify({...event,data:d,signature:sign(d)});
 assert.equal(r.previousOrderId,data.order.orderId);assert.equal(r.providerStatus,null);assert.equal(r.allowNewDispatch,undefined);
});
test('Registration requires owner authorization, verified account and matching ready receiver',async()=>{
 const c={apiKey,apiSecret,environment:'sandbox',environmentVerified:true,accountVerified:true,ownerAuthorized:true,receiverReady:true,receiverUrl:'https://pitacco.com.br'+LALAMOVE_SANDBOX_PATH,credentialRevision:1,receiverCredentialRevision:1};
 let calls=0;const opts={now:()=>now,fetcher:async(url,o)=>{calls++;assert.equal(url,'https://rest.sandbox.lalamove.com/v3/webhook');assert.equal(o.method,'PATCH');assert.equal(JSON.parse(o.body).data.url,c.receiverUrl);assert.equal(o.headers.Authorization,'hmac '+apiKey+':'+now+':'+createHmac('sha256',apiSecret).update(now+'\r\nPATCH\r\n/v3/webhook\r\n\r\n'+o.body).digest('hex'));return Response.json({data:{url:c.receiverUrl}})}};
 for(const bad of [{receiverReady:false},{ownerAuthorized:false},{accountVerified:false},{receiverCredentialRevision:2},{receiverUrl:'https://other.invalid'},{environment:'production'}])await assert.rejects(registerLalamoveTestWebhook({...c,...bad},opts),/unverified_context/);
 assert.equal(calls,0);
 const r=await registerLalamoveTestWebhook(c,opts);assert.equal(r.registered,true);assert.equal(r.eventsVerified,false);assert.equal(r.homologated,false);assert.equal(calls,1);
});
