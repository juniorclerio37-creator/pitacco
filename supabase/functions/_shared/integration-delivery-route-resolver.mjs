// Route-only resolver for a future authenticated merchant quote endpoint.
// The caller MUST verify the user JWT and derive actor/session server-side.
// No external routing API. The quoted partner's own distance is mandatory.
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
const hash=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
const point=p=>p&&typeof p.address==='string'&&p.address.length>=5&&p.address.length<=400&&Number.isFinite(p.lat)&&p.lat>=-34&&p.lat<=6&&Number.isFinite(p.lng)&&p.lng>=-75&&p.lng<=-32;
function valid(c,s,o){return c?.storeId===s&&c.orderId===o&&hash(c.orderFingerprint)&&hash(c.basisFingerprint)&&point(c.origin)&&point(c.destination)}
export function createDeliveryRouteResolver({rpc}={}){
 if(typeof rpc!=='function')throw Error('routing_unavailable');
 return async function resolve({storeId,orderId,actorId,sessionId}={}){
  if(![storeId,orderId,actorId,sessionId].every(uuid))throw Error('invalid_scope');
  const params={p_store:storeId,p_order:orderId,p_actor:actorId,p_session:sessionId};
  const c=await rpc('pitacco_delivery_hub_route_basis',params);
  if(!valid(c,storeId,orderId))throw Error('route_basis_unavailable');
  // This is only an endpoint basis, not a measured road route. No estimated
  // distance is returned and no vehicle is considered eligible before quoting.
  return {storeId,orderId,actorId,sessionId,orderFingerprint:c.orderFingerprint,basisFingerprint:c.basisFingerprint,distanceSource:'partner',routeMeters:null,pickup:c.origin,dropoff:c.destination};
 };
}
