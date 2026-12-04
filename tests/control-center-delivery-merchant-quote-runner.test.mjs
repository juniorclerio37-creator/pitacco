import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {createMerchantQuoteRunner} from '../supabase/functions/_shared/integration-delivery-merchant-quote-runner.mjs';
const id=n=>'cc100000-0000-0000-0000-'+String(n).padStart(12,'0');
const request={storeId:id(1),orderId:id(2),actorId:id(3),sessionId:id(4)},time=1775000000000,keyId='test-v1',masterKey=crypto.getRandomValues(new Uint8Array(32));
const fields={api_key:'pk_prod_fixture',api_secret:'sk_prod_fixture'},accountReference=await lalamoveAccountFingerprint(fields.api_key,'production');
const envelope=await sealCredentials(fields,{provider:'lalamove',environment:'production',storeId:request.storeId,revision:1},keyId,masterKey);
const basis={storeId:request.storeId,orderId:request.orderId,orderFingerprint:'a'.repeat(64),basisFingerprint:'b'.repeat(64),origin:{address:'Synthetic pickup',lat:-22.7,lng:-43.4},destination:{address:'Synthetic dropoff',lat:-22.71,lng:-43.41}};
const record={basis,accountReference,credentialRevision:1,connectionRevision:2,releaseRevision:3,cityCode:'BR RIO',envelope,serviceMappings:['bike','moto'].map(vehicle=>({cityCode:'BR RIO',serviceType:vehicle==='bike'?'BIKE_FIXTURE':'MOTORCYCLE',vehicle,environment:'production',credentialRevision:1,accountFingerprint:accountReference,serviceVerified:true}))};
function fixture({disabled=false,limited=false,changed=false}={}){
 const calls=[];let reads=0;
 const run=createMerchantQuoteRunner({keyId,masterKey,now:()=>time,rpc:async(name,p)=>{
  calls.push(name);
  if(name==='pitacco_delivery_hub_lalamove_quote_context'){reads++;assert.equal(p.p_session,request.sessionId);return disabled?null:changed&&reads>1?{...record,serviceMappings:record.serviceMappings.slice(1)}:record}
  if(name==='pitacco_service_delivery_quote_limit')return !limited;
  assert.equal(name,'pitacco_delivery_hub_partner_quote_record');assert.equal(p.p_basis,basis.basisFingerprint);assert.equal(p.p_actor,request.actorId);assert.equal(p.p_quotes.length,1);assert.equal(p.p_quotes[0].distanceMeters,3001);assert.equal(p.p_quotes[0].vehicle,'moto');assert.ok(!JSON.stringify(p).includes(fields.api_secret));return [{quoteId:id(5)}];
 },fetcher:async(url,o)=>{
  assert.ok(String(url).startsWith('https://rest.lalamove.com/v3/'));calls.push(String(url).split('/v3/')[1]);
  if(String(url).endsWith('/cities'))return Response.json({data:[{locode:'BR RIO',name:'Fixture city',services:[{key:'BIKE_FIXTURE'},{key:'MOTORCYCLE'}]}]});
  assert.equal(o.method,'POST');assert.ok(String(url).endsWith('/quotations'));
  const d=JSON.parse(o.body).data;
  return Response.json({data:{quotationId:'fixture_'+d.serviceType,serviceType:d.serviceType,expiresAt:new Date(time+300000).toISOString(),priceBreakdown:{currency:'BRL',total:'9.90'},distance:{unit:'m',value:'3001'},stops:[{stopId:'pickup1'},{stopId:'dropoff2'}]}});
 }});
 return {run,calls};
}
test('merchant quote runner calls only provider quote endpoints and persists permitted measured distance',async()=>{
 const f=fixture(),r=await f.run(request);
 assert.equal(r.quotes.length,1);assert.equal(r.quotes[0].quoteId,id(5));assert.equal(r.quotes[0].distanceMeters,3001);assert.equal(r.quotes[0].feeCents,990);assert.ok(!JSON.stringify(r).includes(fields.api_key));
 assert.equal(f.calls.filter(x=>x==='quotations').length,2);
});
test('disabled connection, rate limit or changed service mapping fails closed',async()=>{
 const f=fixture({disabled:true});assert.equal((await f.run(request)).reason,'no_verified_connection');assert.equal(f.calls.length,1);
 const g=fixture({limited:true});await assert.rejects(g.run(request),/quote_rate_limited/);assert.ok(!g.calls.includes('cities'));
 const h=fixture({changed:true});await assert.rejects(h.run(request),/quote_context_changed/);assert.ok(!h.calls.includes('pitacco_delivery_hub_partner_quote_record'));
});
