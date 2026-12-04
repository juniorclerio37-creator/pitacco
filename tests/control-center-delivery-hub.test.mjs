import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createDeliveryAdapterFactory,createDeliveryQuoteHub} from '../supabase/functions/_shared/integration-delivery-hub.mjs';
const storeId='a1000000-0000-0000-0000-000000000001',orderId='a2000000-0000-0000-0000-000000000001',time=1775000000000;
const request={storeId,orderId,environment:'production'};
const conn=provider=>({storeId,environment:'production',provider,enabled:true,credentialsVerified:true,quoteAuthorized:true,credentialRevision:1,connectionRevision:1,accountReference:'account_'+provider});
const base={...request,authorized:true,bindingVerified:true,routeVerified:true,deliveryEligible:true,marketplaceManaged:false,routeRevision:1,routeMeters:2400,externalOrderId:'fixture',connections:['lalamove','uber-direct','99entrega','ifood-shipping'].map(conn)};
const quote=(c,x,vehicle='moto',feeCents=900)=>({storeId:c.storeId,orderId:c.orderId,environment:c.environment,externalOrderId:c.externalOrderId,routeRevision:c.routeRevision,provider:x.provider,accountReference:x.accountReference,credentialRevision:x.credentialRevision,connectionRevision:x.connectionRevision,estimateId:x.provider+'_'+vehicle,currency:'BRL',feeCents,durationMinutes:vehicle==='bike'?null:15,createdAt:time,expiresAt:time+300000,distanceMeters:2400,vehicle,vehicleVerified:true});
function fixture(adapters,{context=base,timeoutMs=1000}={}){
 let current=structuredClone(context),persisted=[];
 const hub=createDeliveryQuoteHub({factory:createDeliveryAdapterFactory(adapters),resolveContext:async()=>structuredClone(current),persistQuotes:async({quotes})=>{persisted=quotes;return quotes.map((q,i)=>({quoteId:'a3000000-0000-0000-0000-'+String(i+1).padStart(12,'0')}))},now:()=>time,timeoutMs});
 return {hub,persisted:()=>persisted,change:c=>{current=c}};
}
test('parallel quote failure does not block other providers; both modes survive and private data stays server-side',async()=>{
 let calls=0,release;const barrier=new Promise(r=>{release=r});
 const f=fixture({lalamove:{async getQuotes(c,x){calls++;await barrier;return {quotes:[quote(c,x,'bike',700),quote(c,x,'moto',900)]}}},'uber-direct':{async getQuotes(){calls++;release();throw Error('private upstream message')}},'99entrega':{async getQuotes(c,x){return {quotes:[quote(c,x,'moto',800)]}}}});
 const r=await f.hub(request);
 assert.equal(calls,2);assert.deepEqual(r.quotes.map(q=>q.feeCents),[700,800,900]);assert.equal(r.unavailable.length,2);
 assert.equal(f.persisted().length,3);assert.ok(!JSON.stringify(r).includes('private upstream'));assert.ok(!JSON.stringify(r).includes('account_'));assert.ok(!JSON.stringify(r).includes('estimateId'));
});
test('rejects wrong store and filters invalid response scope, unavailable modal, stale quote',async()=>{
 const f=fixture({lalamove:{async getQuotes(c,x){const q=quote(c,x);return {quotes:[{...q,storeId:'wrong'},{...q,credentialRevision:2},{...q,expiresAt:time},{...q,vehicle:'car'},{...q,vehicle:'bike',distanceMeters:3001},q]}}}});
 await assert.rejects(f.hub({...request,storeId:'a1000000-0000-0000-0000-000000000002'}),/unauthorized_quote/);
 const r=await f.hub(request);assert.equal(r.quotes.length,1);assert.equal(r.quotes[0].vehicle,'moto');
});
test('route edits and revoked connection discard in-flight quotes',async()=>{
 let f;f=fixture({lalamove:{async getQuotes(c,x){f.change({...base,routeRevision:2});return {quotes:[quote(c,x)]}}}});
 await assert.rejects(f.hub(request),/quote_context_changed/);assert.equal(f.persisted().length,0);
 f=fixture({lalamove:{async getQuotes(c,x){f.change({...base,connections:base.connections.map(y=>y.provider===x.provider?{...y,enabled:false}:y)});return {quotes:[quote(c,x)]}}}});
 const r=await f.hub(request);assert.equal(r.quotes.length,0);assert.ok(r.unavailable.some(x=>x.reason==='connection_changed'));
});
test('out-of-range or marketplace-managed order never calls provider',async()=>{
 let called=0;const adapters={lalamove:{async getQuotes(){called++;return {quotes:[]}}}};
 const f=fixture(adapters,{context:{...base,routeMeters:7001}});
 assert.equal((await f.hub(request)).reason,'route_outside_policy');assert.equal(called,0);
 const g=fixture(adapters,{context:{...base,marketplaceManaged:true}});
 await assert.rejects(g.hub(request),/unauthorized_quote/);assert.equal(called,0);
});
test('timeout isolates unavailable adapter; no unverified quote becomes selectable',async()=>{
 const f=fixture({lalamove:{getQuotes:()=>new Promise(()=>{})},'99entrega':{async getQuotes(c,x){return {quotes:[quote(c,x)]}}}},{timeoutMs:20});
 const r=await f.hub(request);assert.equal(r.quotes.length,1);assert.ok(r.unavailable.some(x=>x.provider==='lalamove'&&x.reason==='provider_unavailable'));
});

test('partner-distance mode accepts only measured eligible quotes without a common route',async()=>{
 const context={...base,routeMeters:null,distanceSource:'partner',basisFingerprint:'a'.repeat(64)};
 const f=fixture({lalamove:{async getQuotes(c,x){return {quotes:[{...quote(c,x,'bike'),distanceMeters:3001},{...quote(c,x),distanceMeters:7000},{...quote(c,x),estimateId:'unknown',distanceMeters:null},{...quote(c,x),estimateId:'long',distanceMeters:7001}]}}}},{context});
 const r=await f.hub(request);assert.equal(r.quotes.length,1);assert.equal(r.quotes[0].distanceMeters,7000);
});
test('partner-distance offers are invalidated when the endpoint basis changes',async()=>{
 const context={...base,routeMeters:null,distanceSource:'partner',basisFingerprint:'a'.repeat(64)};
 let f;f=fixture({lalamove:{async getQuotes(c,x){f.change({...context,basisFingerprint:'b'.repeat(64)});return {quotes:[quote(c,x)]}}}},{context});
 await assert.rejects(f.hub(request),/quote_context_changed/);assert.equal(f.persisted().length,0);
});
