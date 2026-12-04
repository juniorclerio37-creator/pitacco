// Sandbox-only quote adapters. Official references:
// https://developer.uber.com/docs/deliveries/get-started
// https://developer.uber.com/docs/deliveries/guides/authentication
// https://developers.lalamove.com/ (Authentication, Get Quotation).
// These functions require a trusted server-side verified fixture context; no public proxy.
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const safe=(v,max=300)=>typeof v==='string'&&v.trim().length>0&&v.length<=max&&!/[\u0000-\u001f\u007f]/.test(v);
function context(c){if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.testFixture!==true||!id(c.externalOrderId))throw Error('unverified_context')}
async function request(url,options,fetcher){
 let r;try{r=await fetcher(url,{...options,redirect:'error',signal:AbortSignal.timeout(8000)})}catch{throw Error('provider_unavailable')}
 if(!r.ok)throw Error(r.status===401||r.status===403?'authentication_rejected':'provider_unavailable');
 try{return await r.json()}catch{throw Error('invalid_response')}
}
export async function getUberDirectTestToken(c,{fetcher=fetch,now=Date.now}={}){
 context(c);
 if(!uuid.test(c.customerId||'')||!safe(c.clientId,256)||!safe(c.clientSecret,1024))throw Error('invalid_credentials');
 const data=await request('https://auth.uber.com/oauth/v2/token',{method:'POST',headers:{'content-type':'application/x-www-form-urlencoded'},body:new URLSearchParams({client_id:c.clientId,client_secret:c.clientSecret,grant_type:'client_credentials',scope:'eats.deliveries'}).toString()},fetcher);
 if(!safe(data?.access_token,8192)||/\s/.test(data.access_token)||String(data.token_type).toLowerCase()!=='bearer'||!Number.isSafeInteger(data.expires_in)||data.expires_in<1||data.expires_in>2678400||!String(data.scope||'').split(' ').includes('eats.deliveries'))throw Error('invalid_response');
 return {accessToken:data.access_token,expiresAt:now()+data.expires_in*1000};
}
function uberAddress(a){
 if(!a||!safe(a.street)||!safe(a.city,120)||!safe(a.state,2)||!/^\d{5}-?\d{3}$/.test(a.cep||''))throw Error('invalid_address');
 return JSON.stringify({street_address:[a.street],city:a.city,state:a.state,zip_code:a.cep,country:'BR'});
}
export async function quoteUberDirect(c,{fetcher=fetch,now=Date.now}={}){
 context(c);
 if(!uuid.test(c.customerId||'')||!safe(c.accessToken,8192)||/\s/.test(c.accessToken))throw Error('invalid_credentials');
 const d=await request('https://api.uber.com/v1/customers/'+c.customerId+'/delivery_quotes',{method:'POST',headers:{authorization:'Bearer '+c.accessToken,'content-type':'application/json'},body:JSON.stringify({pickup_address:uberAddress(c.pickup),dropoff_address:uberAddress(c.dropoff)})},fetcher);
 const createdAt=Date.parse(d?.created),expiresAt=Date.parse(d?.expires),t=now();
 if(d?.kind!=='delivery_quote'||!id(d.id)||String(d.currency).toUpperCase()!=='BRL'||!Number.isSafeInteger(d.fee)||d.fee<0||!Number.isSafeInteger(d.duration)||d.duration<0||!Number.isFinite(createdAt)||!Number.isFinite(expiresAt)||createdAt>t+60000||expiresAt<=t||expiresAt<=createdAt||expiresAt-createdAt>86400000)throw Error('invalid_response');
 return {provider:'uber-direct',environment:'sandbox',externalOrderId:c.externalOrderId,estimateId:d.id,currency:'BRL',feeCents:d.fee,createdAt,expiresAt,durationMinutes:d.duration,distanceMeters:null,vehicle:null};
}
function lalamoveStop(a){
 if(!a||!safe(a.address,400)||!Number.isFinite(a.lat)||Math.abs(a.lat)>90||!Number.isFinite(a.lng)||Math.abs(a.lng)>180)throw Error('invalid_address');
 return {coordinates:{lat:String(a.lat),lng:String(a.lng)},address:a.address};
}
export async function lalamoveTestSignature({secret,time,body}){
 if(!safe(secret,1024)||!secret.startsWith('sk_test')||!Number.isSafeInteger(time)||typeof body!=='string')throw Error('invalid_credentials');
 const enc=new TextEncoder(),key=await crypto.subtle.importKey('raw',enc.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const signed=await crypto.subtle.sign('HMAC',key,enc.encode(time+'\r\nPOST\r\n/v3/quotations\r\n\r\n'+body));
 return [...new Uint8Array(signed)].map(x=>x.toString(16).padStart(2,'0')).join('');
}
export function decimalBRLCents(value){
 if(typeof value!=='string'||!/^\d{1,8}(?:\.\d{1,2})?$/.test(value))throw Error('invalid_response');
 const [whole,fraction='']=value.split('.');
 return Number(whole)*100+Number(fraction.padEnd(2,'0'));
}
export async function quoteLalamove(c,{fetcher=fetch,now=Date.now}={}){
 context(c);
 if(!safe(c.apiKey,256)||!c.apiKey.startsWith('pk_test')||c.serviceTypeVerified!==true||!safe(c.serviceType,80)||!/^[A-Z0-9_]+$/.test(c.serviceType))throw Error('invalid_credentials');
 const body=JSON.stringify({data:{serviceType:c.serviceType,language:'pt_BR',stops:[lalamoveStop(c.pickup),lalamoveStop(c.dropoff)]}}),createdAt=now();
 const signature=await lalamoveTestSignature({secret:c.apiSecret,time:createdAt,body});
 const r=await request('https://rest.sandbox.lalamove.com/v3/quotations',{method:'POST',headers:{Authorization:'hmac '+c.apiKey+':'+createdAt+':'+signature,Market:'BR','Request-ID':crypto.randomUUID(),'Content-Type':'application/json'},body},fetcher);
 const d=r?.data,expiresAt=Date.parse(d?.expiresAt),t=now();
 if(!id(d?.quotationId)||d.serviceType!==c.serviceType||d.priceBreakdown?.currency!=='BRL'||!Number.isFinite(expiresAt)||expiresAt<=t||expiresAt<=createdAt||expiresAt-createdAt>86400000||!Array.isArray(d.stops)||d.stops.length!==2||!d.stops.every(s=>id(s.stopId)))throw Error('invalid_response');
 const distance=d.distance?.unit==='m'&&typeof d.distance.value==='string'&&/^\d{1,9}$/.test(d.distance.value)?Number(d.distance.value):null;
 // No ETA in the documented quotation response: never invent one.
 return {provider:'lalamove',environment:'sandbox',externalOrderId:c.externalOrderId,estimateId:d.quotationId,currency:'BRL',feeCents:decimalBRLCents(d.priceBreakdown.total),createdAt,expiresAt,durationMinutes:null,distanceMeters:distance,vehicle:null,stopIds:d.stops.map(s=>s.stopId)};
}
