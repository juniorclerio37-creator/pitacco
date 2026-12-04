// Sandbox-only placement adapter, not a live endpoint. The trusted runtime
// must supply an isolated synthetic fixture and a durable one-use send permit.
// Reference: https://developers.lalamove.com/#place-order
import {lalamoveSignedRequest,lalamoveAccountFingerprint} from './integration-lalamove-merchant.mjs';
import {decimalBRLCents} from './integration-partner-quotes.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const digits=v=>typeof v==='string'&&/^\d{1,30}$/.test(v);
const name=v=>typeof v==='string'&&v.trim().length>0&&v.length<=100&&!/[\u0000-\u001f\u007f]/.test(v);
const phone=v=>typeof v==='string'&&/^\+55\d{10,11}$/.test(v);
function assertContext(c,t){
 if(c?.environment!=='sandbox'||c.environmentVerified!==true||c.syntheticFixtureVerified!==true||c.bindingVerified!==true||!uuid(c.reservationId)||!uuid(c.storeId)||!uuid(c.orderId)||!id(c.estimateId)||!id(c.serviceType)||!Array.isArray(c.stopIds)||c.stopIds.length!==2||!c.stopIds.every(id)||c.stopIds[0]===c.stopIds[1]||!Number.isSafeInteger(c.credentialRevision)||c.credentialRevision<1||!Number.isSafeInteger(c.feeCents)||c.feeCents<0||!Number.isSafeInteger(c.createdAt)||c.createdAt>t||!Number.isSafeInteger(c.expiresAt)||c.expiresAt<=t+2000||c.expiresAt>c.createdAt+300000||!['bike','moto'].includes(c.vehicle)||!Number.isSafeInteger(c.routeMeters)||c.routeMeters<1||c.routeMeters>(c.vehicle==='bike'?3000:7000)||!name(c.sender?.name)||!phone(c.sender?.phone)||!name(c.recipient?.name)||!phone(c.recipient?.phone))throw Error('unverified_context');
}
export async function lalamoveSyntheticContactFingerprint(c){
 const bytes=new TextEncoder().encode(JSON.stringify([c.sender.name,c.sender.phone,c.recipient.name,c.recipient.phone]));
 return [...new Uint8Array(await crypto.subtle.digest('SHA-256',bytes))].map(b=>b.toString(16).padStart(2,'0')).join('');
}
export async function dispatchMerchantLalamoveSandbox(c,{begin,finish,fetcher=fetch,now=Date.now}={}){
 assertContext(c,now());
 if(typeof begin!=='function'||typeof finish!=='function'||await lalamoveAccountFingerprint(c.fields?.api_key,'sandbox')!==c.accountFingerprint)throw Error('unverified_context');
 // Read the authoritative quotation immediately before claiming the send permit.
 const read=await lalamoveSignedRequest(c.fields,'sandbox','GET','/v3/quotations/'+c.estimateId,null,{fetcher,now});
 if(!read.ok)throw Error('quote_unconfirmed');
 const q=(await read.json())?.data;
 if(q?.quotationId!==c.estimateId||q.serviceType!==c.serviceType||q.priceBreakdown?.currency!=='BRL'||decimalBRLCents(q.priceBreakdown.total)!==c.feeCents||!Array.isArray(q.stops)||q.stops.length!==2||q.stops.some((s,i)=>s.stopId!==c.stopIds[i])||!Number.isFinite(Date.parse(q.expiresAt))||Date.parse(q.expiresAt)<=now()+2000)throw Error('quote_changed');
 assertContext(c,now());
 const contactFingerprint=await lalamoveSyntheticContactFingerprint(c);
 const permit=await begin(c.reservationId,contactFingerprint);
 if(!uuid(permit?.permitId)||permit.contactFingerprint!==contactFingerprint||permit.vehicle!==c.vehicle||permit.routeMeters!==c.routeMeters||permit?.state!=='sending'||permit.environment!=='sandbox'||permit.provider!=='lalamove'||permit.reservationId!==c.reservationId||permit.storeId!==c.storeId||permit.orderId!==c.orderId||permit.accountReference!==c.accountFingerprint||permit.credentialRevision!==c.credentialRevision||permit.estimateId!==c.estimateId||permit.feeCents!==c.feeCents||permit.expiresAt!==c.expiresAt||permit.serviceType!==c.serviceType||!Array.isArray(permit.stopIds)||permit.stopIds.length!==2||permit.stopIds.some((s,i)=>s!==c.stopIds[i]))throw Error('reservation_mismatch');
 let providerReference=null,priceMatches=false;
 try{
  assertContext(c,now());
  const body={data:{quotationId:c.estimateId,sender:{stopId:c.stopIds[0],name:c.sender.name,phone:c.sender.phone},recipients:[{stopId:c.stopIds[1],name:c.recipient.name,phone:c.recipient.phone}],metadata:{pitaccoReservation:c.reservationId}}};
  const r=await lalamoveSignedRequest(c.fields,'sandbox','POST','/v3/orders',body,{fetcher,now});
  if(r.ok){
   const d=(await r.json())?.data;
   // Keep the actual provider reference even when the returned price differs.
   // The delivery must be reconciled, never re-issued to another provider.
   if(digits(d?.orderId)&&d.quotationId===c.estimateId){providerReference=d.orderId;priceMatches=d.priceBreakdown?.currency==='BRL'&&decimalBRLCents(d.priceBreakdown.total)===c.feeCents;}
  }
 }catch{/* lost or malformed reply stays locked; never retry */}
 const state=providerReference&&priceMatches?'submitted':'uncertain';
 const result=await finish({reservationId:c.reservationId,permitId:permit.permitId,providerReference,state});
 if(result?.state!==state)throw Error('dispatch_persistence_unconfirmed');
 return {state};
}

// Production code cannot obtain a send permit through the sandbox ledger.
// Only the trusted test runner supplies the already-verified synthetic context
// and service-role RPC client; no browser invocation or arbitrary endpoint.
export async function dispatchMerchantLalamoveSandboxWithLedger(context,{rpc,fetcher=fetch,now=Date.now}={}){
 if(typeof rpc!=='function')throw Error('ledger_unavailable');
 return dispatchMerchantLalamoveSandbox(context,{
  fetcher,now,
  begin:(reservationId,contactFingerprint)=>rpc('pitacco_delivery_hub_sandbox_begin',{p_reservation:reservationId,p_contact_fingerprint:contactFingerprint}),
  finish:({reservationId,permitId,providerReference,state})=>rpc('pitacco_delivery_hub_sandbox_finish',{p_reservation:reservationId,p_permit:permitId,p_reference:providerReference,p_state:state})
 });
}
