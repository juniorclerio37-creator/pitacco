import test from 'node:test';import assert from 'node:assert/strict';import {ownReturnReasons,returnNavigation,splitCourierReturns,returnRouteReady,outstandingCollectedStops} from './own-return-flow.mjs';
const c={id:'c',store_id:'s',fleet_type:'propria'},d={id:'d',courier_id:'c',store_id:'s',logistics_provider:'loja',collected_at:'fixture',status:'retirada',arrived_at:'fixture'};
test('own courier can request after pickup only; customer missing requires arrival',()=>{assert.deepEqual(ownReturnReasons(d,c),['customer_missing','damaged']);assert.deepEqual(ownReturnReasons({...d,arrived_at:null},c),['damaged']);assert.deepEqual(ownReturnReasons({...d,collected_at:null},c),[]);assert.deepEqual(ownReturnReasons({...d,delivery_code_verified_at:'fixture'},c),[]);assert.deepEqual(ownReturnReasons(d,{...c,fleet_type:'compartilhada'}),[]);assert.deepEqual(ownReturnReasons({...d,store_id:'other'},c),[])});
test('navigation targets only verified store coordinates and only while returning',()=>{const r={state:'returning',latitude:-22.7,longitude:-43.4};assert.equal(returnNavigation(r,'waze'),'https://waze.com/ul?ll=-22.7%2C-43.4&navigate=yes');assert.equal(returnNavigation({...r,state:'requested'},'google'),null);assert.equal(returnNavigation({...r,latitude:null},'google'),null);assert.equal(returnNavigation({...r,longitude:200},'waze'),null)});
test('canceled return remains active and received return cannot reappear as normal customer stop',()=>{const r=splitCourierReturns([d,{id:'finished'},{id:'other'}],[{delivery_id:'d',state:'returning'},{delivery_id:'canceled',state:'at_store'},{delivery_id:'finished',state:'received'}]);assert.deepEqual(r.ordinary,[{id:'other'}]);assert.equal(r.active.length,2);assert.equal(r.received.length,1)});

test('cancelled stop does not interrupt other collected orders; new assignments do not delay return',()=>{
 const deliveries=[{id:'cancel',status:'cancelada',collected_at:'x'},{id:'other',status:'retirada',collected_at:'x'},{id:'next',status:'atribuida',collected_at:null}];
 const rows=[{delivery_id:'cancel',state:'returning'}];
 assert.equal(returnRouteReady(deliveries,rows),false);
 assert.deepEqual(outstandingCollectedStops(deliveries,rows).map(x=>x.id),['other']);
 assert.equal(returnRouteReady(deliveries.map(x=>x.id==='other'?{...x,status:'entregue'}:x),rows),true);
 assert.equal(returnRouteReady(deliveries,[...rows,{delivery_id:'other',state:'returning'}]),true);
 assert.equal(returnRouteReady(deliveries,[...rows,{delivery_id:'other',state:'requested'}]),false);
});
