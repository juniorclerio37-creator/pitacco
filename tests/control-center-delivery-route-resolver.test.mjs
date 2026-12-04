import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createDeliveryRouteResolver} from '../supabase/functions/_shared/integration-delivery-route-resolver.mjs';
const id=n=>'cb100000-0000-0000-0000-'+String(n).padStart(12,'0');
const scope={storeId:id(1),orderId:id(2),actorId:id(3),sessionId:id(4)};
const basis={storeId:scope.storeId,orderId:scope.orderId,orderFingerprint:'a'.repeat(64),basisFingerprint:'b'.repeat(64),origin:{address:'Synthetic shop address',lat:-22.7,lng:-43.4},destination:{address:'Synthetic delivery address',lat:-22.71,lng:-43.41}};
test('resolve verified endpoints without any external route API or paid API key',async()=>{
 const calls=[];
 const resolve=createDeliveryRouteResolver({rpc:async(n,p)=>{calls.push(n);assert.equal(n,'pitacco_delivery_hub_route_basis');assert.deepEqual(p,{p_store:scope.storeId,p_order:scope.orderId,p_actor:scope.actorId,p_session:scope.sessionId});return basis},fetcher:()=>{throw Error('unexpected external request')}});
 const r=await resolve(scope);
 assert.equal(r.distanceSource,'partner');assert.equal(r.routeMeters,null);assert.equal(r.basisFingerprint,basis.basisFingerprint);assert.deepEqual(r.pickup,basis.origin);assert.deepEqual(r.dropoff,basis.destination);assert.deepEqual(calls,['pitacco_delivery_hub_route_basis']);
});
test('unverified endpoints and invalid scope are rejected',async()=>{
 const resolve=createDeliveryRouteResolver({rpc:async()=>null});
 await assert.rejects(resolve(scope),/route_basis_unavailable/);
 await assert.rejects(resolve({...scope,sessionId:'invalid'}),/invalid_scope/);
});
