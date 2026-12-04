import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createPitaccoDeliveryAdapters} from '../supabase/functions/_shared/integration-delivery-adapters.mjs';
import {createDeliveryQuoteHub} from '../supabase/functions/_shared/integration-delivery-hub.mjs';
import {createDeliveryHubPersistence} from '../supabase/functions/_shared/integration-delivery-hub-persistence.mjs';
const id=n=>'cf200000-0000-0000-0000-'+String(n).padStart(12,'0'),time=1775000000000,storeId=id(1),orderId=id(2);
const x={storeId,environment:'sandbox',provider:'ifood-shipping',accountReference:id(3),credentialRevision:1,connectionRevision:1,releaseRevision:1,enabled:true,credentialsVerified:true,quoteAuthorized:true};
const c={storeId,orderId,actorId:id(4),sessionId:id(5),environment:'sandbox',authorized:true,bindingVerified:true,routeVerified:true,deliveryEligible:true,marketplaceManaged:false,routeRevision:1,routeMeters:null,distanceSource:'partner',basisFingerprint:'a'.repeat(64),orderFingerprint:'b'.repeat(64),externalOrderId:orderId,dropoff:{lat:-22.7,lng:-43.4},connections:[x]};
function setup({distance=7000,production=false,changed=false,revoked=false}={}){
 const calls=[];let reads=0;
 const ctx=production?{...c,environment:'production',connections:[{...x,environment:'production'}]}:c;
 const factory=createPitaccoDeliveryAdapters({now:()=>time,loadIfoodShipping:async(b,a)=>({...b,merchantId:a.accountReference,credentialRevision:a.credentialRevision,connectionRevision:a.connectionRevision,releaseRevision:a.releaseRevision,environmentVerified:true,testFixture:true,shippingAuthorized:true,accessToken:'fixture-token',...(changed?{basisFingerprint:'c'.repeat(64)}:{})}),fetcher:async(url,o)=>{
  calls.push('provider');assert.equal(o.method,'GET');assert.ok(url.includes('/deliveryAvailabilities?'));return Response.json({id:id(6),createdAt:new Date(time).toISOString(),expirationAt:new Date(time+300000).toISOString(),distance,quote:{netValue:7.99},deliveryTime:{min:1200,max:1800}});
 }});
 const persist=createDeliveryHubPersistence(async(name,p)=>{
  calls.push('persist');assert.equal(name,'pitacco_delivery_hub_partner_quote_record');assert.equal(p.p_quotes[0].vehicle,'provider_assigned');assert.equal(p.p_quotes[0].vehicleVerified,false);assert.equal(p.p_quotes[0].serviceVerified,true);assert.equal(p.p_quotes[0].distanceMeters,distance);assert.ok(!JSON.stringify(p).includes('fixture-token'));return [{quoteId:id(7)}];
 });
 return {calls,run:createDeliveryQuoteHub({factory,resolveContext:async()=>{reads++;return revoked&&reads>1?{...ctx,connections:[]}:ctx},persistQuotes:persist,now:()=>time}),request:{storeId,orderId,environment:ctx.environment}};
}
test('iFood single sandbox estimate can be compared without bike or motorcycle choice',async()=>{
 const f=setup(),r=await f.run(f.request);assert.deepEqual(f.calls,['provider','persist']);assert.equal(r.quotes.length,1);assert.equal(r.quotes[0].quoteId,id(7));assert.equal(r.quotes[0].feeCents,799);assert.equal(r.quotes[0].vehicle,'provider_assigned');assert.equal(r.quotes[0].contractible,false);assert.equal(r.quotes[0].durationMinMinutes,20);assert.equal(r.quotes[0].durationMaxMinutes,30);
});
test('outside distance, disabled production, changed basis and revoked connection do not persist',async()=>{
 for(const [cfg,calls] of [[{distance:7001},['provider']],[{production:true},[]],[{changed:true},[]],[{revoked:true},['provider']]]){
  const f=setup(cfg),r=await f.run(f.request);assert.deepEqual(r.quotes,[]);assert.deepEqual(f.calls,calls);
 }
});
