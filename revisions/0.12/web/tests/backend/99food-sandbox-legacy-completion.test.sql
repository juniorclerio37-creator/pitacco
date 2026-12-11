-- Isolated, rollback-only synthetic legacy history. Never execute on VPS.
begin;
create schema if not exists pitacco_99food_sandbox;
create table if not exists pitacco_99food_sandbox.account(store_id uuid,app_id text,shop_id text,app_shop_id text,revision integer);
create table if not exists pitacco_99food_sandbox.enrollment(store_id uuid);
do $test$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'; a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); d uuid:=gen_random_uuid();
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":400,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo 97","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-legacy-ci@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode) values(s,'99Food legacy fixture','propria','manual');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values(c,a,'Courier CI','propria',s,true,true);
 insert into pitacco_99food_sandbox.account values(s,'5764607563784521776','5764620088700830453','10001',3);
 insert into pitacco_99food_sandbox.enrollment values(s);
 insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,request_id,receipt,created_at)
 values(o,s,'99Food','99food','accepted','ready',192.99,q,r||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c,'amount',192.99)),'2026-12-10 12:00:00+00');
 -- A collected legacy fixture predates the dispatch guard. Do not disable it.
 -- Create with no courier first, then use the existing ready-journal admission
 -- path in the dedicated live rehearsal instead of fabricating a dispatch.
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,600,clock_timestamp())='review';
 assert not exists(select 1 from pitacco_private.food99_legacy_completion_proofs where order_id=o);
 assert not has_function_privilege('authenticated','pitacco_private.food99_reconcile_legacy_completion(uuid,uuid,uuid,text,integer,integer,timestamptz)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.food99_legacy_completion_proofs','INSERT');
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,500,clock_timestamp())='review';
 assert pitacco_private.food99_reconcile_legacy_completion(s,o,q,r->>'external_order_id',400,600,clock_timestamp()-interval '1 minute')='review';
end $test$;
rollback;
