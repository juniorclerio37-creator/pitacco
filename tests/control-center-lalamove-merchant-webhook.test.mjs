import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {lalamoveMerchantWebhookPath} from '../supabase/functions/_shared/integration-lalamove-webhook.mjs';
import {createLalamoveMerchantReceiver} from '../supabase/functions/integration-lalamove-merchant-webhook/handler.mjs';
const time=1775000000000,receiverId='ad100000-0000-0000-0000-000000000001',other='ad100000-0000-0000-0000-000000000002',store='ad200000-0000-0000-0000-000000000001';
const master=crypto.getRandomValues(new Uint8Array(32)),fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const envelope=await sealCredentials(fields,{provider:'lalamove',storeId:store,environment:'sandbox',revision:1},'test-v1',master);
const account={receiver_id:receiverId,store_id:store,environment:'sandbox',revision:1,envelope,account_fingerprint:await lalamoveAccountFingerprint(fields.api_key,'sandbox')};
async function request(pathId=receiverId,mutate=e=>e){
 const data={order:{orderId:'123456789',market:'BR_RIO',status:'ON_GOING'},updatedAt:new Date(time).toISOString()};
 const t=time/1000,path=lalamoveMerchantWebhookPath('sandbox',pathId),enc=new TextEncoder();
 const key=await crypto.subtle.importKey('raw',enc.encode(fields.api_secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const signature=[...new Uint8Array(await crypto.subtle.sign('HMAC',key,enc.encode(t+'\r\nPOST\r\n'+path+'\r\n\r\n'+JSON.stringify(data))))].map(x=>x.toString(16).padStart(2,'0')).join('');
 const body=mutate({apiKey:fields.api_key,timestamp:t,signature,eventVersion:'v3',eventId:'unsigned',eventType:'ORDER_STATUS_CHANGED',data});
 return new Request('https://pitacco.com.br'+path,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(body)});
}
function fixture(a=account,result={recorded:true,duplicate:false}){
 const writes=[];
 const handler=createLalamoveMerchantReceiver({load:async()=>a,resolveKey:async()=>master,record:async p=>{writes.push(p);return result},now:()=>time});
 return {handler,writes};
}
test('accept only valid signed path and persist before acknowledgment',async()=>{
 const f=fixture();
 assert.equal((await f.handler(await request(),{receiverId,environment:'sandbox'})).status,200);
 assert.equal(f.writes.length,1);assert.equal(f.writes[0].p_receiver,receiverId);assert.equal(f.writes[0].p_revision,1);assert.equal(f.writes[0].p_order,'123456789');assert.match(f.writes[0].p_event_key,/^[a-f0-9]{64}$/);
 assert.ok(!JSON.stringify(f.writes).includes('fixture'));
 assert.equal((await f.handler(await request(receiverId,e=>({...e,eventId:'replayed'})),{receiverId,environment:'sandbox'})).status,200);
 assert.equal(f.writes[0].p_event_key,f.writes[1].p_event_key);
});
test('reject cross-connection signature, altered payload and wrong account',async()=>{
 const f=fixture();
 assert.equal((await f.handler(await request(other),{receiverId,environment:'sandbox'})).status,401);
 assert.equal((await f.handler(await request(receiverId,e=>({...e,data:{...e.data,order:{...e.data.order,status:'COMPLETED'}}})),{receiverId,environment:'sandbox'})).status,401);
 assert.equal((await f.handler(await request(),{receiverId:other,environment:'sandbox'})).status,503);
 assert.equal(f.writes.length,0);
});
test('unconfirmed storage or disabled account never acknowledges event',async()=>{
 const f=fixture(account,{recorded:false});assert.equal((await f.handler(await request(),{receiverId,environment:'sandbox'})).status,503);
 const g=fixture(null);assert.equal((await g.handler(await request(),{receiverId,environment:'sandbox'})).status,503);assert.equal(g.writes.length,0);
});
