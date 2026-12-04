import {test} from 'node:test';
import assert from 'node:assert/strict';
import {buildUberSyntheticDispatch,uberSyntheticRequestFingerprint,dispatchMerchantUberSandbox} from '../supabase/functions/_shared/integration-uber-merchant-dispatch.mjs';
const t=1775000000000,id=n=>'bd100000-0000-0000-0000-'+String(n).padStart(12,'0'),fingerprint='a'.repeat(64);
const c={environment:'sandbox',environmentVerified:true,syntheticFixtureVerified:true,bindingVerified:true,vehicleVerified:true,reservationId:id(1),storeId:id(2),orderId:id(3),customerId:id(4),estimateId:'dqt_fixture',externalOrderId:'test_order',credentialRevision:1,feeCents:900,createdAt:t-1000,expiresAt:t+600000,vehicle:'moto',routeMeters:2500,pickupAddress:'{"street_address":["Synthetic pickup"],"city":"Rio de Janeiro","state":"RJ","zip_code":"20000-000","country":"BR"}',dropoffAddress:'{"street_address":["Synthetic dropoff"],"city":"Rio de Janeiro","state":"RJ","zip_code":"20000-000","country":"BR"}',sender:{name:'Synthetic sender',phone:'+5500000000000'},recipient:{name:'Synthetic recipient',phone:'+5500000000000'}};
function fixture({wrongClient=false,wrongPermit=false,wrongToken=false,timeout=false,feeChanged=false,live=false,unauthorized=false}={}){
 const calls=[],writes=[];
 const opts={now:()=>t,tokenManager:{get:async()=>{calls.push('token');return {accessToken:'fixture-token',expiresAt:t+60000,scope:{provider:'uber-direct',storeId:c.storeId,revision:1,environment:wrongToken?'production':'sandbox',clientFingerprint:fingerprint}}},invalidate:async()=>{calls.push('invalidate');return true}},
 rpc:async(name,p)=>{
  if(name==='pitacco_delivery_hub_sandbox_begin'){
   calls.push('begin');assert.equal(p.p_reservation,c.reservationId);assert.equal(p.p_contact_fingerprint,await uberSyntheticRequestFingerprint(buildUberSyntheticDispatch(c,()=>t)));
   return {...c,state:'sending',provider:'uber-direct',permitId:id(9),accountReference:c.customerId,contactFingerprint:p.p_contact_fingerprint,clientFingerprint:wrongClient?'b'.repeat(64):fingerprint,feeCents:wrongPermit?1:c.feeCents};
  }
  assert.equal(name,'pitacco_delivery_hub_sandbox_finish');calls.push('finish');writes.push(p);return {state:p.p_state};
 },
 fetcher:async(url,o)=>{
  calls.push('send');assert.equal(url,'https://api.uber.com/v1/customers/'+c.customerId+'/deliveries');assert.equal(o.method,'POST');assert.equal(o.headers.authorization,'Bearer fixture-token');
  const b=JSON.parse(o.body);assert.equal(b.pickup_address,c.pickupAddress);assert.equal(b.dropoff_address,c.dropoffAddress);assert.equal(b.idempotency_key,c.reservationId);assert.equal(b.quote_id,c.estimateId);assert.deepEqual(b.test_specifications,{robo_courier_specification:{mode:'auto'}});
  if(timeout)throw Error('timeout');if(unauthorized)return Response.json({}, {status:401});
  return Response.json({kind:'delivery',id:'del_fixture',quote_id:c.estimateId,external_id:c.externalOrderId,currency:'brl',fee:feeChanged?901:900,live_mode:live});
 }};
 return {opts,calls,writes};
}
test('Uber sandbox preserves quoted addresses and uses exactly one shared send permit',async()=>{
 const f=fixture();assert.deepEqual(await dispatchMerchantUberSandbox(c,f.opts),{state:'submitted'});assert.deepEqual(f.calls,['token','begin','send','finish']);
 assert.deepEqual(f.writes,[{p_reservation:c.reservationId,p_permit:id(9),p_reference:'del_fixture',p_state:'submitted'}]);
});
test('unverified vehicle, real environment, expired quote and incorrect client or permit never submit',async()=>{
 for(const input of [{...c,vehicleVerified:false},{...c,environment:'production'},{...c,expiresAt:t}]){const f=fixture();await assert.rejects(dispatchMerchantUberSandbox(input,f.opts),/unverified_context/);assert.equal(f.calls.length,0)}
 for(const config of [{wrongClient:true},{wrongPermit:true},{wrongToken:true}]){const f=fixture(config);await assert.rejects(dispatchMerchantUberSandbox(c,f.opts),/reservation_mismatch|unverified_token/);assert.ok(!f.calls.includes('send'))}
});
test('ambiguous Uber response, fee mismatch, live response or 401 never retries',async()=>{
 for(const cfg of [{timeout:true},{feeChanged:true},{live:true},{unauthorized:true}]){
  const f=fixture(cfg);assert.deepEqual(await dispatchMerchantUberSandbox(c,f.opts),{state:'uncertain'});
  assert.equal(f.calls.filter(x=>x==='send').length,1);assert.equal(f.writes[0].p_state,'uncertain');
  assert.equal(f.writes[0].p_reference,cfg.feeChanged||cfg.live?'del_fixture':null);
  if(cfg.unauthorized)assert.ok(f.calls.includes('invalidate'));
 }
});

test('synthetic request can be approved before generating the reservation UUID, but address and fee context remain bound',async()=>{
 const original=buildUberSyntheticDispatch(c,()=>t);
 const other=buildUberSyntheticDispatch({...c,reservationId:id(10)},()=>t);
 assert.notEqual(original.idempotency_key,other.idempotency_key);
 assert.equal(await uberSyntheticRequestFingerprint(original),await uberSyntheticRequestFingerprint(other));
 assert.notEqual(await uberSyntheticRequestFingerprint(original),await uberSyntheticRequestFingerprint({...original,dropoff_address:c.pickupAddress}));
});
