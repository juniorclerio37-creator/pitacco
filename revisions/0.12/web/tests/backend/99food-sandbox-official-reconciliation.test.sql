-- Rollback-only synthetic provider account. Never run on the live VPS.
begin;
create schema if not exists pitacco_99food_sandbox;
create table if not exists pitacco_99food_sandbox.account(store_id uuid,app_id text,shop_id text,app_shop_id text,revision integer);
create table if not exists pitacco_99food_sandbox.enrollment(store_id uuid);
do $test$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'; a uuid:=gen_random_uuid(); o uuid; d uuid; q uuid:=gen_random_uuid(); j uuid; k uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo, 97, Bairro, Nova Iguaçu, RJ","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-official-read-ci@example.invalid');
 insert into public.profiles(id,email,role) values(a,'99food-official-read-ci@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.stores(id,name,delivery_mode,dispatch_mode) values(s,'99Food official-read fixture','propria','manual');
 insert into public.store_members(store_id,user_id,role) values(s,a,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,a from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_99food_sandbox.account(store_id,app_id,shop_id,app_shop_id,revision) values(s,'5764607563784521776','5764620088700830453','10001',3);
 insert into pitacco_99food_sandbox.enrollment(store_id) values(s);
 insert into pitacco_private.food99_dispatch_pilots(store_id,enabled,cutover_at) values(s,true,now()-interval '1 minute');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt) values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 assert pitacco_private.food99_apply_dispatch_facts(s,o,q,'9000000000000000001',100,jsonb_build_object('latitude',-22.71,'longitude',-43.45,'deliver_by',now()+interval '1 hour'))->>'status'='active';
 j:=pitacco_private.food99_reserve_action(s,o,q,'9000000000000000001',a,'confirm',100);
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(j,200);
 k:=pitacco_private.food99_reserve_action(s,o,q,'9000000000000000001',a,'ready',200);
 assert pitacco_private.food99_record_action(k,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(k,400);
 select id into strict d from public.deliveries where order_id=o;
 assert (select latitude=-22.71 and longitude=-43.45 and deliver_by>now() and courier_id is null from public.deliveries where id=d);
 insert into pitacco_private.food99_preparation_requests(order_id,store_id,actor_id,action,state,cancel_reason_id,cancel_reason) values(o,s,a,'cancel','review',1010,null);
 assert pitacco_private.food99_reconcile_official_cancel(s,o,q,'9000000000000000001',400,600,now())->>'status'='review';
 assert pitacco_private.food99_reconcile_official_cancel(s,o,q,'9000000000000000001',400,922,now()-interval '1 minute')->>'status'='review';
 assert pitacco_private.food99_reconcile_official_cancel(s,o,q,'9000000000000000001',400,922,now())->>'status'='cancelled';
 assert (select status='cancelled' from public.orders where id=o);
 assert (select status='cancelada' from public.deliveries where id=d);
 assert (select state='cancelled_externally' from pitacco_private.food99_preparation_requests where order_id=o);
 assert (select official_read_at is not null and inbox_id is null and journal_id is null from pitacco_private.food99_cancellation_proofs where order_id=o);
 assert pitacco_private.food99_reconcile_official_cancel(s,o,q,'9000000000000000001',400,922,now())->>'status'='duplicate';
 assert not has_function_privilege('authenticated','pitacco_private.food99_reconcile_official_cancel(uuid,uuid,uuid,text,integer,integer,timestamptz)','EXECUTE');
 perform set_config('request.jwt.claim.sub',a::text,true);
 assert public.pitacco_99food_cancel_status(o)->>'status'='confirmed';
end $test$;
rollback;
