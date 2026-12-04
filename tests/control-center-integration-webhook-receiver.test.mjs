import {test} from 'node:test';
import assert from 'node:assert/strict';
import {create99EntregaWebhookReceiver} from '../supabase/functions/integration-99entrega-webhook/handler.mjs';
const encoder=new TextEncoder(),secret='fixture-secret',now=1730114201000;
const account={id:'f7200000-0000-0000-0000-000000000001',environment:'sandbox',enabled:true,secret,encoding:'base64'};
const event={event:'DriverAccepted',event_id:'event-1',timestamp:1730114201,message:JSON.stringify({order_id:'order-1',external_order_id:'external-1'})};
async function request(payload=event,{signature,query='',method='POST',type='application/json'}={}){
 const raw=encoder.encode(JSON.stringify(payload)),key=await crypto.subtle.importKey('raw',encoder.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const signed=btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.sign('HMAC',key,raw))));
 return new Request('https://example.invalid/functions/v1/integration-99entrega-webhook'+query,{method,headers:{'content-type':type,'x-webhook-signature':signature??signed},...(method==='POST'?{body:raw}:{})});
}
test('receiver acknowledges only durable authenticated receipt and delegates deduplication',async()=>{
 let records=0;
 const handler=create99EntregaWebhookReceiver({loadAccount:async()=>account,now:()=>now,record:async data=>{
  records++;assert.deepEqual(data,{p_account:account.id,p_event_id:'event-1',p_event_type:'DriverAccepted',p_timestamp:1730114201,p_order:'order-1',p_replacement:null,p_external:'external-1'});
  return {recorded:true,duplicate:records>1,state:'pending_reconciliation'};
 }});
 for(let i=0;i<2;i++){const r=await handler(await request());assert.equal(r.status,200);assert.deepEqual(await r.json(),{received:true})}
 assert.equal(records,2);
});
test('bad signatures, invalid account and payload do not persist anything',async()=>{
 let count=0,current=account;
 const handler=create99EntregaWebhookReceiver({loadAccount:async()=>current,now:()=>now,record:async()=>{count++}});
 assert.equal((await handler(await request(event,{signature:'invalid'}))).status,401);
 assert.equal((await handler(await request(event,{query:'?account=other'}))).status,400);
 assert.equal((await handler(await request(event,{type:'text/plain'}))).status,415);
 assert.equal((await handler(await request({...event,timestamp:1}))).status,400);
 current={...account,environment:'production'};assert.equal((await handler(await request())).status,503);
 current=null;assert.equal((await handler(await request())).status,503);
 assert.equal(count,0);
});
test('database failure never acknowledges a webhook',async()=>{
 for(const record of [async()=>{throw Error('private data')},async()=>({recorded:false}),async()=>({recorded:true,duplicate:false,state:'unknown'})]){
  const handler=create99EntregaWebhookReceiver({loadAccount:async()=>account,now:()=>now,record});
  const r=await handler(await request());assert.equal(r.status,503);assert.deepEqual(await r.json(),{error:'persistence_unconfirmed'});
 }
});
