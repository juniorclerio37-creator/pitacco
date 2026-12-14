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

import {readFileSync} from "node:fs";
const panel=()=>readFileSync(new URL("./painel.html",import.meta.url),"utf8");
const sql=()=>readFileSync(new URL("../docs/sql/courier-pickup-group-and-queue-return-candidate.sql",import.meta.url),"utf8");
test("pickup group renders one principal action and retains individual return",()=>{
 const html=panel();
 assert.match(html,/pickupGroups\(selected\)/);
 const render=html.slice(html.indexOf("function renderPickupGroup(plan)"),html.indexOf("async function markStoreArrival"));
 assert.match(render,/for\(const d of plan.deliveries\)group.append\(card\(d\)\)/);
 assert.equal((render.match(/createAction\(/g)||[]).length,1);
 assert.match(render,/store_arrive:"Cheguei à loja",collect:"Coletar pedidos",depart:"Sair para entrega"/);
 assert.match(html,/if\(!grouped&&stage==="depart"\)/);
 assert.match(html,/const collecting=!grouped&&stage==="collect"/);
 assert.match(html,/createAction\("Devolver à fila","secondary",\(\)=>returnIndividualToQueue\(d\)/);
});
test("group collection preserves payment prompts; departure never collects implicitly",()=>{
 const html=panel();
 const action=html.slice(html.indexOf("async function runPickupGroup(plan)"),html.indexOf("function renderPickupGroup(plan)"));
 assert.match(action,/pickupPlanStillCurrent\(plan,currentPickupRows\(\)\)/);
 assert.match(action,/await requestCourierPickup\(row\)/);
 assert.match(action,/if\(row.collected_at\)continue/);
 assert.match(action,/if\(pickupStage\(row\)!=="collect"\)/);
 const depart=action.slice(action.indexOf('sb.rpc("pitacco_driver_depart_group"'));
 assert.doesNotMatch(depart,/requestCourierPickup|pitacco_driver_collect/);
 assert.ok(depart.indexOf("if(error)throw")<depart.indexOf("sendIfoodDispatch(row)"));
 assert.match(action,/p_deliveries:plan.deliveryIds/);
});
test("candidate SQL explicitly scopes arrival, departure and return, no order financial mutation",()=>{
 const s=sql();
 assert.match(s,/pitacco_driver_store_arrive_group\(p_store uuid,p_courier uuid,p_deliveries uuid\[\]\)/);
 assert.match(s,/pitacco_driver_depart_group\(p_store uuid,p_courier uuid,p_deliveries uuid\[\]\)/);
 assert.match(s,/n<>cardinality\(p_deliveries\)/);
 assert.match(s,/not\(d.id=any\(p_deliveries\)\)/);
 assert.match(s,/courier_queue_return_assignment_guard before update of courier_id/);
 assert.match(s,/d.source not in \('proprio','ifood','99food'\)/);
 assert.match(s,/courier_queue_channel_eligible\(d.id\)/);
 assert.match(s,/courier_queue_marketplace_gates/);
 assert.match(panel(),/queueReturnEligible\.has\(d.id\)/);
 assert.doesNotMatch(s,/update public.orders|update public.payments/i);
});
