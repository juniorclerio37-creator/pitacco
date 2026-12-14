import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {courierActionStage,courierProgress} from "./delivery-flow.mjs";
const page=()=>readFileSync(new URL("./painel.html",import.meta.url),"utf8");
test("every assigned origin follows collection, departure, arrival, code and finish",()=>{
 for(const source of ["proprio","ifood","99food","keeta"]){
  const base={source,logistics_provider:"loja"};
  const initial="store_arrive";
  assert.equal(courierActionStage({...base,status:"atribuida"}),initial);
  assert.equal(courierActionStage({...base,status:"aceita",collected_at:null}),initial);
  assert.equal(courierActionStage({...base,status:"aceita",store_arrived_at:"recorded",collected_at:null}),"depart");
  assert.equal(courierActionStage({...base,status:"aceita",collected_at:"2026-11-22T12:00:00Z"}),"depart");
  assert.equal(courierActionStage({...base,status:"retirada",collected_at:"x"}),"arrive");
  assert.equal(courierActionStage({...base,status:"retirada",arrived_at:"x"}),"code");
  assert.equal(courierActionStage({...base,status:"entregue"}),"terminal");
  assert.equal(courierActionStage({...base,status:"cancelada"}),"terminal");
 }
});
test("progress never marks unverified delivery as completed",()=>{
 const steps=courierProgress({status:"retirada",collected_at:"ok",arrived_at:"ok"});
 assert.deepEqual(steps.map(s=>s.label),["Coleta","Chegada","Código","Finalizar"]);
 assert.deepEqual(steps.map(s=>s.done),[true,true,false,false]);
 assert.deepEqual(steps.map(s=>s.active),[false,false,true,true]);
});
test("courier card only advances by user action and verified code",()=>{
 const html=page();
 assert.doesNotMatch(html,/courierProgress\(d\)/);
 assert.match(html,/courierActionStage\(d\)/);
 assert.match(html,/createAction\("Coletar"/);
 assert.match(html,/collectButton\.setAttribute\("aria-label","Coletar pedido"\)/);
 assert.match(html,/createAction\("Sair para entrega"/);
 assert.match(html,/createAction\("Cheguei na entrega",\s*"primary",\(\)=>requestArrivalConfirmation\(d\)\)/);
 assert.match(html,/createAction\("Concluir","primary compact-finish",\(\)=>openDeliveryFinish\(d\)\)/);
 assert.match(html,/pitacco_driver_collect/);
 assert.match(html,/pitacco_driver_depart/);
 assert.match(html,/pitacco_driver_arrive/);
 assert.match(html,/pitacco_driver_verify_own_code/);
 assert.match(html,/ifoodDriverAction\(d.id,"verify",digits\)/);
 assert.match(html,/validação oficial desta plataforma ainda depende de homologação/);
});

test("single order departs by authorized standalone RPC; batches use existing RPC",()=>{
 const html=page();
 assert.match(html,/pitacco_driver_depart_single/);
 assert.match(html,/pitacco_driver_depart/);
 assert.match(html,/d\.batch_id/);
 assert.doesNotMatch(html,/sem rota vinculada/);
 assert.match(html,/const normalCurrent=splitCourierReturns\(current,ownReturnRows\)\.ordinary/);
 assert.match(html,/arrivalProximity\(normalCurrent,mapLastGps,arrivalSignals\)/);
 assert.doesNotMatch(html,/card-delivery-steps/);
 const sql=readFileSync(new URL("../supabase/migrations/20261122143000_pitacco_driver_depart_single.sql",import.meta.url),"utf8");
 assert.match(sql,/public\.pitacco_courier_session_ready\(\)/);
 assert.match(sql,/d\.collected_at is null/);
 assert.match(sql,/d\.batch_id is not null/);
 assert.match(sql,/d\.status='retirada'/);
 assert.match(sql,/c\.user_id=\(select auth\.uid\(\)\)/);
 assert.match(sql,/revoke all on function public\.pitacco_driver_depart_single\(uuid\) from public,anon/);
});

test("99Food store arrival is separate and never reopens an existing delivery",()=>{
 const own={source:"99food",logistics_provider:"loja"};
 assert.equal(courierActionStage({...own,status:"atribuida"}),"store_arrive");
 assert.equal(courierActionStage({...own,status:"atribuida",store_arrived_at:"recorded"}),"depart");
 assert.equal(courierActionStage({...own,status:"aceita",collected_at:"recorded"}),"depart");
 assert.equal(courierActionStage({...own,status:"retirada"}),"arrive");
 assert.equal(courierActionStage({...own,status:"entregue"}),"terminal");
 assert.equal(courierActionStage({...own,logistics_provider:"platform",status:"atribuida"}),"collect");
 const html=page();
 assert.match(html,/createAction\("Cheguei na loja","primary",\(\)=>markStoreArrival\(d\),!storeArrivalReady\)/);
 assert.match(html,/sb\.rpc\("pitacco_driver_store_arrive",\{p_delivery:d\.id\}\)/);
 assert.match(html,/sb\.rpc\("pitacco_driver_store_arrival_snapshot"\)/);
 assert.match(html,/"Cheguei na entrega"/);
 assert.match(html,/Chegada à loja registrada no Pitacco/);
 const sql=readFileSync(new URL("../supabase/migrations/20261213224000_courier_store_arrival_local.sql",import.meta.url),"utf8");
 assert.match(sql,/c\.user_id=\(select auth\.uid\(\)\)/);
 assert.match(sql,/src\.source='99food' and src\.logistics_provider='loja'/);
 assert.match(sql,/d\.collected_at is not null/);
 assert.match(sql,/for update of src/);
 assert.match(sql,/reset_courier_store_arrival/);
 assert.match(sql,/revoke all on pitacco_private\.courier_store_arrivals from public,anon,authenticated,service_role/);
 assert.match(sql,/courier_store_arrived/);
});

test("store arrival never records custody, departure confirms collection before leaving",()=>{
 const html=page();
 const arrival=html.slice(html.indexOf("async function markStoreArrival"),html.indexOf("let checkingPickupPayment"));
 assert.match(arrival,/pitacco_driver_store_arrive/);
 assert.doesNotMatch(arrival,/pitacco_driver_collect|pitacco_driver_depart/);
 const depart=html.slice(html.indexOf("async function requestRouteDeparture"),html.indexOf("async function departCourierRoute"));
 assert.match(depart,/pending\.some\(x=>x\.logistics_provider!=="loja"\|\|!x\.store_arrived_at\)/);
 assert.match(depart,/await requestCourierPickup\(stop\)/);
 assert.match(depart,/await departCourierRoute\(ready\)/);
 assert.ok(depart.indexOf("await requestCourierPickup(stop)")<depart.indexOf("await departCourierRoute(ready)"));
 const sql=readFileSync(new URL("../supabase/migrations/20261213234500_courier_store_arrival_all_own.sql",import.meta.url),"utf8");
 assert.match(sql,/src\.logistics_provider='loja'/);
 assert.doesNotMatch(sql,/src\.source='99food'/);
 assert.match(sql,/d\.collected_at is not null/);
});

test("one store-arrival action and distinct return/customer labels",()=>{
 const html=page();
 assert.equal((html.match(/createAction\(["']Cheguei na loja["']/g)||[]).length,1);
 assert.match(html,/createAction\('Cheguei para devolver'/);
 assert.match(html,/createAction\("Cheguei na entrega",\s*"primary",\(\)=>requestArrivalConfirmation\(d\)\)/);
 const arrival=html.slice(html.indexOf("async function markStoreArrival"),html.indexOf("let checkingPickupPayment"));
 assert.match(arrival,/courierActionStage\(current\)!=="store_arrive"/);
 assert.doesNotMatch(arrival,/pitacco_driver_collect|pitacco_driver_depart|departCourierRoute\(|requestRouteDeparture\(/);
 const sql=readFileSync(new URL("../supabase/migrations/20261214100000_courier_arrival_per_pickup.sql",import.meta.url),"utf8");
 const fn=sql.slice(sql.indexOf("create or replace function public.pitacco_driver_store_arrive"),sql.indexOf("revoke all on function public.pitacco_driver_store_arrive"));
 assert.match(fn,/v\.batch_id=d\.batch_id/);
 assert.match(fn,/b\.departed_at is null/);
 assert.match(fn,/v\.collected_at is null/);
 assert.match(fn,/insert into pitacco_private\.courier_store_arrivals/);
 assert.doesNotMatch(fn,/update public\.(orders|deliveries|delivery_batches)|pitacco_driver_depart|pitacco_driver_collect/);
 assert.match(sql,/sibling\.courier_id=b\.courier_id and sibling\.store_id=b\.store_id/);
 assert.match(sql,/old\.batch_id is distinct from new\.batch_id/);
});
