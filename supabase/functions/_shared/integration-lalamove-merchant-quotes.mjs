// Server-side merchant-specific quotation flow. No order placement or wallet charge.
// Provider keys are opaque: map them only after city/service verification.
import {probeMerchantLalamove,lalamoveSignedRequest,lalamoveAccountFingerprint} from './integration-lalamove-merchant.mjs';
import {eligiblePartnerVehicles,partnerQuoteVehicleAllowed,planPartnerModalQuotes} from './integration-delivery-modal-policy.mjs';
import {decimalBRLCents} from './integration-partner-quotes.mjs';
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const safeAddress=v=>typeof v==='string'&&v.trim().length>0&&v.length<=400&&!/[\u0000-\u001f\u007f]/.test(v);
function stop(s){
 if(!s||!safeAddress(s.address)||!Number.isFinite(s.lat)||Math.abs(s.lat)>90||!Number.isFinite(s.lng)||Math.abs(s.lng)>180)throw Error('invalid_address');
 return {coordinates:{lat:String(s.lat),lng:String(s.lng)},address:s.address};
}
function assertContext(c){
 if(!c||!uuid.test(c.storeId||'')||!uuid.test(c.orderId||'')||!['production','sandbox'].includes(c.environment)||c.bindingVerified!==true||c.quoteAuthorized!==true||c.routeVerified!==true||c.cityVerified!==true||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||!Number.isSafeInteger(c.routeRevision)||c.routeRevision<1||typeof c.cityCode!=='string'||!/^BR[ _][A-Z0-9]{2,8}$/.test(c.cityCode)||!id(c.externalOrderId)||!(Number.isSafeInteger(c.routeMeters)||c.distanceSource==='partner'&&c.routeMeters===null)||!Array.isArray(c.serviceMappings))throw Error('unverified_context');
}
export async function quoteMerchantLalamoveModes(c,{fetcher=fetch,now=Date.now}={}){
 assertContext(c);
 if(c.distanceSource!=='partner'&&!eligiblePartnerVehicles(c.routeMeters).length)return {quotes:[],unavailable:[],reason:'route_outside_policy'};
 const stops=[stop(c.pickup),stop(c.dropoff)];
 if(await lalamoveAccountFingerprint(c.fields?.api_key,c.environment)!==c.accountFingerprint)throw Error('account_mismatch');
 // Discover the actual city configuration using this merchant's credentials.
 const discovered=await probeMerchantLalamove(c.fields,c.environment,{fetcher,now});
 const city=discovered.cities.find(x=>x.locode===c.cityCode);
 if(!city)return {quotes:[],unavailable:[],reason:'city_unavailable'};
 const services=c.serviceMappings.filter(s=>s?.cityCode===c.cityCode&&s.credentialRevision===c.credentialRevision&&s.environment===c.environment&&s.accountFingerprint===c.accountFingerprint&&s.serviceVerified===true&&city.serviceTypes.includes(s.serviceType)).map(s=>({provider:'lalamove',authorized:true,serviceVerified:true,vehicle:s.vehicle,serviceType:s.serviceType}));
 // Avoid ambiguous mappings (same provider service cannot represent both vehicles).
 const safe=services.filter(s=>!services.some(other=>other.serviceType===s.serviceType&&other.vehicle!==s.vehicle));
 const plan=planPartnerModalQuotes(c.routeMeters,safe,c.distanceSource);
 if(!plan.length)return {quotes:[],unavailable:[],reason:'no_verified_service'};
 const results=await Promise.all(plan.slice(0,8).map(async s=>{
  try{
   const createdAt=now();
   const response=await lalamoveSignedRequest(c.fields,c.environment,'POST','/v3/quotations',{data:{serviceType:s.serviceType,language:'pt_BR',stops}},{fetcher,now});
   if(!response.ok)return {unavailable:{vehicle:s.vehicle,reason:'quotation_unavailable'}};
   const d=(await response.json())?.data,providerExpiresAt=Date.parse(d?.expiresAt),expiresAt=Math.min(providerExpiresAt,createdAt+300000);
   const distanceMeters=d?.distance?.unit==='m'&&typeof d.distance.value==='string'&&/^\d{1,9}$/.test(d.distance.value)?Number(d.distance.value):null;
   if(!id(d?.quotationId)||d.serviceType!==s.serviceType||d.priceBreakdown?.currency!=='BRL'||!Number.isFinite(expiresAt)||expiresAt<=now()||expiresAt<=createdAt||expiresAt-createdAt>300000||!Array.isArray(d.stops)||d.stops.length!==2||!d.stops.every(x=>id(x.stopId))||d.stops[0].stopId===d.stops[1].stopId||distanceMeters===null)throw Error('invalid_response');
   const quote={provider:'lalamove',storeId:c.storeId,orderId:c.orderId,externalOrderId:c.externalOrderId,environment:c.environment,accountFingerprint:c.accountFingerprint,credentialRevision:c.credentialRevision,routeRevision:c.routeRevision,estimateId:d.quotationId,serviceType:s.serviceType,vehicle:s.vehicle,vehicleVerified:true,currency:'BRL',feeCents:decimalBRLCents(d.priceBreakdown.total),createdAt,expiresAt,distanceMeters,durationMinutes:null,stopIds:d.stops.map(x=>x.stopId)};
   return partnerQuoteVehicleAllowed(quote,c.routeMeters,c.distanceSource)?{quote}:{unavailable:{vehicle:s.vehicle,reason:'distance_outside_policy'}};
  }catch{return {unavailable:{vehicle:s.vehicle,reason:'quotation_unconfirmed'}}}
 }));
 return {quotes:results.flatMap(r=>r.quote?[r.quote]:[]),unavailable:results.flatMap(r=>r.unavailable?[r.unavailable]:[]),reason:null};
}
