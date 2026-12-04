import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createDeliveryRouteResolver} from '../supabase/functions/_shared/integration-delivery-route-resolver.mjs';
const id=n=>'cb100000-0000-0000-0000-'+String(n).padStart(12,'0');
const scope={storeId:id(1),orderId:id(2),actorId:id(3),sessionId:id(4)};
const basis={storeId:scope.storeId,orderId:scope.orderId,orderFingerprint:'a'.repeat(64),basisFingerprint:'b'.repeat(64),origin:{address:'Synthetic shop address',lat:-22.7,lng:-43.4},destination:{address:'Synthetic delivery address',lat:-22.71,lng:-43.41}};
function fixture({meters=2500,denied=false,changed=false,limited=false,invalid=false}={}){
 const calls=[];let reads=0;
 const resolve=createDeliveryRouteResolver({googleKey:'test-only-key',rpc:async(n,p)=>{
  calls.push(n);
  if(n==='pitacco_service_delivery_quote_limit'){assert.equal(p.p_max,5);return !limited;}
  assert.equal(n,'pitacco_delivery_hub_route_basis');assert.deepEqual(p,{p_store:scope.storeId,p_order:scope.orderId,p_actor:scope.actorId,p_session:scope.sessionId});reads++;
  return denied?null:changed&&reads===2?{...basis,basisFingerprint:'c'.repeat(64)}:basis;
 },fetcher:async(url,o)=>{
  calls.push('routes');assert.equal(url,'https://routes.googleapis.com/directions/v2:computeRoutes');assert.equal(o.headers['X-Goog-FieldMask'],'routes.distanceMeters');assert.deepEqual(JSON.parse(o.body).origin,{location:{latLng:{latitude:basis.origin.lat,longitude:basis.origin.lng}}});
  return Response.json({routes:invalid?[]:[{distanceMeters:meters}]});
 }});
 return {calls,resolve};
}
test('road distance only; exact boundary policy and verified store/order basis',async()=>{
 for(const [meters,expected] of [[3000,['bike','moto']],[3001,['moto']],[7000,['moto']],[7001,[]]]){
  const f=fixture({meters});const r=await f.resolve(scope);assert.equal(r.routeMeters,meters);assert.deepEqual(r.eligibleVehicles,expected);assert.deepEqual(f.calls,['pitacco_delivery_hub_route_basis','pitacco_service_delivery_quote_limit','routes','pitacco_delivery_hub_route_basis']);
 }
});
test('denied, rate limited, invalid route and changed endpoints fail closed',async()=>{
 for(const cfg of [{denied:true},{limited:true},{invalid:true},{changed:true}]){
  const f=fixture(cfg);await assert.rejects(f.resolve(scope),/route_basis_unavailable|route_rate_limited|route_unconfirmed|route_context_changed/);if(cfg.denied||cfg.limited)assert.ok(!f.calls.includes('routes'));
 }
});
