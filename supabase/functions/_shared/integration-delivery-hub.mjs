// Single server-side quote contract. Adapters are injected only by the trusted
// runtime, never selected by arbitrary URLs, browser credentials or status flags.
import {eligiblePartnerVehicles,partnerQuoteVehicleAllowed} from './integration-delivery-modal-policy.mjs';
const providers=['lalamove','uber-direct','99entrega','ifood-shipping'];
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const rev=v=>Number.isSafeInteger(v)&&v>0;
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const environment=v=>['sandbox','production'].includes(v);
export function createDeliveryAdapterFactory(adapters={}){
 if(!adapters||Object.keys(adapters).some(p=>!providers.includes(p)||typeof adapters[p]?.getQuotes!=='function'))throw Error('invalid_adapter_registry');
 const registry=new Map(Object.entries(adapters));
 return Object.freeze({get:provider=>registry.get(provider)||null});
}
function validContext(c,storeId,orderId,env){
 return c?.authorized===true&&c.bindingVerified===true&&c.routeVerified===true&&c.deliveryEligible===true&&c.marketplaceManaged===false&&c.storeId===storeId&&c.orderId===orderId&&c.environment===env&&rev(c.routeRevision)&&id(c.externalOrderId)&&(c.distanceSource==='partner'?c.routeMeters===null&&/^[0-9a-f]{64}$/.test(c.basisFingerprint||''):Number.isSafeInteger(c.routeMeters));
}
function allowed(c,x){
 return x?.storeId===c.storeId&&x.environment===c.environment&&providers.includes(x.provider)&&x.enabled===true&&x.credentialsVerified===true&&x.quoteAuthorized===true&&rev(x.credentialRevision)&&rev(x.connectionRevision)&&id(x.accountReference);
}
function validQuote(q,c,x,t){
 return q?.storeId===c.storeId&&q.orderId===c.orderId&&q.environment===c.environment&&q.externalOrderId===c.externalOrderId&&q.routeRevision===c.routeRevision&&q.provider===x.provider&&q.accountReference===x.accountReference&&q.credentialRevision===x.credentialRevision&&q.connectionRevision===x.connectionRevision&&id(q.estimateId)&&q.currency==='BRL'&&Number.isSafeInteger(q.feeCents)&&q.feeCents>=0&&(q.durationMinutes===null||Number.isSafeInteger(q.durationMinutes)&&q.durationMinutes>=0)&&Number.isSafeInteger(q.createdAt)&&q.createdAt<=t+60000&&Number.isSafeInteger(q.expiresAt)&&q.expiresAt>t&&q.expiresAt>q.createdAt&&q.expiresAt-q.createdAt<=86400000&&partnerQuoteVehicleAllowed(q,c.routeMeters,c.distanceSource);
}
const sameRoute=(a,b)=>a.routeRevision===b.routeRevision&&a.routeMeters===b.routeMeters&&a.externalOrderId===b.externalOrderId&&a.orderFingerprint===b.orderFingerprint&&a.basisFingerprint===b.basisFingerprint&&a.distanceSource===b.distanceSource;
const sameConnection=(a,b)=>a.provider===b.provider&&a.accountReference===b.accountReference&&a.credentialRevision===b.credentialRevision&&a.connectionRevision===b.connectionRevision&&a.releaseRevision===b.releaseRevision;
function boundedCall(adapter,c,x,timeoutMs){
 const controller=new AbortController();let timer;
 return Promise.race([Promise.resolve().then(()=>adapter.getQuotes(c,x,{signal:controller.signal})),new Promise((_,reject)=>{timer=setTimeout(()=>{controller.abort();reject(Error('quote_timeout'))},timeoutMs)})]).finally(()=>clearTimeout(timer));
}
// resolveContext must derive authorization, order, route and connections from
// server records. persistQuotes must atomically recheck those revisions and
// persist the full private quote payload; return only generated opaque quote IDs.
export function createDeliveryQuoteHub({factory,resolveContext,persistQuotes,now=Date.now,timeoutMs=18000}){
 if(typeof factory?.get!=='function'||typeof resolveContext!=='function'||typeof persistQuotes!=='function'||!Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>30000)throw Error('invalid_hub');
 return async function quoteAll({storeId,orderId,environment:env,priority='price'}={}){
  if(!uuid(storeId)||!uuid(orderId)||!environment(env)||!['price','duration'].includes(priority))throw Error('invalid_request');
  const c=await resolveContext({storeId,orderId,environment:env});
  if(!validContext(c,storeId,orderId,env)||!Array.isArray(c.connections))throw Error('unauthorized_quote');
  if(c.distanceSource!=='partner'&&!eligiblePartnerVehicles(c.routeMeters).length)return {quotes:[],unavailable:[],reason:'route_outside_policy'};
  const connections=c.connections.filter(x=>allowed(c,x));
  // Reject ambiguous account choice rather than silently choosing one.
  const active=connections.filter(x=>connections.filter(y=>y.provider===x.provider).length===1);
  const unavailable=providers.filter(p=>connections.some(x=>x.provider===p)&&!active.some(x=>x.provider===p)).map(provider=>({provider,reason:'ambiguous_connection'}));
  const jobs=active.map(async x=>{
   const adapter=factory.get(x.provider);
   if(!adapter)return {provider:x.provider,reason:'adapter_unavailable',quotes:[]};
   const result=await boundedCall(adapter,c,x,timeoutMs);
   if(!Array.isArray(result?.quotes)||result.quotes.length>16)throw Error('invalid_adapter_result');
   return {provider:x.provider,reason:result.quotes.length?null:'no_eligible_quote',quotes:result.quotes,informational:x.provider==='uber-direct'&&Array.isArray(result.informational)&&result.informational.length===1?result.informational:[]};
  });
  const results=await Promise.allSettled(jobs);
  // Re-read authorization and exact scope after network I/O. Discard old offers
  // after address edits, credential rotation or global/store pause.
  const latest=await resolveContext({storeId,orderId,environment:env});
  if(!validContext(latest,storeId,orderId,env)||!sameRoute(c,latest)||!Array.isArray(latest.connections))throw Error('quote_context_changed');
  const accepted=[],informational=[],t=now();
  results.forEach((result,i)=>{
   const x=active[i];
   const current=latest.connections.filter(y=>allowed(latest,y)&&y.provider===x.provider);
   if(current.length!==1||!sameConnection(current[0],x)){unavailable.push({provider:x.provider,reason:'connection_changed'});return}
   if(result.status==='rejected'){unavailable.push({provider:x.provider,reason:'provider_unavailable'});return}
   // Uber's documented quote does not contain road distance. Never manufacture
   // a ledger row or reservation handle for an unverified delivery radius.
   const info=result.value.informational?.[0];
   if(env==='sandbox'&&x.provider==='uber-direct'&&info?.provider===x.provider&&info.environment===env&&info.storeId===c.storeId&&info.orderId===c.orderId&&info.accountReference===x.accountReference&&info.credentialRevision===x.credentialRevision&&info.connectionRevision===x.connectionRevision&&info.routeRevision===c.routeRevision&&info.externalOrderId===c.externalOrderId&&info.currency==='BRL'&&info.contractible===false&&info.distanceMeters===null&&info.vehicle===null&&info.reason==='distance_unconfirmed'&&Number.isSafeInteger(info.feeCents)&&info.feeCents>=0&&Number.isSafeInteger(info.durationMinutes)&&info.durationMinutes>=0&&Number.isSafeInteger(info.createdAt)&&info.createdAt<=t+60000&&Number.isSafeInteger(info.expiresAt)&&info.expiresAt>t&&info.expiresAt>info.createdAt&&info.expiresAt-info.createdAt<=900000){
    informational.push({provider:x.provider,currency:'BRL',feeCents:info.feeCents,durationMinutes:info.durationMinutes,expiresAt:info.expiresAt,distanceMeters:null,vehicle:null,contractible:false,reason:'distance_unconfirmed'});
    unavailable.push({provider:x.provider,reason:'distance_unconfirmed'});
    return;
   }
   const valid=result.value.quotes.filter(q=>validQuote(q,c,x,t));
   if(!valid.length){unavailable.push({provider:x.provider,reason:result.value.reason||'no_eligible_quote'});return}
   const unique=new Map();
   for(const q of valid){const previous=unique.get(q.estimateId);if(previous)unique.set(q.estimateId,null);else if(!unique.has(q.estimateId))unique.set(q.estimateId,q)}
   accepted.push(...[...unique.values()].filter(Boolean));
  });
  if(!accepted.length)return {quotes:[],unavailable,reason:'no_eligible_quote',...(informational.length?{informational}:{})};
  // An opaque ID is the only client-side selection handle. Never expose
  // provider quote IDs, credential identifiers, addresses or raw payloads.
  const stored=await persistQuotes({context:latest,quotes:accepted});
  if(!Array.isArray(stored)||stored.length!==accepted.length||stored.some(s=>!uuid(s?.quoteId))||new Set(stored.map(s=>s.quoteId)).size!==stored.length)throw Error('quote_persistence_unconfirmed');
  const quotes=accepted.map((q,i)=>({quoteId:stored[i].quoteId,provider:q.provider,vehicle:q.vehicle,feeCents:q.feeCents,currency:'BRL',durationMinutes:q.durationMinutes,expiresAt:q.expiresAt,distanceMeters:q.distanceMeters,...(q.vehicle==='provider_assigned'?{contractible:false,durationMinMinutes:q.durationMinMinutes,durationMaxMinutes:q.durationMaxMinutes}:{})}));
  const duration=q=>q.durationMinutes??Number.MAX_SAFE_INTEGER;
  quotes.sort((a,b)=>priority==='duration'?duration(a)-duration(b)||a.feeCents-b.feeCents:a.feeCents-b.feeCents||duration(a)-duration(b));
  return {quotes,unavailable,reason:null,...(informational.length?{informational}:{})};
 };
}
