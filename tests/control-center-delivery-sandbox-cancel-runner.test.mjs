import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {createSandboxCancelRunner} from '../supabase/functions/_shared/integration-delivery-sandbox-cancel-runner.mjs';
const id=n=>'bb100000-0000-0000-0000-'+String(n).padStart(12,'0');
const masterKey=crypto.getRandomValues(new Uint8Array(32)),keyId='test-v1',fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const accountReference=await lalamoveAccountFingerprint(fields.api_key,'sandbox');
const account={store_id:id(1),receiver_id:id(2),revision:1,environment:'sandbox',account_fingerprint:accountReference,envelope:await sealCredentials(fields,{provider:'lalamove',storeId:id(1),environment:'sandbox',revision:1},keyId,masterKey)};
const context={intentId:id(3),dispatchId:id(4),orderId:id(5),storeId:id(1),provider:'lalamove',providerOrderId:'123',environment:'sandbox',credentialRevision:1,accountReference,possibleFeeAcknowledged:true,storeCustodyConfirmed:true,account};
function fixture({status='ON_GOING',changed=false,mismatched=false,timeout=false,denyPermit=false,contextPatch={}}={}){
 const calls=[],writes=[];let consumed=false;
 const run=createSandboxCancelRunner({masterKey,keyId,rpc:async(name,p)=>{
  if(name==='pitacco_delivery_hub_sandbox_cancel_context')return {...context,...contextPatch};
  if(name==='pitacco_lalamove_merchant_receiver_context')return changed?{...account,revision:2}:account;
  if(name==='pitacco_delivery_hub_sandbox_cancel_begin'){writes.push(p);if(consumed||denyPermit)throw Error('permit_denied');consumed=true;return {...context,state:'sending',permitId:id(6),status:p.p_preflight.status,custody:'store',custodyVerified:true};}
  if(name==='pitacco_delivery_hub_sandbox_cancel_finish'){writes.push(p);return {committed:true,state:p.p_state};}
  throw Error('unexpected RPC');
 },fetcher:async(url,opts)=>{calls.push(opts.method);assert.equal(url,'https://rest.sandbox.lalamove.com/v3/orders/123');
  if(opts.method==='GET')return Response.json({data:{orderId:mismatched?'999':'123',status}});
  assert.equal(opts.method,'DELETE');if(timeout)throw Error('timeout');return new Response(null,{status:204});
 }});
 return {run,calls,writes};
}
test('fresh verified pre-pickup GET then one durable permit then one DELETE',async()=>{
 const f=fixture();const r=await f.run(id(3));assert.equal(r.state,'cancellation_requested');assert.equal(r.allowNewDispatch,false);assert.deepEqual(f.calls,['GET','DELETE']);assert.equal(f.writes[0].p_preflight.status,'assigned');assert.equal(f.writes[1].p_state,'cancellation_requested');
 await assert.rejects(f.run(id(3)),/permit_denied/);assert.equal(f.calls.filter(m=>m==='DELETE').length,1);
});
test('collection, terminal status, account mismatch and denied permit cannot cancel',async()=>{
 for(const patch of [{status:'PICKED_UP'},{status:'COMPLETED'},{status:'CANCELED'},{changed:true},{mismatched:true},{denyPermit:true},{contextPatch:{environment:'production'}},{contextPatch:{storeCustodyConfirmed:false}}]){
  const f=fixture(patch);await assert.rejects(f.run(id(3)));assert.ok(!f.calls.includes('DELETE'));
 }
});
test('timeout keeps cancellation uncertain and never repeats provider write',async()=>{
 const f=fixture({timeout:true});const r=await f.run(id(3));assert.equal(r.state,'uncertain');assert.equal(r.allowNewDispatch,false);assert.equal(f.writes[1].p_state,'uncertain');
 await assert.rejects(f.run(id(3)),/permit_denied/);assert.equal(f.calls.filter(m=>m==='DELETE').length,1);
});
