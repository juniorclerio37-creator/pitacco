import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runDeliveryPreflight,canPrepareSandboxReservation,prepareSandboxReservation,canSendSandboxReservation,sendSandboxReservation,canCancelSandboxScenario,cancelSandboxScenario,quote99Sandbox,canUse99Scenario,reserve99Scenario,send99Scenario,canCancel99Scenario,cancel99Scenario,previewPartnerSandboxQuote,enrollLalamoveSandboxQuote} from '../revisions/0.12/web/deliveryHomologationPreflight.mjs';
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

test('portal reserves only exact approved sandbox scenario with selected store, revision and fee',async()=>{
 const storeId='aa000000-0000-0000-0000-000000000001',scenario={scenario_id:'aa000000-0000-0000-0000-000000000002',store_id:storeId,credential_revision:2,current_credential:true,scenario_window_open:true,reservation_state:'not_reserved',fee_cents:900};
 const report={provider:'lalamove',merchant:{storeId,configured:true,eventsVerified:true,receiverPrepared:true,revision:2},scenarios:[scenario]};
 assert.equal(canPrepareSandboxReservation(report,scenario,storeId),true);
 for(const changed of [{...scenario,store_id:'other'},{...scenario,reservation_state:'uncertain'},{...scenario,credential_revision:1},{...scenario,scenario_window_open:false},{...scenario,fee_cents:null}]){
  assert.equal(canPrepareSandboxReservation({...report,scenarios:[changed]},changed,storeId),false);
 }
 assert.equal(canPrepareSandboxReservation({...report,merchant:{...report.merchant,eventsVerified:false}},scenario,storeId),false);
 let calls=0;
 const rpc=async(name,args)=>{calls++;assert.equal(name,'pitacco_owner_delivery_sandbox_reserve');assert.equal(args.p_fee,900);assert.equal(args.p_store,storeId);return result({scenario_id:scenario.scenario_id,store_id:storeId,provider:'lalamove',environment:'sandbox',state:'reserved',fee_cents:900,provider_called:false,reservation_id:'aa000000-0000-0000-0000-000000000003'})};
 let denied=false;try{await prepareSandboxReservation(report,scenario,storeId,{rpc})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await prepareSandboxReservation(report,scenario,storeId,{rpc,confirmed:true})).state,'reserved');assert.equal(calls,1);
 denied=false;try{await prepareSandboxReservation(report,scenario,storeId,{confirmed:true,rpc:async()=>result({state:'reserved',provider_called:true})})}catch{denied=true}assert.equal(denied,true);
});

test('send uses only an explicitly confirmed reserved scenario; uncertain is never retried',async()=>{
 const storeId='aa000000-0000-0000-0000-000000000001',scenario={scenario_id:'aa000000-0000-0000-0000-000000000002',store_id:storeId,credential_revision:2,current_credential:true,scenario_window_open:true,reservation_state:'reserved',fee_cents:900};
 const report={provider:'uber-direct',merchant:{storeId,configured:true,eventsVerified:true,receiverPrepared:true,revision:2},scenarios:[scenario]};
 assert.equal(canSendSandboxReservation(report,scenario,storeId),true);
 for(const state of ['not_reserved','sending','submitted','uncertain','released']){
  const s={...scenario,reservation_state:state};assert.equal(canSendSandboxReservation({...report,scenarios:[s]},s,storeId),false);
 }
 let calls=0;
 const invoke=async(name,args)=>{calls++;assert.equal(name,'integration-delivery-sandbox-send');assert.equal(args.body.scenario_id,scenario.scenario_id);assert.equal(args.body.fee_cents,900);return result({scenario_id:scenario.scenario_id,environment:'sandbox',state:'uncertain'})};
 let denied=false;try{await sendSandboxReservation(report,scenario,storeId,{invoke})}catch{denied=true}
 assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await sendSandboxReservation(report,scenario,storeId,{invoke,confirmed:true})).state,'uncertain');assert.equal(calls,1);
});

test('cancel only verified submitted test before pickup, regardless of quote expiration',async()=>{
 const storeId='aa000000-0000-0000-0000-000000000001',s={scenario_id:'aa000000-0000-0000-0000-000000000002',store_id:storeId,credential_revision:2,current_credential:true,scenario_window_open:false,reservation_state:'submitted',cancel_available:true,cancel_state:null};
 const report={provider:'lalamove',merchant:{storeId,configured:true,receiverPrepared:true,eventsVerified:true,revision:2},scenarios:[s]};
 assert.equal(canCancelSandboxScenario(report,s,storeId),true);
 for(const changed of [{...s,cancel_available:false},{...s,cancel_state:'uncertain'},{...s,reservation_state:'uncertain'}])assert.equal(canCancelSandboxScenario({...report,scenarios:[changed]},changed,storeId),false);
 let calls=0;const invoke=async(name,args)=>{calls++;assert.equal(args.body.action,'cancel');assert.equal(args.body.store_has_package,true);return result({scenario_id:s.scenario_id,environment:'sandbox',state:'cancellation_requested',allowNewDispatch:false})};
 let denied=false;try{await cancelSandboxScenario(report,s,storeId,{invoke,feeAck:true})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await cancelSandboxScenario(report,s,storeId,{invoke,feeAck:true,storeHasPackage:true})).state,'cancellation_requested');assert.equal(calls,1);
});

test('99 quotation uses the existing portal endpoint without customer or account fields',async()=>{
 let calls=0;const invoke=async(name,args)=>{calls++;assert.equal(name,'integration-delivery-sandbox-send');assert.equal(JSON.stringify(args.body),JSON.stringify({action:'quote99',confirmed:true}));return result({state:'quoted',environment:'sandbox',scenario_id:'aa000000-0000-0000-0000-000000000001',fee_cents:900,credential_revision:1})};
 let denied=false;try{await quote99Sandbox({invoke})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await quote99Sandbox({invoke,confirmed:true})).fee_cents,900);assert.equal(calls,1);
});

test('99 portal only reserves or sends current unexpired synthetic quote with explicit fee confirmation',async()=>{
 const s={scenario_id:'aa000000-0000-0000-0000-000000000001',credential_revision:1,current_credential:true,quoted_at:'2026-12-04T00:00:00Z',expires_at:'2099-12-04T00:00:00Z',fee_cents:900,reservation_state:'not_reserved'};
 const report={provider:'99entrega',scenarios:[s]};
 assert.equal(canUse99Scenario(report,s,'not_reserved'),true);assert.equal(canUse99Scenario(report,s,'reserved'),false);
 let calls=0;
 const rpc=async(name,args)=>{calls++;assert.equal(name,'pitacco_owner_99entrega_reserve');assert.equal(args.p_fee,900);return result({scenario_id:s.scenario_id,environment:'sandbox',state:'reserved',fee_cents:900,provider_called:false})};
 let denied=false;try{await reserve99Scenario(report,s,{rpc})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await reserve99Scenario(report,s,{rpc,confirmed:true})).state,'reserved');
 const reserved={...s,reservation_state:'reserved'},r={...report,scenarios:[reserved]};
 const invoke=async(name,args)=>{assert.equal(args.body.action,'send99');assert.equal(args.body.fee_cents,900);return result({scenario_id:s.scenario_id,environment:'sandbox',state:'uncertain'})};
 assert.equal((await send99Scenario(r,reserved,{invoke,confirmed:true})).state,'uncertain');
 for(const changed of [{...reserved,current_credential:false},{...reserved,reservation_state:'uncertain'},{...reserved,expires_at:'2000-01-01T00:00:00Z'}])assert.equal(canUse99Scenario({...report,scenarios:[changed]},changed,'reserved'),false);
});

test('99 cancellation is independent of quote expiry and reconciliation is read-only',async()=>{
 const s={scenario_id:'aa000000-0000-0000-0000-000000000001',credential_revision:1,current_credential:true,quoted_at:'2026-12-04T00:00:00Z',expires_at:'2000-01-01T00:00:00Z',reservation_state:'submitted',cancel_available:true,cancel_state:null};
 const report={provider:'99entrega',scenarios:[s]};
 assert.equal(canCancel99Scenario(report,s),true);
 let calls=0;const invoke=async(name,args)=>{calls++;assert.equal(args.body.action,'cancel99');return result({scenario_id:s.scenario_id,environment:'sandbox',state:'uncertain',allowNewDispatch:false})};
 let denied=false;try{await cancel99Scenario(report,s,{invoke,feeAck:true})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await cancel99Scenario(report,s,{invoke,feeAck:true,storeHasPackage:true})).state,'uncertain');
 const pending={...s,cancel_state:'uncertain',cancel_available:false,reconcile_available:true},r={...report,scenarios:[pending]};
 assert.equal(canCancel99Scenario(r,pending),false);assert.equal(canCancel99Scenario(r,pending,true),true);
 const d=await cancel99Scenario(r,pending,{reconcile:true,invoke:async(name,args)=>{assert.equal(JSON.stringify(args.body),JSON.stringify({action:'reconcile99',scenario_id:s.scenario_id}));return result({scenario_id:s.scenario_id,environment:'sandbox',state:'cancellation_observed',allowNewDispatch:false})}});
 assert.equal(d.allowNewDispatch,false);
});

test('partner preview never permits reservation or invents Uber distance',async()=>{
 const store='aa000000-0000-0000-0000-000000000001';
 const quote={fee_cents:900,vehicle:null,distance_meters:null,duration_minutes:20,expires_at:'2099-01-01T00:00:00Z',contractible:false};
 const base={state:'preview',provider:'uber-direct',store_id:store,environment:'sandbox',credential_revision:1,persisted:false,quotes:[quote]};
 const invoke=async(name,args)=>{assert.equal(args.body.action,'partnerQuote');assert.equal(args.body.store_id,store);return result(base)};
 assert.equal((await previewPartnerSandboxQuote('uber-direct',store,{invoke,confirmed:true})).quotes[0].distance_meters,null);
 for(const bad of [{...quote,distance_meters:1000},{...quote,contractible:true},{...quote,vehicle:'moto'}]){
  let denied=false;try{await previewPartnerSandboxQuote('uber-direct',store,{confirmed:true,invoke:async()=>result({...base,quotes:[bad]})})}catch{denied=true}assert.equal(denied,true);
 }
 const bike={...quote,vehicle:'bike',distance_meters:3001};
 let denied=false;try{await previewPartnerSandboxQuote('lalamove',store,{confirmed:true,invoke:async()=>result({...base,provider:'lalamove',quotes:[bike]})})}catch{denied=true}assert.equal(denied,true);
});

test('Lalamove enrollment explicitly selects a modal and never claims dispatch',async()=>{
 const store='aa000000-0000-0000-0000-000000000001',scenario='aa000000-0000-0000-0000-000000000002';
 let calls=0;
 const data={state:'enrolled',scenario_id:scenario,provider:'lalamove',store_id:store,environment:'sandbox',vehicle:'bike',fee_cents:900,expires_at:'2099-01-01T00:00:00Z',dispatch_sent:false};
 const invoke=async(name,args)=>{calls++;assert.equal(JSON.stringify(args.body),JSON.stringify({action:'lalamoveEnroll',store_id:store,vehicle:'bike',confirmed:true}));return result(data)};
 let denied=false;try{await enrollLalamoveSandboxQuote(store,'bike',{invoke})}catch{denied=true}assert.equal(denied,true);assert.equal(calls,0);
 assert.equal((await enrollLalamoveSandboxQuote(store,'bike',{invoke,confirmed:true})).scenario_id,scenario);
 denied=false;try{await enrollLalamoveSandboxQuote(store,'bike',{confirmed:true,invoke:async()=>result({...data,dispatch_sent:true})})}catch{denied=true}assert.equal(denied,true);
});
