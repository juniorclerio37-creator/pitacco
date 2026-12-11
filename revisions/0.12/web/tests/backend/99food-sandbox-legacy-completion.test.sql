-- Isolated rollback-only fixture, no live order or provider calls.
begin;
create schema if not exists pitacco_99food_sandbox;
create table if not exists pitacco_99food_sandbox.account(store_id uuid,app_id text,shop_id text,app_shop_id text,revision integer);
create table if not exists pitacco_99food_sandbox.enrollment(store_id uuid);
do $test$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'; home uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9'; a uuid:=gen_random_uuid(); c uuid:='d2c2d04a-8545-449f-94f3-b67f5237d6c3'; other_actor uuid:=gen_random_uuid(); other_c uuid:=gen_random_uuid(); o uuid; d uuid; q uuid:=gen_random_uuid(); j uuid; k uuid; route uuid; o2 uuid; q2 uuid:=gen_random_uuid(); o3 uuid; d3 uuid; q3 uuid:=gen_random_uuid(); route3 uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo, 97, Bairro, Nova Iguaçu, RJ","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-legacy-ci@example.invalid');
 insert into public.profiles(id,email,role) values(a,'99food-test-courier-ci@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.stores(id,name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values(s,'99Food authorized test courier CI','propria','automatico',3,-22.7,-43.45);
 insert into public.store_members(store_id,user_id,role) values(s,a,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,a from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into auth.users(id,email) values(other_actor,'99food-legacy-unauthorized-ci@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode) values(home,'Synthetic home store','propria','manual');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available)
 values(c,a,'Authorized test courier','propria',home,true,true),(other_c,other_actor,'Unrelated courier','propria',home,true,true);
 insert into pitacco_private.courier_test_store_access(courier_id,store_id) values(c,s);
 assert public.pitacco_courier_test_access(c,s);
 assert not public.pitacco_courier_test_access(other_c,s);
 insert into pitacco_99food_sandbox.account values(s,'5764607563784521776','5764620088700830453','10001',3);
 insert into pitacco_99food_sandbox.enrollment values(s);
 insert into pitacco_private.food99_dispatch_pilots(store_id,enabled,cutover_at) values(s,true,'2026-12-10 00:00:00+00');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt,created_at)
 values(s,'99Food','99food','accepted','preparing',192.99,q2,r||jsonb_build_object('provider_status',200,'external_order_id','9000000000000000002'),'2026-12-10 12:00:00+00') returning id into o2;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt,created_at)
 values(s,'99Food','99food','pending','preparing',192.99,q,r,'2026-12-10 12:00:00+00') returning id into o;
 j:=pitacco_private.food99_reserve_action(s,o,q,'9000000000000000001',a,'confirm',100);
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(j,200);
 assert not exists(select 1 from public.deliveries where order_id=o),'acceptance does not dispatch';
 k:=pitacco_private.food99_reserve_action(s,o,q,'9000000000000000001',a,'ready',200);
 assert pitacco_private.food99_record_action(k,'api_acknowledged',0);
 assert not exists(select 1 from public.deliveries where order_id=o),'ack alone does not dispatch';
 assert pitacco_private.food99_commit_preparation(k,400);
 select id into strict d from public.deliveries where order_id=o;
 assert (select status='pendente' and courier_id is null and requires_delivery_code and collected_at is null and arrived_at is null and latitude is null and longitude is null from public.deliveries where id=d),'unassigned with no invented GPS or collection';
 assert not pitacco_private.food99_commit_preparation(k,400);
 assert (select count(*)=1 from public.deliveries where order_id=o);
 begin
  update public.deliveries set courier_id=c,status='atribuida' where id=d;
  raise exception 'UNVERIFIED_ADDRESS_BYPASS';
 exception when check_violation then null;end;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
 assert public.auto_assign_delivery(s) is null,'missing facts never permit automatic assignment';
 -- A different courier from the home store must still be rejected.
 begin
  perform public.assign_order_courier(d,other_c,false);
  raise exception 'UNAUTHORIZED_COURIER_BYPASS';
 exception when raise_exception then if sqlerrm='UNAUTHORIZED_COURIER_BYPASS' then raise;end if;end;
 -- Existing grant does not bypass destination/ETA protection outside the route RPC.
  route:=public.assign_order_courier(d,c,false);
 assert route is not null,'explicitly granted cross-store courier can be assigned manually';
 assert (select latitude is null and longitude is null and deliver_by is null from public.deliveries where id=d),'no fabricated destination or ETA';
 assert not exists(select 1 from pitacco_private.food99_manual_dispatch_permits),'transaction permit must be cleared';
 assert not has_table_privilege('authenticated','pitacco_private.food99_manual_dispatch_permits','INSERT');
 assert (select courier_id=c and batch_id=route and status='atribuida' and collected_at is null from public.deliveries where id=d);
 assert not has_function_privilege('authenticated','pitacco_private.food99_guard_dispatch()','EXECUTE');
 -- Simulate the existing historical route and declaration; no fake PIN.
 update public.deliveries set status='aceita' where id=d;
 update public.deliveries set status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' where id=d;
 update public.orders set receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c,'amount',192.99,'method','CASH','received_at',now())) where id=o;
 assert not has_function_privilege('authenticated','pitacco_private.food99_close_verified_sandbox_route()','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_reconcile_legacy_completion(uuid,uuid,uuid,text,integer,integer,timestamptz)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.food99_legacy_completion_proofs','INSERT');
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,500,clock_timestamp())='review';
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,600,clock_timestamp()-interval '1 minute')='review';
 begin
  update public.deliveries set status='entregue' where id=d;
  raise exception 'LEGACY_PROOF_BYPASS';
 exception when check_violation then null;end;
 assert pitacco_private.food99_reconcile_legacy_completion(s,o2,q2,'9000000000000000002',200,600,clock_timestamp())='reconciled';
 assert (select preparation_status='completed' and receipt->>'provider_status'='600' from public.orders where id=o2);
 assert exists(select 1 from public.pitacco_merchant_order_history(s,'2026-12-10','2026-12-11','completed','99food','',0) h where h.order_data->>'id'=o2::text and h.order_stage='completed' and h.delivery_data is null),'reconciled external completion appears in terminal history';
 assert not exists(select 1 from public.pitacco_merchant_order_history(s,'2026-12-10','2026-12-11','completed','99food','',0) h where h.order_data->>'id'=o::text),'active courier delivery is not completed';

 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,600,clock_timestamp())='reconciled';
 assert (select status='entregue' and courier_payment=0 and delivery_code_verified_at is null from public.deliveries where id=d);
 assert (select preparation_status='completed' and receipt->>'provider_status'='600' and receipt->>'provider_completion_evidence'='legacy_sandbox_official_read' from public.orders where id=o);
 assert not exists(select 1 from pitacco_private.food99_delivery_proofs where delivery_id=d);
 assert not exists(select 1 from public.pitacco_delivery_pay_snapshots where delivery_id=d);
 assert not exists(select 1 from public.pitacco_courier_daily_allowances where store_id=s and courier_id=c);
 assert (select completed_at is not null from public.delivery_batches where id=route),'the last terminal stop must close its matched batch';
 assert (select count(*)=2 from pitacco_private.food99_legacy_completion_proofs where store_id=s);
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,600,clock_timestamp())='duplicate';
 -- Normal sandbox completion must also close its route with genuine PIN evidence.
 r:=r||jsonb_build_object('external_order_id','9000000000000000003');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q3,r) returning id into o3;
 j:=pitacco_private.food99_reserve_action(s,o3,q3,'9000000000000000003',a,'confirm',100);
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(j,200);
 k:=pitacco_private.food99_reserve_action(s,o3,q3,'9000000000000000003',a,'ready',200);
 assert pitacco_private.food99_record_action(k,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(k,400);
 select id into strict d3 from public.deliveries where order_id=o3;
 route3:=public.assign_order_courier(d3,c,false);
 assert route3 is not null and route3<>route;
 update public.deliveries set status='aceita' where id=d3;
 update public.deliveries set status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' where id=d3;
 update public.orders set receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c,'amount',192.99,'method','CASH','received_at',now())) where id=o3;
 j:=pitacco_private.food99_reserve_delivery_code(s,o3,q3,'9000000000000000003',a,d3,400);
 assert j is not null;
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_delivery_code(j,d3,600);
 assert (select status='entregue' and delivery_code_verified_at is not null from public.deliveries where id=d3);
 assert (select completed_at is not null from public.delivery_batches where id=route3),'verified code must close the last stop too';
end $test$;
rollback;
