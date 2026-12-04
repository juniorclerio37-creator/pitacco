// Read-only merchant quotation runner. No OSRM, Google, paid route engine,
// production order placement, wallet operations or browser-supplied coordinates.
import {openCredentials} from './integration-credential-crypto.mjs';
import {createDeliveryQuoteHub} from './integration-delivery-hub.mjs';
import {createPitaccoDeliveryAdapters} from './integration-delivery-adapters.mjs';
import {createDeliveryHubPersistence} from './integration-delivery-hub-persistence.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hash=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const rev=v=>Number.isSafeInteger(v)&&v>0;
const point=p=>p&&typeof p.address==='string'&&p.address.length>=5&&p.address.length<=400&&Number.isFinite(p.lat)&&Math.abs(p.lat)<=90&&Number.isFinite(p.lng)&&Math.abs(p.lng)<=180;
export function createMerchantQuoteRunner({rpc,keyId,masterKey,fetcher=fetch,now=Date.now}={}){
 if(typeof rpc!=='function'||typeof keyId!=='string'||!keyId||!(masterKey instanceof Uint8Array)||masterKey.length!==32)throw Error('quote_runner_unavailable');
 return async function run({storeId,orderId,actorId,sessionId,priority='price'}={}){
  if(![storeId,orderId,actorId,sessionId].every(uuid)||!['price','duration'].includes(priority))throw Error('invalid_scope');
  const args={p_store:storeId,p_order:orderId,p_actor:actorId,p_session:sessionId};
  const load=()=>rpc('pitacco_delivery_hub_lalamove_quote_context',args);
  const valid=d=>d?.basis?.storeId===storeId&&d.basis.orderId===orderId&&hash(d.basis.orderFingerprint)&&hash(d.basis.basisFingerprint)&&point(d.basis.origin)&&point(d.basis.destination)&&hash(d.accountReference)&&[d.credentialRevision,d.connectionRevision,d.releaseRevision].every(rev)&&typeof d.cityCode==='string'&&Array.isArray(d.serviceMappings)&&d.serviceMappings.length>0&&d.serviceMappings.length<=8&&d.envelope;
  const initial=await load();
  if(!valid(initial))return {quotes:[],unavailable:[],reason:'no_verified_connection'};
  const allowed=await rpc('pitacco_service_delivery_quote_limit',{p_scope:'integration-hub-partner-minute-'+storeId,p_max:5,p_minutes:1});
  if(allowed!==true)throw Error('quote_rate_limited');
  const routeRevision=1; // endpoint hash is the version of this verified basis
  const scope={provider:'lalamove',environment:'production',storeId,revision:initial.credentialRevision};
  const fields=await openCredentials(initial.envelope,scope,async id=>{if(id!==keyId)throw Error('unknown_key');return masterKey});
  const context=d=>({
   storeId,orderId,actorId,sessionId,environment:'production',authorized:true,bindingVerified:true,routeVerified:true,deliveryEligible:true,marketplaceManaged:false,
   orderFingerprint:d.basis.orderFingerprint,basisFingerprint:d.basis.basisFingerprint,routeRevision,routeMeters:null,distanceSource:'partner',externalOrderId:orderId,
   pickup:d.basis.origin,dropoff:d.basis.destination,
   connections:[{storeId,environment:'production',provider:'lalamove',accountReference:d.accountReference,credentialRevision:d.credentialRevision,connectionRevision:d.connectionRevision,releaseRevision:d.releaseRevision,enabled:true,credentialsVerified:true,quoteAuthorized:true}]
  });
  try{
   let reads=0;
   const hub=createDeliveryQuoteHub({now,resolveContext:async()=>{
    const d=reads++===0?initial:await load();
    if(!valid(d)||d.cityCode!==initial.cityCode||JSON.stringify(d.serviceMappings)!==JSON.stringify(initial.serviceMappings))throw Error('quote_context_changed');
    return context(d);
   },factory:createPitaccoDeliveryAdapters({fetcher,now,loadLalamove:async(c,x)=>({
    ...c,fields,credentialRevision:x.credentialRevision,accountFingerprint:x.accountReference,quoteAuthorized:true,cityVerified:true,cityCode:initial.cityCode,serviceMappings:initial.serviceMappings
   })}),persistQuotes:createDeliveryHubPersistence(rpc)});
   return await hub({storeId,orderId,environment:'production',priority});
  }finally{for(const key of Object.keys(fields))fields[key]=''}
 };
}
