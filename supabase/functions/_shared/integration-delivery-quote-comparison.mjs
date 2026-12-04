import {partnerQuoteVehicleAllowed} from './integration-delivery-modal-policy.mjs';
// Compare independently verified quotes without dispatching or charging.
// All entries must belong to the same request, currency and environment.
const providers=new Set(['99entrega','ifood-shipping','uber-direct','lalamove']);
export function compareDeliveryQuotes(quotes,{externalOrderId,environment,now=Date.now(),maxFeeCents=null,priority='price',routeMeters=null}={}){
 if(!Array.isArray(quotes)||!['sandbox','production'].includes(environment)||typeof externalOrderId!=='string'||!externalOrderId||!Number.isFinite(now)||!['price','duration'].includes(priority)||!(maxFeeCents===null||Number.isSafeInteger(maxFeeCents)&&maxFeeCents>=0))throw Error('invalid_comparison_context');
 const grouped=new Map();
 for(const q of quotes){
  if(!q||!providers.has(q.provider)||q.environment!==environment||q.externalOrderId!==externalOrderId||q.currency!=='BRL'||!Number.isSafeInteger(q.feeCents)||q.feeCents<0||!(q.durationMinutes===null||Number.isSafeInteger(q.durationMinutes)&&q.durationMinutes>=0)||!Number.isFinite(q.expiresAt)||q.expiresAt<=now||!Number.isFinite(q.createdAt)||q.createdAt>now+60000||q.expiresAt<=q.createdAt||typeof q.estimateId!=='string'||!q.estimateId)continue;
  // Legacy sandbox comparisons may have no route; production must never bypass this rule.
  if((environment==='production'||routeMeters!==null)&&!partnerQuoteVehicleAllowed(q,routeMeters))continue;
  if(maxFeeCents!==null&&q.feeCents>maxFeeCents)continue;
  const key=JSON.stringify([q.provider,q.provider==='lalamove'?q.vehicle??null:null]);
  const previous=grouped.get(key);
  if(!previous||q.createdAt>previous.createdAt)grouped.set(key,q);
 }
 const duration=q=>q.durationMinutes===null?Number.MAX_SAFE_INTEGER:q.durationMinutes;
 const result=[...grouped.values()].sort((a,b)=>priority==='price'?a.feeCents-b.feeCents||duration(a)-duration(b)||a.provider.localeCompare(b.provider):duration(a)-duration(b)||a.feeCents-b.feeCents||a.provider.localeCompare(b.provider));
 return result.map(({provider,estimateId,externalOrderId,environment,currency,feeCents,createdAt,expiresAt,durationMinutes,distanceMeters,vehicle,vehicleVerified})=>({provider,estimateId,externalOrderId,environment,currency,feeCents,createdAt,expiresAt,durationMinutes,distanceMeters,vehicle,...(vehicleVerified===true?{vehicleVerified:true}:{})}));
}
