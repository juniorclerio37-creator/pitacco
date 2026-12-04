import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {createSandboxReconciler} from '../supabase/functions/_shared/integration-delivery-sandbox-reconcile.mjs';
const time=1775000000000,id=n=>'bb100000-0000-0000-0000-'+String(n).padStart(12,'0');
const masterKey=crypto.getRandomValues(new Uint8Array(32)),keyId='test-v1',fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const account={store_id:id(1),receiver_id:id(2),revision:1,environment:'sandbox',account_fingerprint:await lalamoveAccountFingerprint(fields.api_key,'sandbox'),envelope:await sealCredentials(fields,{provider:'lalamove',storeId:id(1),environment:'sandbox',revision:1},keyId,masterKey)};
const claim={provider:'lalamove',order_id:id(3),dispatch_id:id(4),event_id:id(5),lease_id:id(6),provider_reference:'123',vehicle:'moto',account};
function fixture({changed=false,unavailable=false,idle=false,status='ASSIGNING_DRIVER'}={}){
 const requests=[],writes=[];
 const worker=createSandboxReconciler({keyId,masterKey,now:()=>time,rpc:async(name,p)=>{
  if(name==='pitacco_delivery_hub_sandbox_reconcile_claim')return idle?null:claim;
  if(name==='pitacco_lalamove_merchant_receiver_context')return changed?{...account,revision:2}:account;
  if(name==='pitacco_delivery_hub_sandbox_reconcile_finish_v3'){writes.push(p);return {committed:true,reconciled:!!p.p_state}}
  throw Error('unexpected RPC');
 },fetcher:async(url,o)=>{requests.push(url);assert.equal(o.method,'GET');assert.equal(url,'https://rest.sandbox.lalamove.com/v3/orders/123');return unavailable?Response.json({}, {status:503}):Response.json({data:{orderId:'123',status}})}});
 return {worker,requests,writes};
}
test('reads exact partner order rather than trusting callback status',async()=>{
 const f=fixture();assert.deepEqual(await f.worker(),{state:'reconciled'});assert.equal(f.requests.length,1);assert.deepEqual(f.writes,[{p_dispatch:id(4),p_lease:id(6),p_state:'searching',p_vehicle:'moto',p_cancel_observed:false,p_occurrence:null}]);
});
test('credential change or unavailable API defers without writing a guessed card',async()=>{
 for(const cfg of [{changed:true},{unavailable:true}]){const f=fixture(cfg);assert.deepEqual(await f.worker(),{state:'deferred'});assert.equal(f.writes[0].p_state,null);if(cfg.changed)assert.equal(f.requests.length,0)}
});
test('unbound events do not cause provider calls',async()=>{
 const f=fixture({idle:true});assert.deepEqual(await f.worker(),{state:'idle'});assert.equal(f.requests.length+f.writes.length,0);
});

test('cancellation is persisted as observation only',async()=>{const f=fixture({status:'CANCELED'});assert.deepEqual(await f.worker(),{state:'reconciled'});assert.equal(f.writes[0].p_state,'attention');assert.equal(f.writes[0].p_cancel_observed,true);});

test('terminal partner issue is redacted in the persisted observation',async()=>{const f=fixture({status:'REJECTED'});await f.worker();assert.equal(f.writes[0].p_occurrence,'delivery_issue');assert.equal(f.writes[0].p_cancel_observed,false);});
