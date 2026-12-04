// iFood Shipping OFF PLATFORM availability only. This module is staged for
// isolated synthetic tests; it does not reuse marketplace order endpoints.
// https://developer.ifood.com.br/en-US/docs/food/guides/modules/shipping/outside
// The provider assigns its own vehicle. This sandbox estimate can be compared
// but cannot be used for dispatch; no production request is enabled.
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hash=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const rev=v=>Number.isSafeInteger(v)&&v>0;
const token=v=>typeof v==='string'&&v.length>0&&v.length<=8192&&!/[\s\u0000-\u001f\u007f]/.test(v);
const point=p=>p&&Number.isFinite(p.lat)&&p.lat>=-34&&p.lat<=6&&Number.isFinite(p.lng)&&p.lng>=-75&&p.lng<=-32;
const iso=v=>typeof v==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?Z$/.test(v)?Date.parse(v):NaN;
const cents=v=>{
 if(typeof v!=='number'||!Number.isFinite(v)||v<0||v>1000000||Math.abs(v*100-Math.round(v*100))>1e-7)throw Error('invalid_response');
 return Math.round(v*100);
};
const availabilityCodes=new Set(['BadRequest','BadRequestMerchant','DeliveryDistanceTooHigh','OffOpeningHours','OriginNotFound','ServiceAreaMismatch','HighDemand','MerchantStatusAvailability','InvalidPaymentMethods','NRELimitExceeded','UnavailableFleet','MerchantEasyDeliveryDisabled']);
export async function quoteIfoodShippingTest(c,{fetcher,now=Date.now}={}){
 // Require an injected test transport. No default live network or production
 // credentials; later activation needs a verified Shipping merchant binding.
 if(typeof fetcher!=='function'||c?.environment!=='sandbox'||c.environmentVerified!==true||c.testFixture!==true||c.shippingAuthorized!==true||c.bindingVerified!==true||c.routeVerified!==true||c.marketplaceManaged!==false||c.distanceSource!=='partner'||c.routeMeters!==null||![c.storeId,c.orderId,c.merchantId].every(uuid)||!rev(c.credentialRevision)||!rev(c.connectionRevision)||!rev(c.releaseRevision)||!rev(c.routeRevision)||!hash(c.basisFingerprint)||!hash(c.orderFingerprint)||!point(c.dropoff)||!token(c.accessToken))throw Error('unverified_context');
 const url=new URL('https://merchant-api.ifood.com.br/shipping/v1.0/merchants/'+c.merchantId+'/deliveryAvailabilities');
 url.searchParams.set('latitude',String(c.dropoff.lat));url.searchParams.set('longitude',String(c.dropoff.lng));
 let r;
 try{r=await fetcher(url.toString(),{method:'GET',headers:{authorization:'Bearer '+c.accessToken,accept:'application/json'},redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('provider_unavailable')}
 if(r.status===400){let d;try{d=await r.json()}catch{}return {quotes:[],informational:[],reason:availabilityCodes.has(d?.code)?d.code:'provider_unavailable'}}
 if(!r.ok)throw Error(r.status===401||r.status===403?'authentication_rejected':r.status===429?'rate_limited':'provider_unavailable');
 let d;try{d=await r.json()}catch{throw Error('invalid_response')}
 const createdAt=iso(d?.createdAt),expiresAt=iso(d?.expirationAt),t=now();
 const min=d?.deliveryTime?.min,max=d?.deliveryTime?.max;
 if(!uuid(d?.id)||!Number.isFinite(createdAt)||!Number.isFinite(expiresAt)||createdAt>t+60000||expiresAt<=t||expiresAt<=createdAt||expiresAt-createdAt>86400000||!Number.isSafeInteger(d.distance)||d.distance<1||!Number.isSafeInteger(min)||!Number.isSafeInteger(max)||min<0||max<min||max>86400)throw Error('invalid_response');
 const feeCents=cents(d.quote?.netValue);
 if(d.distance>7000)return {quotes:[],informational:[],reason:'distance_outside_policy'};
 // Explicitly mark provider-assigned vehicle; never claim bike/moto confirmation.
 return {quotes:[],informational:[{provider:'ifood-shipping',storeId:c.storeId,orderId:c.orderId,environment:'sandbox',estimateId:d.id,currency:'BRL',feeCents,createdAt,expiresAt,distanceMeters:d.distance,durationMinMinutes:Math.ceil(min/60),durationMaxMinutes:Math.ceil(max/60),vehicle:'provider_assigned',vehicleVerified:false,serviceVerified:true,contractible:false}],reason:'provider_assigned'};
}
