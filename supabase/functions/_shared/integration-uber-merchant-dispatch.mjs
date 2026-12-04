// Staged Uber Direct Robo Courier sender: only approved synthetic fixtures.
// No browser entrypoint, automatic retry, or production dispatch.
// https://developer.uber.com/docs/deliveries/get-started
// https://developer.uber.com/docs/deliveries/guides/robocourier
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const quoteId=v=>typeof v==='string'&&/^dqt_[A-Za-z0-9_-]{1,156}$/.test(v);
const deliveryId=v=>typeof v==='string'&&/^del_[A-Za-z0-9_-]{1,156}$/.test(v);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const clean=(v,max)=>typeof v==='string'&&v.length>0&&v.length<=max&&v.trim()===v&&!/[\u0000-\u001f\u007f]/.test(v);
const phone=v=>typeof v==='string'&&/^\+55\d{10,11}$/.test(v);
function address(raw){
 if(typeof raw!=='string'||raw.length>1500)throw Error('invalid_fixture');
 let a;try{a=JSON.parse(raw)}catch{throw Error('invalid_fixture')}
 if(!a||Object.keys(a).sort().join(',')!=='city,country,state,street_address,zip_code'||a.country!=='BR'||!Array.isArray(a.street_address)||a.street_address.length<1||a.street_address.length>2||!a.street_address.every(v=>clean(v,300))||!clean(a.city,120)||!/^[A-Z]{2}$/.test(a.state)||!/^\d{5}-?\d{3}$/.test(a.zip_code))throw Error('invalid_fixture');
 return raw; // Preserve exactly the representation sent with Create Quote.
}
function context(c,t){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.syntheticFixtureVerified!==true||c.bindingVerified!==true||c.vehicleVerified!==true||!uuid(c.reservationId)||!uuid(c.storeId)||!uuid(c.orderId)||!uuid(c.customerId)||!quoteId(c.estimateId)||!id(c.externalOrderId)||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||!Number.isSafeInteger(c.feeCents)||c.feeCents<0||!Number.isSafeInteger(c.createdAt)||c.createdAt>t||!Number.isSafeInteger(c.expiresAt)||c.expiresAt<=t+2000||c.expiresAt>c.createdAt+900000||!['bike','moto'].includes(c.vehicle)||!Number.isSafeInteger(c.routeMeters)||c.routeMeters<1||c.routeMeters>(c.vehicle==='bike'?3000:7000)||!clean(c.sender?.name,100)||!phone(c.sender?.phone)||!clean(c.recipient?.name,100)||!phone(c.recipient?.phone))throw Error('unverified_context');
}
export function buildUberSyntheticDispatch(c,now=Date.now){
 context(c,now());
 return {quote_id:c.estimateId,pickup_address:address(c.pickupAddress),dropoff_address:address(c.dropoffAddress),pickup_name:c.sender.name,pickup_phone_number:c.sender.phone,dropoff_name:c.recipient.name,dropoff_phone_number:c.recipient.phone,manifest_items:[{name:'Pitacco synthetic test package',quantity:1,size:'small'}],external_id:c.externalOrderId,idempotency_key:c.reservationId,test_specifications:{robo_courier_specification:{mode:'auto'}}};
}
export async function uberSyntheticRequestFingerprint(body){
 // The fixture is approved before reservation generates its UUID.
 // The idempotency key is independently bound to that exact reservation.
 const {idempotency_key,...approvedPayload}=body;
 if(!uuid(idempotency_key))throw Error('invalid_fixture');
 const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(approvedPayload)));
 return [...new Uint8Array(digest)].map(x=>x.toString(16).padStart(2,'0')).join('');
}
export async function dispatchMerchantUberSandbox(c,{rpc,tokenManager,fetcher=fetch,now=Date.now}={}){
 if(typeof rpc!=='function'||typeof tokenManager?.get!=='function')throw Error('unverified_context');
 const body=buildUberSyntheticDispatch(c,now),fingerprint=await uberSyntheticRequestFingerprint(body);
 const token=await tokenManager.get(),s=token?.scope;
 if(s?.provider!=='uber-direct'||s.environment!=='sandbox'||s.storeId!==c.storeId||s.revision!==c.credentialRevision||typeof token.accessToken!=='string'||!token.accessToken||/\s/.test(token.accessToken)||!Number.isSafeInteger(token.expiresAt)||token.expiresAt<=now()+10000)throw Error('unverified_token');
 context(c,now());
 const p=await rpc('pitacco_delivery_hub_sandbox_begin',{p_reservation:c.reservationId,p_contact_fingerprint:fingerprint});
 if(p?.state!=='sending'||!uuid(p.permitId)||p.provider!=='uber-direct'||p.environment!=='sandbox'||p.reservationId!==c.reservationId||p.storeId!==c.storeId||p.orderId!==c.orderId||p.accountReference!==c.customerId||!/^[0-9a-f]{64}$/.test(s.clientFingerprint||'')||p.clientFingerprint!==s.clientFingerprint||p.credentialRevision!==c.credentialRevision||p.estimateId!==c.estimateId||p.feeCents!==c.feeCents||p.createdAt!==c.createdAt||p.expiresAt!==c.expiresAt||p.externalOrderId!==c.externalOrderId||p.contactFingerprint!==fingerprint||p.vehicle!==c.vehicle||p.routeMeters!==c.routeMeters)throw Error('reservation_mismatch');
 let reference=null,confirmed=false;
 try{
  context(c,now());
  const r=await fetcher('https://api.uber.com/v1/customers/'+c.customerId+'/deliveries',{method:'POST',headers:{authorization:'Bearer '+token.accessToken,'content-type':'application/json',accept:'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(10000)});
  if(r.ok){
   const d=await r.json();
   if(deliveryId(d?.id)&&d.quote_id===c.estimateId&&d.external_id===c.externalOrderId){
    reference=d.id;confirmed=d.kind==='delivery'&&d.live_mode===false&&String(d.currency).toUpperCase()==='BRL'&&d.fee===c.feeCents;
   }
  }else if(r.status===401&&typeof tokenManager.invalidate==='function'){try{await tokenManager.invalidate(token)}catch{/* do not retry paid operations */}}
 }catch{/* response or price ambiguous: retain lock */}
 const state=confirmed?'submitted':'uncertain';
 const result=await rpc('pitacco_delivery_hub_sandbox_finish',{p_reservation:c.reservationId,p_permit:p.permitId,p_reference:reference,p_state:state});
 if(result?.state!==state)throw Error('dispatch_persistence_unconfirmed');
 return {state};
}
