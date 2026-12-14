import test from "node:test";
import assert from "node:assert/strict";
import {pickupStage,pickupGroups,canReturnToQueue,pickupPlanStillCurrent,pickupDepartureUnits} from "./pickup-group-actions.mjs";
const fixture={store_id:"shop",courier_id:"driver",logistics_provider:"loja",status:"atribuida"};
const rows=[{...fixture,id:"a",source:"ifood",batch_id:"route"},{...fixture,id:"b",source:"99food",batch_id:"route"},{...fixture,id:"c",source:"proprio"},{...fixture,id:"d",store_id:"other"},{...fixture,id:"x",logistics_provider:"platform"}];
const group=rs=>pickupGroups(rs).find(g=>g.storeId==="shop"&&g.courierId==="driver");
const arrived=()=>rows.map(d=>d.store_id==="shop"&&d.logistics_provider==="loja"?{...d,store_arrived_at:"t"}:d);
const collected=()=>arrived().map(d=>d.store_arrived_at?{...d,status:"aceita",collected_at:"u"}:d);
test("one pickup plan per courier/store across channels and batches",()=>{
 assert.equal(pickupGroups(rows).length,2);
 assert.deepEqual(group(rows).deliveryIds,["a","b","c"]);
 assert.equal(group(rows).stage,"store_arrive");
 assert.equal(pickupGroups([...rows,{...fixture,id:"e",courier_id:"other"}]).length,3);
});
test("arrival, collection and departure are distinct explicit stages",()=>{
 assert.equal(group(arrived()).stage,"collect");
 assert.equal(group(collected()).stage,"depart");
 assert.deepEqual(pickupDepartureUnits(group(collected())),[{batchId:"route",deliveryIds:["a","b"]},{batchId:null,deliveryIds:["c"]}]);
 assert.deepEqual(pickupDepartureUnits(group(arrived())),[]);
});
test("return only before arrival, including a sole pending order; never release siblings",()=>{
 assert.equal(canReturnToQueue(rows[0],rows),true);
 assert.equal(canReturnToQueue(rows[2],[rows[2]]),true);
 assert.equal(canReturnToQueue(arrived()[0],arrived()),false);
 assert.equal(canReturnToQueue(rows[0],[rows[0],{...rows[1],store_arrived_at:"t"}]),false);
 assert.deepEqual(group(rows.filter(d=>d.id!=="a")).deliveryIds,["b","c"]);
});
test("stale snapshots fail after new assignment, arrival, cancellation or reassignment",()=>{
 const p=group(rows);
 assert.equal(pickupPlanStillCurrent(p,[...rows].reverse()),true);
 assert.equal(pickupPlanStillCurrent(p,arrived()),false);
 assert.equal(pickupPlanStillCurrent(p,[...rows,{...fixture,id:"new"}]),false);
 assert.equal(pickupPlanStillCurrent(p,rows.map(d=>d.id==="a"?{...d,status:"cancelada"}:d)),false);
 assert.equal(pickupPlanStillCurrent(p,rows.map(d=>d.id==="a"?{...d,courier_id:"other"}:d)),false);
});
test("non-pickup and externally booked deliveries excluded",()=>{
 for(const extra of [{status:"retirada"},{status:"entregue"},{status:"cancelada"},{capacity_released_at:"t"},{external_delivery_status:"SHIPPING_UNCERTAIN"},{logistics_provider:"platform"}]){
  assert.equal(pickupStage({...rows[0],...extra}),null);
 }
});
test("partial collection never enables departure",()=>{
 const rs=arrived().map(d=>d.id==="a"?{...d,status:"aceita",collected_at:"u"}:d);
 assert.equal(group(rs).stage,"collect");
 assert.deepEqual(group(rs).deliveryIds,["b","c"]);
 assert.deepEqual(pickupDepartureUnits(group(rs)),[]);
});
