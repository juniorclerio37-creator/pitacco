import {test} from 'node:test';
import assert from 'node:assert/strict';
import {cancelPartnerSandbox} from '../supabase/functions/_shared/integration-delivery-cancel.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
const uid=n=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
const base={environment:'sandbox',environmentVerified:true,syntheticFixtureVerified:true,bindingVerified:true,authorized:true,custody:'store',custodyVerified:true,status:'searching',possibleFeeAcknowledged:true,intentId:uid(1),dispatchId:uid(2),storeId:uid(3),orderId:uid(4),provider:'99entrega',providerOrderId:'fixture-order',accountReference:'fixture-account',credentialRevision:1,externalOrderId:'fixture-external',externalOrderBindingVerified:true,accessToken:'fixture-token'};
function context(extra={}){const c={...base,...extra};return {...c,tokenScope:{environment:c.environment,provider:c.provider,storeId:c.storeId,accountReference:c.accountReference,revision:c.credentialRevision}}}
function runtime(c,fetcher){let used=false;return {fetcher,begin:async()=>{if(used)throw Error('already_consumed');used=true;return {...c,state:'sending',permitId:uid(5)}},finish:async({state})=>({state,committed:true})}}
test('99 cancellation uses the bound external ID and never releases dispatch',async()=>{
 const c=context();let calls=0;
 const deps=runtime(c,async(url,req)=>{calls++;assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/cancel');assert.equal(req.method,'POST');assert.deepEqual(JSON.parse(req.body),{external_order_id:c.externalOrderId});return new Response('{"errno":0}')});
 const r=await cancelPartnerSandbox(c,deps);assert.equal(r.state,'cancellation_requested');assert.equal(r.allowNewDispatch,false);assert.equal(r.requiresReconciliation,true);
 await assert.rejects(cancelPartnerSandbox(c,deps),/already_consumed/);assert.equal(calls,1);
});
test('Lalamove signs a sandbox DELETE and treats 204 as request only',async()=>{
 const fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
 const c=context({provider:'lalamove',providerOrderId:'123456',fields,accountReference:await lalamoveAccountFingerprint(fields.api_key,'sandbox')});
 const r=await cancelPartnerSandbox(c,runtime(c,async(url,req)=>{assert.equal(url,'https://rest.sandbox.lalamove.com/v3/orders/123456');assert.equal(req.method,'DELETE');assert.match(req.headers.Authorization,/^hmac pk_test_fixture:/);return new Response(null,{status:204})}));
 assert.equal(r.state,'cancellation_requested');assert.equal(r.allowNewDispatch,false);
});
test('Uber requires test mode, exact delivery identity and canceled response',async()=>{
 const c=context({provider:'uber-direct',accountReference:uid(6),providerOrderId:'del_fixture',providerLiveMode:false});
 const r=await cancelPartnerSandbox(c,runtime(c,async(url,req)=>{assert.equal(url,'https://api.uber.com/v1/customers/'+uid(6)+'/deliveries/del_fixture/cancel');assert.equal(req.method,'POST');return new Response(JSON.stringify({id:'del_fixture',live_mode:false,status:'canceled'}))}));
 assert.equal(r.state,'cancellation_requested');assert.equal(r.allowNewDispatch,false);
 const wrong=await cancelPartnerSandbox(c,runtime(c,async()=>new Response(JSON.stringify({id:'del_other',live_mode:false,status:'canceled'}))));assert.equal(wrong.state,'uncertain');
});
test('iFood uses only existing test cancelRequestDriver, not sale cancellation',async()=>{
 const c=context({provider:'ifood-shipping',providerOrderId:uid(7),shippingMode:'inside'});
 const r=await cancelPartnerSandbox(c,runtime(c,async(url,req)=>{assert.equal(url,'https://merchant-api.ifood.com.br/shipping/v1.0/orders/'+uid(7)+'/cancelRequestDriver');assert.equal(req.method,'POST');return new Response(null,{status:202})}));
 assert.equal(r.state,'cancellation_requested');assert.equal(r.allowNewDispatch,false);
 await assert.rejects(cancelPartnerSandbox({...c,shippingMode:'outside'},runtime(c,async()=>assert.fail('unexpected network'))),/unsupported_ifood_context/);
});
test('timeouts stay uncertain and unsafe scope never sends',async()=>{
 const c=context();let calls=0;
 const r=await cancelPartnerSandbox(c,runtime(c,async()=>{calls++;throw Error('timeout')}));assert.equal(r.state,'uncertain');assert.equal(r.allowNewDispatch,false);
 for(const changes of [{environment:'production'},{custody:'courier'},{custodyVerified:false},{bindingVerified:false},{syntheticFixtureVerified:false},{externalOrderBindingVerified:false},{tokenScope:null}]){
  await assert.rejects(cancelPartnerSandbox({...c,...changes},runtime(c,async()=>{calls++})));
 }
 const deps=runtime(c,async()=>{calls++});deps.begin=async()=>({...c,state:'sending',permitId:uid(5),storeId:uid(99)});
 await assert.rejects(cancelPartnerSandbox(c,deps),/permit_mismatch/);assert.equal(calls,1);
});

test('outside iFood uses a fresh provider reason for the bound POS shipping order',async()=>{
 const c=context({provider:'ifood-shipping',providerOrderId:uid(7),shippingMode:'outside',salesChannel:'POS',externalShippingBindingVerified:true,reasonCode:'817'});
 const calls=[];
 const r=await cancelPartnerSandbox(c,runtime(c,async(url,req)=>{
  calls.push(req.method);
  if(req.method==='GET'){assert.match(url,/\/cancellationReasons$/);return new Response(JSON.stringify([{cancelCodeId:'817',description:'Motivo de teste'}]));}
  assert.match(url,/\/shipping\/v1\.0\/orders\/[^/]+\/cancel$/);assert.deepEqual(JSON.parse(req.body),{reason:'Motivo de teste',cancellationCode:817});return new Response(null,{status:202});
 }));
 assert.deepEqual(calls,['GET','POST']);assert.equal(r.allowNewDispatch,false);
 await assert.rejects(cancelPartnerSandbox(c,runtime(c,async(url,req)=>{assert.equal(req.method,'GET');return new Response('[]')})),/reason not returned/);
});
test('partner refusals do not release dispatch; cancellation during replacement uses stable external ID',async()=>{
 const c=context({status:'reassigning'});
 const r=await cancelPartnerSandbox(c,runtime(c,async()=>new Response('{"errno":4001}')));
 assert.equal(r.state,'cancellation_rejected');assert.equal(r.allowNewDispatch,false);
 const fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
 const lala=context({provider:'lalamove',providerOrderId:'123',fields,accountReference:await lalamoveAccountFingerprint(fields.api_key,'sandbox')});
 const denied=await cancelPartnerSandbox(lala,runtime(lala,async()=>new Response(null,{status:409})));
 assert.equal(denied.state,'cancellation_rejected');assert.equal(denied.allowNewDispatch,false);
 await assert.rejects(cancelPartnerSandbox({...lala,possibleFeeAcknowledged:false},runtime(lala,async()=>assert.fail('unexpected network'))),/fee_confirmation_required/);
});
test('no cancellation after pickup or after native iFood driver acceptance',async()=>{
 for(const status of ['collected','in_delivery','delivered','returning']){
  const c=context({status});await assert.rejects(cancelPartnerSandbox(c,runtime(c,async()=>assert.fail('unexpected network'))),/unverified_context/);
 }
 for(const status of ['assigned','arrived']){
  const c=context({provider:'ifood-shipping',providerOrderId:uid(7),shippingMode:'inside',status});
  await assert.rejects(cancelPartnerSandbox(c,runtime(c,async()=>assert.fail('unexpected network'))),/unsupported_ifood_context/);
 }
});
