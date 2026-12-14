import test from 'node:test';
import assert from 'node:assert/strict';
import {ownCourierArrival} from '../courierStoreArrival.mjs';
const clock=Date.parse('2026-12-14T10:00:00Z');
const order={id:'o',status:'accepted',preparation_status:'ready'};
const delivery={id:'d',courier_id:'c',logistics_provider:'loja',status:'atribuida'};
const row={order_id:'o',delivery_id:'d',courier_id:'c',arrived_at:'2026-12-14T09:57:55Z'};
test('verified arrival and elapsed time for own pickups',()=>{
 assert.equal(ownCourierArrival(order,delivery,row,clock).elapsed,'2min 05s');
 assert.equal(ownCourierArrival(order,{...delivery,status:'aceita'},row,clock).elapsed,'2min 05s');
});
test('departure, reallocation, external courier, terminal or missing proof removes banner',()=>{
 for(const change of [{status:'retirada'},{status:'entregue'},{status:'cancelada'},{courier_id:'other'},{id:'other'},{logistics_provider:'marketplace'}])
  assert.equal(ownCourierArrival(order,{...delivery,...change},row,clock),null);
 assert.equal(ownCourierArrival({...order,status:'cancelled'},delivery,row,clock),null);
 assert.equal(ownCourierArrival(order,delivery,null,clock),null);
 assert.equal(ownCourierArrival(order,delivery,{...row,arrived_at:'invalid'},clock),null);
});
