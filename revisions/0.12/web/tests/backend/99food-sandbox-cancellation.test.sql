-- Isolated fixture: no live order, courier push or provider call.
begin;
do $test$
declare s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); c uuid; o uuid; d uuid; q uuid:=gen_random_uuid(); j uuid; k uuid; route uuid; o2 uuid; q2 uuid:=gen_random_uuid();
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo, 97, Bairro, Nova Iguaçu, RJ","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-cancel-ci@example.invalid');
 insert into public.profiles(id,email,role) values(a,'99food-dispatch-ci@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.stores(id,name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values(s,'99Food cancel CI','propria','automatico',3,-22.7,-43.45);
 insert into public.store_members(store_id,user_id,role) values(s,a,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,a from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(a,'Courier CI','propria',s,true,true) returning id into c;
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
 perform public.save_delivery_location(d,-22.71,-43.45,now()+interval '1 hour');
 route:=public.auto_assign_delivery(s);
 assert route is not null,'existing own-fleet automatic assignment should work';
 assert (select courier_id=c and batch_id=route and status='atribuida' and collected_at is null from public.deliveries where id=d);
 -- A provider cancellation after real local collection must preserve custody.
 update public.deliveries set status='aceita',collected_at=clock_timestamp() where id=d;
 update public.deliveries set status='retirada' where id=d;
 assert pitacco_private.food99_apply_cancellation(s,o,q,'9000000000000000001',1,400,500)->>'status'='review';
 assert (select status='accepted' from public.orders where id=o);
 assert pitacco_private.food99_apply_cancellation(s,o,q,'9000000000000000001',1,400,922)->>'status'='cancelled';
 assert (select status='cancelled' and receipt->>'provider_status'='922' from public.orders where id=o);
 assert (select status='cancelada' and courier_id=c and collected_at is not null from public.deliveries where id=d);
 assert (select count(*)=1 from pitacco_private.own_delivery_returns where delivery_id=d and state='returning' and reason='customer_cancelled');
 assert (select count(*)=1 from pitacco_private.own_return_push_outbox where delivery_id=d);
 assert pitacco_private.food99_apply_cancellation(s,o,q,'9000000000000000001',2,400,922)->>'status'='duplicate';
 assert (select count(*)=1 from pitacco_private.food99_cancellation_proofs where order_id=o);
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q2,r||'{"external_order_id":"9000000000000000002"}'::jsonb) returning id into o2;
 assert pitacco_private.food99_apply_cancellation(s,o2,q2,'9000000000000000002',3,100,922)->>'status'='cancelled';
 assert not exists(select 1 from public.deliveries where order_id=o2);
 assert not exists(select 1 from pitacco_private.own_delivery_returns where order_id=o2);
 assert not has_function_privilege('authenticated','pitacco_private.food99_apply_cancellation(uuid,uuid,uuid,text,bigint,integer,integer)','EXECUTE');
end $test$;
rollback;
