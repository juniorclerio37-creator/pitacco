import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {uberClientFingerprint} from '../supabase/functions/_shared/integration-uber-merchant-token.mjs';
import {createUberMerchantReceiver} from '../supabase/functions/integration-uber-merchant-webhook/handler.mjs';
const time=1775000000000,store='ba200000-0000-0000-0000-000000000001',customer='ba300000-0000-0000-0000-000000000001',receiverId='ba400000-0000-0000-0000-000000000001',other='ba400000-0000-0000-0000-000000000002';
const key=crypto.getRandomValues(new Uint8Array(32)),fields={customer_id:customer,client_id:'fixture-client',client_secret:'fixture-secret',webhook_signing_key:'fixture-signing-key-long'};
const account={receiver_id:receiverId,store_id:store,customer_id:customer,environment:'sandbox',revision:1,client_fingerprint:await uberClientFingerprint(fields.client_id),envelope:await sealCredentials(fields,{provider:'uber-direct',storeId:store,environment:'sandbox',revision:1},'test-v1',key)};
const event={id:'evt_fixture',kind:'event.delivery_status',delivery_id:'del_fixture',customer_id:customer,created:new Date(time).toISOString(),live_mode:false,status:'pickup',data:{id:'del_fixture',status:'pickup',live_mode:false,pickup:{name:'Private customer & contact'}}};
const enc=new TextEncoder(),signing=await crypto.subtle.importKey('raw',enc.encode(fields.webhook_signing_key),{name:'HMAC',hash:'SHA-256'},false,['sign']);
async function request(e=event,{tamper=false,alternate=false}={}){
 const raw=JSON.stringify(e).replace('&','\\u0026');
 const sig=[...new Uint8Array(await crypto.subtle.sign('HMAC',signing,enc.encode(raw)))].map(x=>x.toString(16).padStart(2,'0')).join('');
 return new Request('https://pitacco.com.br/api/integrations/webhooks/uber-direct/sandbox/'+receiverId,{method:'POST',headers:{'content-type':'application/json',[alternate?'x-postmates-signature':'x-uber-signature']:sig},body:tamper?raw+' ':raw});
}
function fixture(a=account,result={recorded:true,duplicate:false}){
 const writes=[];const receive=createUberMerchantReceiver({load:async()=>a,resolveKey:async()=>key,record:async p=>{writes.push(p);return result},now:()=>time});return {receive,writes};
}
test('raw signed bytes and exact account produce minimal persisted status event',async()=>{
 const f=fixture(),ctx={environment:'sandbox',receiverId};assert.equal((await f.receive(await request(),ctx)).status,200);assert.equal((await f.receive(await request(event,{alternate:true}),ctx)).status,200);assert.equal(f.writes[0].p_customer,customer);assert.equal(f.writes[0].p_event,'evt_fixture');assert.equal(f.writes[0].p_revision,1);assert.ok(!JSON.stringify(f.writes).includes('Private customer'));
});
test('wrong customer, tampering, real deliveries and other receivers never enter inbox',async()=>{
 const f=fixture(),ctx={environment:'sandbox',receiverId};
 assert.equal((await f.receive(await request({...event,customer_id:'foreign'}),ctx)).status,400);
 assert.equal((await f.receive(await request(event,{tamper:true}),ctx)).status,401);
 assert.equal((await f.receive(await request({...event,live_mode:true}),ctx)).status,400);
 assert.equal((await f.receive(await request(),{...ctx,receiverId:other})).status,503);
 assert.equal((await f.receive(await request(),{...ctx,environment:'production'})).status,404);
 assert.equal(f.writes.length,0);
});
test('unconfirmed inbox returns retryable failure rather than acknowledging',async()=>{
 const f=fixture(account,{recorded:false});assert.equal((await f.receive(await request(),{environment:'sandbox',receiverId})).status,503);
});
