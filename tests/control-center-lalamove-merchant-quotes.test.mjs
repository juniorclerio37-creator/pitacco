import {test} from 'node:test';
import assert from 'node:assert/strict';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {quoteMerchantLalamoveModes} from '../supabase/functions/_shared/integration-lalamove-merchant-quotes.mjs';
const time=1775000000000,now=()=>time,fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'};
const fingerprint=await lalamoveAccountFingerprint(fields.api_key,'sandbox');
const base={storeId:'f1000000-0000-0000-0000-000000000001',orderId:'f2000000-0000-0000-0000-000000000001',externalOrderId:'fixture',environment:'sandbox',bindingVerified:true,quoteAuthorized:true,routeVerified:true,cityVerified:true,credentialRevision:1,routeRevision:2,cityCode:'BR RIO',routeMeters:2800,accountFingerprint:fingerprint,fields,pickup:{address:'Synthetic pickup',lat:-22.9,lng:-43.2},dropoff:{address:'Synthetic dropoff',lat:-22.91,lng:-43.21}};
const service=(vehicle,serviceType)=>({vehicle,serviceType,cityCode:base.cityCode,credentialRevision:1,environment:'sandbox',accountFingerprint:fingerprint,serviceVerified:true});
const mappings=[service('moto','MOTORCYCLE'),service('bike','FIXTURE_BICYCLE')];
function fixture({keys=['MOTORCYCLE','FIXTURE_BICYCLE'],distance='2800',failBike=false}={}){
 const calls=[];
 const fetcher=async(url,o)=>{
  calls.push({url,method:o.method});
  assert.ok(String(url).startsWith('https://rest.sandbox.lalamove.com/v3/'));
  if(String(url).endsWith('/cities'))return Response.json({data:[{locode:'BR RIO',name:'Fixture city',services:keys.map(key=>({key}))}]});
  assert.ok(String(url).endsWith('/quotations'));const p=JSON.parse(o.body).data;assert.equal(p.stops.length,2);
  if(failBike&&p.serviceType==='FIXTURE_BICYCLE')return Response.json({message:'unavailable'},{status:422});
  return Response.json({data:{quotationId:'quote_'+p.serviceType,serviceType:p.serviceType,expiresAt:new Date(time+300000).toISOString(),priceBreakdown:{total:p.serviceType==='MOTORCYCLE'?'9.90':'7.50',currency:'BRL'},distance:{value:distance,unit:'m'},stops:[{stopId:'pickup1'},{stopId:'dropoff2'}]}},{status:201});
 };
 return {calls,fetcher};
}
test('Read-only Lalamove quote discovers services using merchant credentials, returns independent bound quotes',async()=>{
 const f=fixture(),r=await quoteMerchantLalamoveModes({...base,serviceMappings:mappings},{...f,now});
 assert.equal(f.calls.length,3);assert.deepEqual(r.quotes.map(q=>[q.vehicle,q.feeCents]),[['moto',990],['bike',750]]);
 assert.ok(r.quotes.every(q=>q.storeId===base.storeId&&q.routeRevision===2&&q.credentialRevision===1&&q.vehicleVerified&&q.durationMinutes===null));
 assert.ok(!JSON.stringify(r).includes(fields.api_secret));
});
test('Motorcycle only when bicycle missing, rejected, or beyond 3km',async()=>{
 for(const cfg of [{keys:['MOTORCYCLE']},{failBike:true},{distance:'3001'}]){
  const r=await quoteMerchantLalamoveModes({...base,serviceMappings:mappings},{...fixture(cfg),now});assert.deepEqual(r.quotes.map(q=>q.vehicle),['moto']);
 }
 const f=fixture();const r=await quoteMerchantLalamoveModes({...base,routeMeters:3001,serviceMappings:mappings},{...f,now});assert.deepEqual(r.quotes.map(q=>q.vehicle),['moto']);assert.equal(f.calls.length,2);
});
test('No quote from another account, wrong revision, ambiguous mappings or unsupported route',async()=>{
 const f=fixture();await assert.rejects(quoteMerchantLalamoveModes({...base,accountFingerprint:'wrong',serviceMappings:mappings},{...f,now}),/account_mismatch/);
 assert.equal(f.calls.length,0);
 assert.equal((await quoteMerchantLalamoveModes({...base,routeMeters:7001,serviceMappings:mappings},{...f,now})).reason,'route_outside_policy');
 assert.equal(f.calls.length,0);
 const r=await quoteMerchantLalamoveModes({...base,serviceMappings:[{...mappings[0],credentialRevision:2},service('bike','MOTORCYCLE'),service('moto','MOTORCYCLE')]},{...f,now});assert.equal(r.reason,'no_verified_service');assert.equal(f.calls.length,1);
});

test('without external routing, use each Lalamove quote distance and reject unknown or excessive distance',async()=>{
 const c={...base,routeMeters:null,distanceSource:'partner',serviceMappings:mappings};
 for(const [distance,expected] of [['3000',['moto','bike']],['3001',['moto']],['7000',['moto']],['7001',[]],['unknown',[]]]){
  const r=await quoteMerchantLalamoveModes(c,{...fixture({distance}),now});assert.deepEqual(r.quotes.map(q=>q.vehicle),expected);
 }
});
