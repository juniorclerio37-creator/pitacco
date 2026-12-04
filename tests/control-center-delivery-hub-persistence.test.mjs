import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createDeliveryHubPersistence} from '../supabase/functions/_shared/integration-delivery-hub-persistence.mjs';
const storeId='ab200000-0000-0000-0000-000000000001',orderId='ab300000-0000-0000-0000-000000000001',quoteId='ab400000-0000-0000-0000-000000000001';
const connection={storeId,environment:'production',provider:'lalamove',accountReference:'fixture',credentialRevision:2,connectionRevision:3,releaseRevision:4,enabled:true,credentialsVerified:true,quoteAuthorized:true};
const context={storeId,orderId,environment:'production',orderFingerprint:'a'.repeat(64),routeRevision:1,routeMeters:2500,externalOrderId:'order_fixture',connections:[connection]};
const quote={storeId,orderId,environment:'production',provider:'lalamove',accountReference:'fixture',credentialRevision:2,connectionRevision:3,routeRevision:1,externalOrderId:'order_fixture',estimateId:'quote_fixture',vehicle:'bike',vehicleVerified:true,currency:'BRL',feeCents:790,durationMinutes:null,distanceMeters:2500,createdAt:1775000000000,expiresAt:1775000300000,serviceType:'BIKE_FIXTURE',stopIds:['stop1','stop2'],secret:'PRIVATE',raw:{phone:'PRIVATE'}};
test('persists only scoped quote data and returns opaque selection handles',async()=>{
 const persist=createDeliveryHubPersistence(async(name,p)=>{
  assert.equal(name,'pitacco_delivery_hub_quote_record');assert.equal(p.p_environment,'production');assert.equal(p.p_fingerprint,context.orderFingerprint);
  assert.equal(p.p_quotes[0].releaseRevision,4);assert.deepEqual(p.p_quotes[0].stopIds,['stop1','stop2']);assert.ok(!JSON.stringify(p).includes('PRIVATE'));
  return [{quoteId,private:'ignored'}];
 });
 assert.deepEqual(await persist({context,quotes:[quote]}),[{quoteId}]);
});
test('never stores foreign, revoked, unbound or ambiguous quotes',async()=>{
 let calls=0;const persist=createDeliveryHubPersistence(async()=>{calls++;return [{quoteId}]});
 for(const q of [{...quote,storeId:'ab200000-0000-0000-0000-000000000002'},{...quote,credentialRevision:1},{...quote,environment:'sandbox'},{...quote,routeRevision:2}])await assert.rejects(persist({context,quotes:[q]}),/quote_context_changed/);
 await assert.rejects(persist({context:{...context,connections:[{...connection,enabled:false}]},quotes:[quote]}),/quote_context_changed/);
 await assert.rejects(persist({context:{...context,connections:[connection,connection]},quotes:[quote]}),/quote_context_changed/);
 await assert.rejects(persist({context,quotes:[{...quote,stopIds:['same','same']}]}),/invalid_continuation/);
 assert.equal(calls,0);
});
test('missing or duplicate persistence acknowledgments fail closed',async()=>{
 for(const result of [null,[],[{quoteId:'invalid'}],[{quoteId},{quoteId}]])await assert.rejects(createDeliveryHubPersistence(async()=>result)({context,quotes:[quote]}),/quote_persistence_unconfirmed/);
});

test('partner distance persistence uses current actor, endpoint basis and individual distance only',async()=>{
 const c={...context,distanceSource:'partner',routeMeters:null,basisFingerprint:'b'.repeat(64),actorId:storeId,sessionId:orderId};
 let calls=0;
 const persist=createDeliveryHubPersistence(async(name,p)=>{
  calls++;assert.equal(name,'pitacco_delivery_hub_partner_quote_record');assert.equal(p.p_actor,c.actorId);assert.equal(p.p_session,c.sessionId);assert.equal(p.p_basis,c.basisFingerprint);assert.equal(p.p_quotes[0].distanceMeters,2500);assert.ok(!Object.hasOwn(p,'p_route_meters'));return [{quoteId}];
 });
 assert.deepEqual(await persist({context:c,quotes:[quote]}),[{quoteId}]);
 for(const q of [{...quote,distanceMeters:null},{...quote,distanceMeters:3001}])await assert.rejects(persist({context:c,quotes:[q]}),/invalid_partner_distance/);
 await assert.rejects(persist({context:{...c,sessionId:null},quotes:[quote]}),/invalid_persistence_context/);
 assert.equal(calls,1);
});
