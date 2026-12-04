import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {createSandboxDispatchRunner} from '../supabase/functions/_shared/integration-delivery-sandbox-dispatch-runner.mjs';
const time=1775000000000,id=n=>'be100000-0000-0000-0000-'+String(n).padStart(12,'0');
const masterKey=crypto.getRandomValues(new Uint8Array(32)),keyId='test-v1',fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const accountReference=await lalamoveAccountFingerprint(fields.api_key,'sandbox');
const account={receiver_id:id(4),store_id:id(2),environment:'sandbox',revision:1,account_fingerprint:accountReference,envelope:await sealCredentials(fields,{provider:'lalamove',environment:'sandbox',storeId:id(2),revision:1},keyId,masterKey)};
const c={reservationId:id(1),storeId:id(2),orderId:id(3),provider:'lalamove',environment:'sandbox',accountReference,credentialRevision:1,estimateId:'fixture_quote',externalOrderId:'fixture_order',feeCents:900,createdAt:time-1000,expiresAt:time+60000,serviceType:'MOTORCYCLE',stopIds:['a','b'],vehicle:'moto',routeMeters:2500,account};
const fixture={sender:{name:'Synthetic sender',phone:'+5500000000000'},recipient:{name:'Synthetic recipient',phone:'+5500000000000'}};
function runner({changed=false,missing=false}={}){
 const calls=[];
 const run=createSandboxDispatchRunner({keyId,masterKey,now:()=>time,rpc:async(name,p)=>{
  calls.push(name);
  switch(name){
   case 'pitacco_delivery_hub_sandbox_dispatch_context':assert.equal(p.p_reservation,c.reservationId);return missing?null:c;
   case 'pitacco_lalamove_merchant_receiver_context':assert.equal(p.p_receiver,account.receiver_id);return changed?{...account,revision:2}:account;
   case 'pitacco_delivery_hub_sandbox_begin':return {...c,state:'sending',permitId:id(9),contactFingerprint:p.p_contact_fingerprint};
   case 'pitacco_delivery_hub_sandbox_finish':assert.equal(p.p_permit,id(9));assert.equal(p.p_reference,'12345');return {state:p.p_state};
   default:throw Error('unexpected_rpc');
  }
 },fetcher:async(url,o)=>{
  calls.push(o.method);assert.match(o.headers.Authorization,/^hmac pk_test_fixture:/);
  if(o.method==='GET'){assert.equal(url,'https://rest.sandbox.lalamove.com/v3/quotations/fixture_quote');return Response.json({data:{quotationId:c.estimateId,serviceType:c.serviceType,priceBreakdown:{currency:'BRL',total:'9.00'},stops:c.stopIds.map(stopId=>({stopId})),expiresAt:new Date(c.expiresAt).toISOString()}})}
  assert.equal(url,'https://rest.sandbox.lalamove.com/v3/orders');return Response.json({data:{orderId:'12345',quotationId:c.estimateId,priceBreakdown:{currency:'BRL',total:'9.00'}}});
 }});
 return {run,calls};
}
test('trusted sandbox runner resolves persisted reservation, decrypts current account and binds exact send permit',async()=>{
 const f=runner();assert.deepEqual(await f.run({reservationId:c.reservationId,fixture}),{state:'submitted'});
 assert.deepEqual(f.calls,['pitacco_delivery_hub_sandbox_dispatch_context','pitacco_lalamove_merchant_receiver_context','GET','pitacco_delivery_hub_sandbox_begin','POST','pitacco_delivery_hub_sandbox_finish']);
});
test('missing reservation, rotated credential and injected provider fields fail without sending',async()=>{
 for(const config of [{missing:true},{changed:true}]){const f=runner(config);await assert.rejects(f.run({reservationId:c.reservationId,fixture}),/reservation_unavailable|credential_changed/);assert.ok(!f.calls.includes('POST'))}
 const f=runner();await assert.rejects(f.run({reservationId:c.reservationId,fixture:{...fixture,provider:'uber-direct'}}),/invalid_fixture/);assert.equal(f.calls.length,0);
});
