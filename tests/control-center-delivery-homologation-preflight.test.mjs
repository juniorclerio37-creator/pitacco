import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runDeliveryPreflight} from '../revisions/0.12/web/deliveryHomologationPreflight.mjs';
const result=data=>({data,error:null});
const vault={configured:true,revision:2};
const registry=p=>[{provider:p,connector_ready:false,production_approved:false,platform_enabled:false}];
const by=(r,key)=>r.steps.find(s=>s.key===key).status;
function fixture(p,{rotated=false,missing=false,wrong=false,history=null}={}){
 let reads=0;const calls=[];
 const rpc=async(name,args)=>{calls.push([name,args]);if(name==='pitacco_owner_integration_catalog')return result(registry(p));if(name==='pitacco_owner_delivery_sandbox_evidence')return result(history);if(name.includes('vault_status'))return result(missing?{configured:false,revision:0}:{...vault,revision:rotated&&++reads>1?3:2});return result({verified_accounts:1,received_24h:3,pending:1})};
 const invoke=async(name,args)=>{calls.push([name,args]);return result({provider:wrong?'lalamove':p,...vault,authenticated:true,environment_verified:p==='lalamove'})};
 return {rpc,invoke,calls};
}
test('stored credential probe checks exact current revision; no dispatch or approval',async()=>{
 for(const p of ['uber-direct','99entrega','lalamove']){
  const f=fixture(p),r=await runDeliveryPreflight(p,f);
  assert.equal(by(r,'authentication'),'passed');
  assert.equal(by(r,'environment'),p==='lalamove'?'passed':'pending');
  assert.equal(by(r,'webhook'),'observed');assert.equal(by(r,'dispatch'),'pending');assert.equal(r.fullHomologation,false);
  assert.equal(f.calls.filter(([n])=>n==='integration-vault-pilot').length,1);
  assert.equal(f.calls.some(([n])=>/dispatch|cancel_begin|release$/.test(n)),false);
 }
});
test('stale revision, mismatched provider or absent credentials never prove authentication',async()=>{
 for(const options of [{rotated:true},{wrong:true},{missing:true}]){
  const f=fixture('uber-direct',options),r=await runDeliveryPreflight('uber-direct',f);
  assert.notEqual(by(r,'authentication'),'passed');assert.equal(r.fullHomologation,false);
  if(options.missing)assert.equal(f.calls.some(([n])=>n==='integration-vault-pilot'),false);
 }
});
test('iFood keeps existing selected-store Shipping tools; no fabricated sandbox credentials',async()=>{
 const f=fixture('ifood-shipping'),r=await runDeliveryPreflight('ifood-shipping',f);
 assert.equal(by(r,'authentication'),'manual');assert.equal(f.calls.length,2);assert.equal(r.fullHomologation,false);
});
test('failed diagnostics cannot appear as success or automatically approve',async()=>{
 const r=await runDeliveryPreflight('99entrega',{rpc:async()=>{throw Error('offline')},invoke:async()=>{throw Error('unexpected')}});
 assert.equal(by(r,'credentials'),'unavailable');assert.equal(by(r,'webhook'),'unavailable');assert.equal(r.releaseAvailable,null);assert.equal(r.fullHomologation,false);
});

test('reuse scenario-bound existing ledger without treating historical evidence as new approval',async()=>{
 const x={scenario_id:'fixture',provider:'lalamove',environment:'sandbox',quoted_at:'2026-12-04T10:00:00Z',credential_revision:1,current_credential:false,dispatch_recorded:true,tracking_recorded:true,cancellation_observed:true,cancellation_recorded:true,account_reference:'redacted'};
 const r=await runDeliveryPreflight('lalamove',fixture('lalamove',{history:[x]}));
 assert.equal(r.scenarios.length,1);assert.equal(r.scenarios[0].account_reference,undefined);assert.equal(r.scenarios[0].current_credential,false);assert.equal(r.fullHomologation,false);assert.equal(by(r,'approval'),'pending');
 for(const y of [{...x,provider:'uber-direct'},{...x,environment:'production'},{...x,dispatch_recorded:false}]){
  const r=await runDeliveryPreflight('lalamove',fixture('lalamove',{history:[y]}));assert.equal(r.scenarios,null);
 }
});

test('99Entrega and iFood reuse historical evidence without inventing dates, revisions or financial closure',async()=>{
 for(const p of ['99entrega','ifood-shipping']){
  const x={scenario_id:'fixture',provider:p,environment:'sandbox',expires_at:'2026-12-04T10:00:00Z',credential_revision:null,current_credential:null,dispatch_recorded:true,tracking_recorded:true,cancellation_observed:true,cancellation_recorded:false};
  const r=await runDeliveryPreflight(p,fixture(p,{history:[x]}));assert.equal(r.scenarios.length,1);assert.equal(r.scenarios[0].quoted_at,undefined);assert.equal(r.scenarios[0].credential_revision,null);assert.equal(r.scenarios[0].cancellation_observed,true);assert.equal(r.scenarios[0].cancellation_recorded,false);assert.equal(r.fullHomologation,false);
  const bad=await runDeliveryPreflight(p,fixture(p,{history:[{...x,cancellation_recorded:true}]}));assert.equal(bad.scenarios,null);
 }
});

test('selected store reuses existing scoped setup and webhook status; mismatch is never verified',async()=>{
 const storeId='aa000000-0000-0000-0000-000000000001';
 for(const p of ['uber-direct','lalamove']){
  const f=fixture(p),prior=f.rpc;
  f.rpc=async(name,args)=>{
   if(name.includes('merchant_status')||name.includes('merchant_setup_status')){assert.equal(args.p_store,storeId);assert.equal(args.p_environment,'sandbox');return result({configured:true,revision:1})}
   if(name.includes('merchant_webhook_status')||name.includes('webhook_registration_status'))return result({configured:true,revision:2,events_verified:true,receiver_enabled:true,registration_state:'registered'});
   return prior(name,args);
  };
  const r=await runDeliveryPreflight(p,{...f,storeId});assert.equal(r.merchant.configured,true);assert.equal(r.merchant.receiverPrepared,null);assert.equal(r.merchant.eventsVerified,null);assert.equal(r.fullHomologation,false);
 }
});
