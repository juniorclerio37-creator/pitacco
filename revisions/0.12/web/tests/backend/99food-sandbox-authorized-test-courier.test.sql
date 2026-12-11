-- Isolated fixture: no live order, courier push or provider call.
begin;
do $test$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'; home uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9'; a uuid:=gen_random_uuid(); c uuid:='d2c2d04a-8545-449f-94f3-b67f5237d6c3'; other_actor uuid:=gen_random_uuid(); other_c uuid:=gen_random_uuid(); o uuid; d uuid; q uuid:=gen_random_uuid(); j uuid; k uuid; route uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo, 97, Bairro, Nova Iguaçu, RJ","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-test-courier-ci@example.invalid');
 insert into public.profiles(id,email,role) values(a,'99food-test-courier-ci@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.stores(id,name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values(s,'99Food authorized test courier CI','propria','automatico',3,-22.7,-43.45);
 insert into public.store_members(store_id,user_id,role) values(s,a,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,a from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into auth.users(id,email) values(other_actor,'99food-unauthorized-courier-ci@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode) values(home,'Synthetic home store','propria','manual');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available)
 values(c,a,'Authorized test courier','propria',home,true,true),(other_c,other_actor,'Unrelated courier','propria',home,true,true);
 insert into pitacco_private.courier_test_store_access(courier_id,store_id) values(c,s);
 assert public.pitacco_courier_test_access(c,s);
 assert not public.pitacco_courier_test_access(other_c,s);
 insert into pitacco_private.food99_dispatch_pilots(store_id,enabled,cutover_at) values(s,true,now()-interval '1 minute');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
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
end $test$;
rollback;
