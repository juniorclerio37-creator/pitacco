import {partnerQuoteVehicleAllowed} from './integration-delivery-modal-policy.mjs';
// Connect the hub's trusted persistence callback to its service-only SQL ledger.
// The resolver must obtain orderFingerprint through pitacco_delivery_hub_snapshot
// BEFORE quoting, and include releaseRevision from the current provider release.
// Browser input never supplies these fields.
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const ref=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,160}$/.test(v);
const revision=v=>Number.isSafeInteger(v)&&v>0;
export function createDeliveryHubPersistence(rpc){
 if(typeof rpc!=='function')throw Error('invalid_persistence');
 return async function persistQuotes({context:c,quotes}={}){
  if(!c||!uuid(c.storeId)||!uuid(c.orderId)||!['sandbox','production'].includes(c.environment)||!revision(c.routeRevision)||!(c.distanceSource==='partner'?c.routeMeters===null&&uuid(c.actorId)&&uuid(c.sessionId)&&/^[0-9a-f]{64}$/.test(c.basisFingerprint||''):Number.isSafeInteger(c.routeMeters)&&c.routeMeters>=1&&c.routeMeters<=7000)||typeof c.orderFingerprint!=='string'||!(/^[0-9a-f]{64}$/).test(c.orderFingerprint)||!Array.isArray(c.connections)||!Array.isArray(quotes)||quotes.length<1||quotes.length>64)throw Error('invalid_persistence_context');
  const rows=quotes.map(q=>{
   if(c.distanceSource==='partner'&&!partnerQuoteVehicleAllowed(q,null,'partner'))throw Error('invalid_partner_distance');
   const matches=c.connections.filter(x=>x?.provider===q.provider&&x.storeId===c.storeId&&x.environment===c.environment&&x.accountReference===q.accountReference&&x.credentialRevision===q.credentialRevision&&x.connectionRevision===q.connectionRevision&&x.enabled===true&&x.credentialsVerified===true&&x.quoteAuthorized===true);
   if(matches.length!==1||!revision(matches[0].releaseRevision)||q.storeId!==c.storeId||q.orderId!==c.orderId||q.environment!==c.environment||q.routeRevision!==c.routeRevision||q.externalOrderId!==c.externalOrderId)throw Error('quote_context_changed');
   const {storeId,orderId,provider,environment,accountReference,credentialRevision,connectionRevision,routeRevision,estimateId,externalOrderId,vehicle,vehicleVerified,currency,feeCents,durationMinutes,distanceMeters,createdAt,expiresAt}=q;
   const row={storeId,orderId,provider,environment,accountReference,credentialRevision,connectionRevision,releaseRevision:matches[0].releaseRevision,routeRevision,estimateId,externalOrderId,vehicle,vehicleVerified,currency,feeCents,durationMinutes,distanceMeters,createdAt,expiresAt};
   if(q.provider==='ifood-shipping'&&q.vehicle==='provider_assigned'&&q.serviceVerified===true)row.serviceVerified=true;
   // Only known continuation fields go to the ledger, never raw API responses.
   if(q.serviceType!==undefined){if(!ref(q.serviceType))throw Error('invalid_continuation');row.serviceType=q.serviceType}
   if(q.stopIds!==undefined){if(!Array.isArray(q.stopIds)||q.stopIds.length!==2||!q.stopIds.every(ref)||q.stopIds[0]===q.stopIds[1])throw Error('invalid_continuation');row.stopIds=q.stopIds}
   return row;
  });
  const params={p_store:c.storeId,p_order:c.orderId,p_environment:c.environment,p_fingerprint:c.orderFingerprint,p_route_revision:c.routeRevision,p_quotes:rows};
  const result=c.distanceSource==='partner'
   ?await rpc('pitacco_delivery_hub_partner_quote_record',{...params,p_actor:c.actorId,p_session:c.sessionId,p_basis:c.basisFingerprint})
   :await rpc('pitacco_delivery_hub_quote_record',{...params,p_route_meters:c.routeMeters});
  if(!Array.isArray(result)||result.length!==rows.length||result.some(r=>!uuid(r?.quoteId))||new Set(result.map(r=>r.quoteId)).size!==result.length)throw Error('quote_persistence_unconfirmed');
  return result.map(({quoteId})=>({quoteId}));
 };
}
