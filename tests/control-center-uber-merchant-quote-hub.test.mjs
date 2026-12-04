import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createPitaccoDeliveryAdapters} from '../supabase/functions/_shared/integration-delivery-adapters.mjs';
import {createDeliveryQuoteHub} from '../supabase/functions/_shared/integration-delivery-hub.mjs';
const id=n=>'ca200000-0000-0000-0000-'+String(n).padStart(12,'0'),time=1775000000000,storeId=id(1),orderId=id(2);
const x={storeId,environment:'sandbox',provider:'uber-direct',accountReference:id(3),credentialRevision:1,connectionRevision:1,releaseRevision:1,enabled:true,credentialsVerified:true,quoteAuthorized:true};
const address={street:'Rua Sintética, 1',city:'Rio de Janeiro',state:'RJ',cep:'20000-000'};
const c={storeId,orderId,environment:'sandbox',authorized:true,bindingVerified:true,routeVerified:true,deliveryEligible:true,marketplaceManaged:false,routeRevision:1,routeMeters:null,distanceSource:'partner',basisFingerprint:'a'.repeat(64),orderFingerprint:'b'.repeat(64),externalOrderId:orderId,pickup:address,dropoff:address,connections:[x]};
function setup({production=false,wrongToken=false,changed=false,revoked=false,expired=false}={}){
 const calls=[];let reads=0;const context=production?{...c,environment:'production',connections:[{...x,environment:'production'}]}:c;
 const factory=createPitaccoDeliveryAdapters({now:()=>time,loadUberDirect:async(b,a)=>({...b,customerId:a.accountReference,credentialRevision:a.credentialRevision,connectionRevision:a.connectionRevision,releaseRevision:a.releaseRevision,environmentVerified:true,testFixture:true,quoteAuthorized:true,clientFingerprint:'c'.repeat(64),...(changed?{basisFingerprint:'d'.repeat(64)}:{}),tokenManager:{get:async()=>{calls.push('token');return {accessToken:'PRIVATE',expiresAt:time+3600000,scope:{provider:'uber-direct',environment:'sandbox',storeId:wrongToken?id(9):storeId,revision:1,clientFingerprint:'c'.repeat(64)}}}}}),fetcher:async(url,o)=>{
  calls.push('quote');assert.equal(url,'https://api.uber.com/v1/customers/'+id(3)+'/delivery_quotes');assert.equal(o.method,'POST');assert.equal(JSON.parse(JSON.parse(o.body).pickup_address).country,'BR');return Response.json({kind:'delivery_quote',id:'dqt_private',created:new Date(time).toISOString(),expires:new Date(time+(expired?0:900000)).toISOString(),fee:980,currency:'brl',duration:25});
 }});
 return {calls,request:{storeId,orderId,environment:context.environment},run:createDeliveryQuoteHub({factory,now:()=>time,resolveContext:async()=>{reads++;return revoked&&reads>1?{...context,connections:[]}:context},persistQuotes:async()=>{calls.push('persist');throw Error('unexpected persistence')}})};
}
test('Uber test quote compares real response fields without inventing a route or exposing a booking handle',async()=>{
 const f=setup(),r=await f.run(f.request);assert.deepEqual(f.calls,['token','quote']);assert.deepEqual(r.quotes,[]);assert.deepEqual(r.informational,[{provider:'uber-direct',currency:'BRL',feeCents:980,durationMinutes:25,expiresAt:time+900000,distanceMeters:null,vehicle:null,contractible:false,reason:'distance_unconfirmed'}]);assert.ok(!JSON.stringify(r).includes('PRIVATE'));assert.ok(!JSON.stringify(r).includes('dqt_private'));
});
test('production, cross-store tokens, changed routes, expired quotes and revoked connections cannot produce offers',async()=>{
 for(const [config,calls] of [[{production:true},[]],[{wrongToken:true},['token']],[{changed:true},[]],[{expired:true},['token','quote']],[{revoked:true},['token','quote']]]){const f=setup(config),r=await f.run(f.request);assert.deepEqual(r.quotes,[]);assert.equal(r.informational,undefined);assert.deepEqual(f.calls,calls)}
});
