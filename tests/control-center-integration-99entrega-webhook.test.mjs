import {test} from 'node:test';
import assert from 'node:assert/strict';
import {create99EntregaWebhookReceiver,receiverRoute,select99StoreReceiver} from '../supabase/functions/integration-99entrega-webhook/handler.mjs';
import {verify99EntregaWebhook,parse99EntregaWebhook} from '../supabase/functions/_shared/integration-99entrega-webhook.mjs';
const encoder=new TextEncoder(),secret='fixture-webhook-secret',now=1730114201000;
const payload={event:'DriverAccepted',event_id:'fixture-event-1',timestamp:1730114201,message:JSON.stringify({order_id:'80001234567890',external_order_id:'fixture-order'})};
async function signed(data){
 const raw=encoder.encode(JSON.stringify(data)),key=await crypto.subtle.importKey('raw',encoder.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const bytes=new Uint8Array(await crypto.subtle.sign('HMAC',key,raw));
 return {raw,base64:btoa(String.fromCharCode(...bytes)),hex:Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('')};
}
test('raw-body signatures accept only the configured encoding and unchanged body',async()=>{
 const s=await signed(payload);
 assert.equal(await verify99EntregaWebhook(s.raw,s.base64,secret,'base64'),true);
 assert.equal(await verify99EntregaWebhook(s.raw,s.hex,secret,'hex'),true);
 assert.equal(await verify99EntregaWebhook(s.raw,s.hex,secret,'base64'),false);
 assert.equal(await verify99EntregaWebhook(s.raw,s.base64,secret,undefined),false);
 assert.equal(await verify99EntregaWebhook(s.raw,s.base64,'wrong','base64'),false);
 assert.equal(await verify99EntregaWebhook(encoder.encode(JSON.stringify(payload,null,2)),s.base64,secret,'base64'),false);
 const result=await parse99EntregaWebhook(s.raw,s.base64,secret,'base64',{now});
 assert.deepEqual(result,{event:'DriverAccepted',eventId:'fixture-event-1',timestamp:1730114201,orderId:'80001234567890',newOrderId:null,externalOrderId:'fixture-order'});
});
test('stale, invalid and unknown signed events cannot be processed',async()=>{
 for(const p of [{...payload,event:'Unknown'},{...payload,timestamp:1730114201-86401},{...payload,message:'not json'},{...payload,message:JSON.stringify({order_id:123})}]){
  const s=await signed(p);await assert.rejects(parse99EntregaWebhook(s.raw,s.base64,secret,'base64',{now}));
 }
});
test('driver cancellation preserves original and replacement provider order identities',async()=>{
 const s=await signed({...payload,event:'DriverCanceled',message:JSON.stringify({old_order_id:'old-1',new_order_id:'new-2',external_order_id:'local-3'})});
 const result=await parse99EntregaWebhook(s.raw,s.base64,secret,'base64',{now});assert.equal(result.orderId,'old-1');assert.equal(result.newOrderId,'new-2');
});

test('individual receiver route binds exact store account and signature',async()=>{
 const a='f7200000-0000-0000-0000-000000000001',b='f7200000-0000-0000-0000-000000000002',store='f7300000-0000-0000-0000-000000000001';
 const entry={id:a,storeId:store,revision:1,secret,encoding:'base64'};
 assert.deepEqual(receiverRoute('/functions/v1/integration-99entrega-webhook/'+a),{id:a});
 assert.equal(receiverRoute('/integration-99entrega-webhook/'+a+'/extra'),null);
 assert.equal(select99StoreReceiver(a,[entry,{...entry,id:b}],'global'),null);
 assert.equal(select99StoreReceiver(a,[entry],secret),null);
 let calls=0;
 const handle=create99EntregaWebhookReceiver({now:()=>now,loadAccount:async id=>select99StoreReceiver(id,[entry],'global'),record:async(p,c)=>{assert.equal(p.p_account,a);assert.equal(c.storeId,store);calls++;return {recorded:true,duplicate:false,state:'pending_reconciliation'}}});
 const sig=await signed(payload);
 const req=id=>new Request('https://example.invalid/functions/v1/integration-99entrega-webhook/'+id,{method:'POST',headers:{'content-type':'application/json','x-webhook-signature':sig.base64},body:sig.raw});
 assert.equal((await handle(req(b))).status,503);
 assert.equal((await handle(req(a))).status,200);
 assert.equal(calls,1);
});
