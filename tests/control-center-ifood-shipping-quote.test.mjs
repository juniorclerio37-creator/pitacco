import {test} from 'node:test';
import assert from 'node:assert/strict';
import {quoteIfoodShippingTest} from '../supabase/functions/_shared/integration-ifood-shipping-quote.mjs';
const id=n=>'cf100000-0000-0000-0000-'+String(n).padStart(12,'0'),time=1775000000000;
const base={environment:'sandbox',environmentVerified:true,testFixture:true,shippingAuthorized:true,bindingVerified:true,routeVerified:true,marketplaceManaged:false,distanceSource:'partner',routeMeters:null,storeId:id(1),orderId:id(2),merchantId:id(3),credentialRevision:1,connectionRevision:1,releaseRevision:1,routeRevision:1,basisFingerprint:'a'.repeat(64),orderFingerprint:'b'.repeat(64),dropoff:{lat:-22.7,lng:-43.4},accessToken:'fixture-token'};
const body={id:id(4),createdAt:new Date(time).toISOString(),expirationAt:new Date(time+300000).toISOString(),distance:3000,quote:{grossValue:9.99,discount:2,netValue:7.99},deliveryTime:{min:1200,max:1800}};
test('outside marketplace availability returns price, distance and time without inferring vehicle',async()=>{
 const r=await quoteIfoodShippingTest(base,{now:()=>time,fetcher:async(url,o)=>{
  const u=new URL(url);assert.equal(u.origin,'https://merchant-api.ifood.com.br');assert.equal(u.pathname,'/shipping/v1.0/merchants/'+base.merchantId+'/deliveryAvailabilities');assert.equal(u.searchParams.get('latitude'),'-22.7');assert.equal(u.searchParams.get('longitude'),'-43.4');assert.equal(o.method,'GET');return Response.json(body);
 }});
 assert.deepEqual(r.quotes,[]);assert.equal(r.informational.length,1);const q=r.informational[0];
 assert.equal(q.feeCents,799);assert.equal(q.distanceMeters,3000);assert.equal(q.durationMinMinutes,20);assert.equal(q.durationMaxMinutes,30);assert.equal(q.vehicle,'provider_assigned');assert.equal(q.vehicleVerified,false);assert.equal(q.serviceVerified,true);assert.equal(q.contractible,false);
});
test('iFood quotation uses general 7 km limit regardless of vehicle',async()=>{
 for(const distance of [3001,7000,7001]){
  const r=await quoteIfoodShippingTest(base,{now:()=>time,fetcher:async()=>Response.json({...body,distance})});
  assert.equal(r.informational.length,distance<=7000?1:0);
 }
});
test('no production requests or unverified contexts; invalid fees and dates rejected',async()=>{
 let calls=0;for(const change of [{environment:'production'},{shippingAuthorized:false},{marketplaceManaged:true}]){
  await assert.rejects(quoteIfoodShippingTest({...base,...change},{fetcher:async()=>{calls++}}),/unverified_context/);
 }assert.equal(calls,0);
 for(const change of [{quote:{netValue:7.999}},{expirationAt:body.createdAt},{distance:0}]){
  await assert.rejects(quoteIfoodShippingTest(base,{now:()=>time,fetcher:async()=>Response.json({...body,...change})}),/invalid_response/);
 }
});
