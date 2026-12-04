// Route-only resolver for a future authenticated merchant quote endpoint.
// The caller MUST verify the user JWT and derive actor/session server-side.
// No provider booking, no fallback to geometric distances and no browser pin.
import {eligiblePartnerVehicles} from './integration-delivery-modal-policy.mjs';
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hash=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const point=p=>p&&typeof p.address==='string'&&p.address.length>=5&&p.address.length<=400&&Number.isFinite(p.lat)&&p.lat>=-34&&p.lat<=6&&Number.isFinite(p.lng)&&p.lng>=-75&&p.lng<=-32;
function valid(c,s,o){return c?.storeId===s&&c.orderId===o&&hash(c.orderFingerprint)&&hash(c.basisFingerprint)&&point(c.origin)&&point(c.destination)}
export function createDeliveryRouteResolver({rpc,googleKey,fetcher=fetch}={}){
 if(typeof rpc!=='function'||typeof googleKey!=='string'||!googleKey.trim())throw Error('routing_unavailable');
 return async function resolve({storeId,orderId,actorId,sessionId}={}){
  if(![storeId,orderId,actorId,sessionId].every(uuid))throw Error('invalid_scope');
  const params={p_store:storeId,p_order:orderId,p_actor:actorId,p_session:sessionId};
  const load=()=>rpc('pitacco_delivery_hub_route_basis',params);
  const c=await load();
  if(!valid(c,storeId,orderId))throw Error('route_basis_unavailable');
  // Reuse the existing atomic quote limiter before accessing a billable API.
  const allowed=await rpc('pitacco_service_delivery_quote_limit',{p_scope:'integration-hub-road-minute-'+storeId,p_max:5,p_minutes:1});
  if(allowed!==true)throw Error('route_rate_limited');
  const waypoint=p=>({location:{latLng:{latitude:p.lat,longitude:p.lng}}});
  const r=await fetcher('https://routes.googleapis.com/directions/v2:computeRoutes',{method:'POST',headers:{'Content-Type':'application/json','X-Goog-Api-Key':googleKey,'X-Goog-FieldMask':'routes.distanceMeters'},body:JSON.stringify({origin:waypoint(c.origin),destination:waypoint(c.destination),travelMode:'DRIVE',routingPreference:'TRAFFIC_UNAWARE',computeAlternativeRoutes:false}),redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok)throw Error('route_unavailable');
  const d=await r.json(),m=d?.routes?.[0]?.distanceMeters;
  if(!Array.isArray(d?.routes)||d.routes.length!==1||!Number.isSafeInteger(m)||m<1)throw Error('route_unconfirmed');
  const latest=await load();
  if(!valid(latest,storeId,orderId)||latest.basisFingerprint!==c.basisFingerprint||latest.orderFingerprint!==c.orderFingerprint)throw Error('route_context_changed');
  // Road distance is a common reference; individual providers must still
  // confirm modal availability and their actual quote distance.
  return {storeId,orderId,orderFingerprint:c.orderFingerprint,basisFingerprint:c.basisFingerprint,routeMeters:m,eligibleVehicles:eligiblePartnerVehicles(m),pickup:c.origin,dropoff:c.destination};
 };
}
