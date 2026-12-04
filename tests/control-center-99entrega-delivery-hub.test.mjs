import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createPitaccoDeliveryAdapters} from '../supabase/functions/_shared/integration-delivery-adapters.mjs';
import {createDeliveryQuoteHub} from '../supabase/functions/_shared/integration-delivery-hub.mjs';
import {createDeliveryHubPersistence} from '../supabase/functions/_shared/integration-delivery-hub-persistence.mjs';
const id=n=>'ce100000-0000-0000-0000-'+String(n).padStart(12,'0'),time=1775000000000,storeId=id(1),orderId=id(2);
const address={street:'Rua Sintética',number:'1',neighborhood:'Bairro teste',city:'Nova Iguaçu',state:'RJ',cep:'26000-000'};
const connection={storeId,environment:'sandbox',provider:'99entrega',accountReference:'fixture_99',credentialRevision:1,connectionRevision:1,releaseRevision:1,enabled:true,credentialsVerified:true,quoteAuthorized:true};
const context={storeId,orderId,actorId:id(3),sessionId:id(4),environment:'sandbox',authorized:true,bindingVerified:true,routeVerified:true,deliveryEligible:true,marketplaceManaged:false,routeRevision:1,routeMeters:null,distanceSource:'partner',basisFingerprint:'a'.repeat(64),orderFingerprint:'b'.repeat(64),externalOrderId:orderId,connections:[connection]};
function fixture({distance=7000,changed=false,production=false,unverified=false}={}){
 const calls=[];const c=production?{...context,environment:'production',connections:[{...connection,environment:'production'}]}:context;
 const factory=createPitaccoDeliveryAdapters({now:()=>time,load99Entrega:async(b,x)=>({...b,accountReference:x.accountReference,credentialRevision:x.credentialRevision,environmentVerified:true,testFixture:true,motoServiceVerified:!unverified,postalKey:'CEP',accessToken:'fixture-token',pickup:address,dropoff:address,...(changed?{basisFingerprint:'c'.repeat(64)}:{})}),fetcher:async(url,o)=>{
  calls.push('provider');assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/estimate');assert.equal(JSON.parse(o.body).vehicle_type,'entrega_moto');assert.equal(o.method,'POST');
  return Response.json({errno:0,data:{id:'estimate_fixture',fee:800,currency:'BRL',created_time:time/1000,expires_time:time/1000+300,delivery_distance:distance,delivery_duration:20}});
 }});
 const persist=createDeliveryHubPersistence(async(name,p)=>{
  calls.push('persist');assert.equal(name,'pitacco_delivery_hub_partner_quote_record');assert.equal(p.p_basis,c.basisFingerprint);assert.equal(p.p_quotes[0].distanceMeters,distance);assert.equal(p.p_quotes[0].vehicle,'moto');assert.equal(p.p_quotes[0].provider,'99entrega');assert.ok(!JSON.stringify(p).includes('fixture-token'));return [{quoteId:id(5)}];
 });
 return {calls,run:createDeliveryQuoteHub({factory,resolveContext:async()=>c,persistQuotes:persist,now:()=>time}),request:{storeId,orderId,environment:c.environment}};
}
test('99Entrega sandbox quote integrates with hub using its own distance and exact merchant context',async()=>{
 const f=fixture(),r=await f.run(f.request);
 assert.deepEqual(f.calls,['provider','persist']);assert.equal(r.quotes.length,1);assert.equal(r.quotes[0].quoteId,id(5));assert.equal(r.quotes[0].distanceMeters,7000);assert.equal(r.quotes[0].feeCents,800);
});
test('99Entrega beyond 7 km and zero distance never become selectable',async()=>{
 for(const distance of [7001,0]){const f=fixture({distance}),r=await f.run(f.request);assert.deepEqual(r.quotes,[]);assert.deepEqual(f.calls,['provider'])}
});
test('99Entrega production, changed endpoint basis or unverified vehicle cannot call provider',async()=>{
 for(const cfg of [{production:true},{changed:true},{unverified:true}]){const f=fixture(cfg),r=await f.run(f.request);assert.deepEqual(r.quotes,[]);assert.deepEqual(f.calls,[])}
});
