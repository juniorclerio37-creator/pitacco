import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {deliveryBucket,paymentChipInfo,safeFinishedToday,isNotificationDiagnostic,readyOwnCountLabel,compactOrderMetrics} from "./compact-dashboard.mjs";

test("courier dashboard tabs reflect actual assigned delivery stages",()=>{
 const d={source:"proprio",logistics_provider:"loja"};
 assert.equal(deliveryBucket({...d,status:"atribuida"}),"coleta");
 assert.equal(deliveryBucket({...d,status:"aceita"}),"coleta");
 assert.equal(deliveryBucket({...d,status:"aceita",collected_at:"2026-11-22T10:00:00-03:00"}),"andamento");
 assert.equal(deliveryBucket({...d,status:"retirada"}),"andamento");
 assert.equal(deliveryBucket({...d,status:"entregue"}),"terminal");
 assert.equal(deliveryBucket({...d,status:"cancelada"}),"terminal");
});
test("payment badges are factual; collection popup types stay separate",()=>{
 assert.equal(paymentChipInfo({state:"paid",method:"Online",amount:28.9}).tone,"paid");
 const card=paymentChipInfo({state:"collect",method:"Cartão na entrega",amount:42.50});
 assert.equal(card.hint,"Leve a maquininha");
 assert.equal(card.label,"Cartão na entrega");
 const cash=paymentChipInfo({state:"collect",method:"Dinheiro",amount:35});
 assert.equal(cash.hint,"Leve o troco");
 assert.equal(paymentChipInfo({state:"unknown",method:"Dinheiro"}).tone,"unknown");
});
test("concluded tab can only reuse sanitized, local-day deliveries",()=>{
 const today="2026-11-22";
 assert.ok(safeFinishedToday({status:"entregue",finished_at:"2026-11-22T14:30:00Z"},today));
 assert.equal(safeFinishedToday({status:"cancelada",finished_at:"2026-11-22T14:30:00Z"},today),false);
 assert.equal(safeFinishedToday({status:"entregue",finished_at:"2026-11-21T14:30:00Z"},today),false);
});
test("approved white dashboard retains actual earnings and courier RPC actions",()=>{
 const page=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
 const css=readFileSync(new URL("./painel.css",import.meta.url),"utf8");
 for(const label of ["Saldo acumulado","Entregas hoje","Ganhos no mês","Aguardando coleta",
 "Entregas em andamento","Entregas concluídas"]){
  assert.ok(page.includes(label),label);
 }
 assert.match(page,/id="homeTodayBalance"/);
 assert.match(page,/id="homeTodayCount"/);
 assert.match(page,/id="homeMonthBalance"/);
 assert.match(page,/pitacco_driver_earnings/);
 assert.match(page,/pitacco_own_return_account_balances/);
 assert.match(page,/brl\.format\(balance\)/);
 assert.match(page,/Saldo negativo será compensado pelos próximos ganhos/);
 assert.match(page,/pitacco_driver_history/);
 assert.match(page,/pitacco_driver_collect/);
 assert.match(page,/requestCourierPickup\(d\)/);
 assert.match(page,/showPickupReminder/);
 assert.match(page,/pitacco_driver_confirm_payment/);
 assert.match(page,/pitacco_driver_verify_own_code/);
 assert.match(page,/ifoodDriverAction\(d.id,"verify",digits\)/);
 assert.match(page,/data-order-bucket="coleta"/);
 assert.match(page,/data-order-bucket="andamento"/);
 assert.match(page,/data-order-bucket="concluidas"/);
 assert.match(css,/\.courier-dashboard-balances/);
 assert.match(css,/\.compact-delivery-layout/);
});

test("synthetic notification delivery is never a real order or a code-confirmation task",()=>{
 const synthetic={
  id:"e430bd54-f71d-4b06-9407-d1b8f4db8f9a",
  source:"proprio",order_id:null,status:"retirada",
  customer_name:"TESTE INTERNO PITACCO — NÃO É CLIENTE",
  address:"SEM DESTINO — TESTE DE NOTIFICAÇÃO. NÃO REALIZAR ENTREGA",
  notes:"PITACCO_FCM_DIAG_20261121_1551"
 };
 assert.equal(isNotificationDiagnostic(synthetic),true);
 for(const other of [
  {...synthetic,order_id:"real-order-id"},
  {...synthetic,notes:"Pedido de cliente"},
  {...synthetic,address:"Rua do Cliente, 42"},
  {...synthetic,customer_name:"Cliente real"},
  {...synthetic,source:"ifood"},
  {...synthetic,notes:"PITACCO_FCM_DIAG_20261121_1551_EXTRA"}
 ])assert.equal(isNotificationDiagnostic(other),false,"Real deliveries must never be hidden");
 const page=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
 assert.match(page,/list\.filter\(d=>!\["entregue","cancelada"\]\.includes\(d\.status\)&&!isNotificationDiagnostic\(d\)\)/);
 assert.match(page,/if\(isNotificationDiagnostic\(d\)\)/);
 assert.match(page,/Este registro é apenas um teste interno de notificação/);
 assert.match(page,/Este pedido não possui código de entrega gerado/);
 assert.match(page,/pitacco_driver_own_code_lengths/);
 assert.match(page,/pitacco_driver_verify_own_code/);
 assert.match(page,/ifoodDriverAction\(d.id,"verify",digits\)/);
});

test("ready-own count never represents unavailable data as zero",()=>{
 assert.equal(readyOwnCountLabel(0),"0 pedidos prontos na loja");
 assert.equal(readyOwnCountLabel("1"),"1 pedido pronto na loja");
 assert.equal(readyOwnCountLabel(3),"3 pedidos prontos na loja");
 for(const invalid of [null,undefined,-1,1.5,{},false,""])assert.match(readyOwnCountLabel(invalid),/indisponível/);
});
test("card deadline, distance and actual courier pay are not fabricated",()=>{
 const origin={latitude:-22.7,longitude:-43.45};
 const d={latitude:-22.71,longitude:-43.45,deliver_by:"2026-12-14T21:33:00-03:00",courier_payment:7.99,delivery_fee:20};
 const m=compactOrderMetrics(d,origin,Date.parse("2026-12-14T21:41:00-03:00"));
 assert.equal(m.deadline,"21:33");assert.equal(m.late,true);
 assert.match(m.distance,/1,1 km/);assert.match(m.fee,/7,99/);
 const unknown=compactOrderMetrics({latitude:null,longitude:null,courier_payment:null,delivery_fee:20},origin);
 assert.equal(unknown.distance,"—");assert.equal(unknown.fee,"—");assert.equal(unknown.deadline,"—");assert.equal(unknown.late,false);
});
test("ready counter is server-owned, tenant-scoped and counts only eligible own logistics",()=>{
 const page=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
 const sql=readFileSync(new URL("../docs/sql/courier-ready-own-orders-count-candidate.sql",import.meta.url),"utf8");
 assert.match(page,/sb\.rpc\("pitacco_driver_ready_own_orders_count"\)/);
 assert.match(page,/readyOwnCountLabel\(error\?null:data\)/);
 assert.match(page,/homeTodayEarnings"\)\.textContent=brl\.format\(numValue\(report.today.amount\)\)/);
 assert.match(sql,/count\(distinct o.id\)/);
 assert.match(sql,/o.status='accepted' and o.preparation_status='ready'/);
 assert.match(sql,/d.logistics_provider='loja'/);
 assert.match(sql,/d.collected_at is null/);
 assert.match(sql,/c.user_id=\(select auth.uid\(\)\)/);
 assert.match(sql,/public.pitacco_courier_test_access\(c.id,o.store_id\)/);
 assert.match(sql,/own_delivery_returns/);
 assert.match(sql,/revoke all on function public.pitacco_driver_ready_own_orders_count\(\) from public,anon,authenticated,service_role/);
});
