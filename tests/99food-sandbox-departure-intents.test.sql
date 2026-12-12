\set ON_ERROR_STOP on
-- Disposable CI database only; minimal schema fixture for queue contract.
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema pitacco_private;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create function public.pitacco_courier_session_ready() returns boolean language sql stable as $$select current_setting('fixture.session_ready',true)='yes'$$;
create function public.pitacco_courier_test_access(uuid,uuid) returns boolean language sql stable as $fixture$select false$fixture$;
create table public.stores(id uuid primary key);
create table public.orders(id uuid primary key,store_id uuid,source text,status text,preparation_status text,request_id uuid,receipt jsonb,created_at timestamptz);
create table public.couriers(id uuid primary key,store_id uuid,user_id uuid,active boolean,fleet_type text);
create table public.delivery_batches(id uuid primary key,store_id uuid,courier_id uuid,departed_at timestamptz,completed_at timestamptz);
create table public.deliveries(id uuid primary key,store_id uuid,order_id uuid,courier_id uuid,batch_id uuid,source text,logistics_provider text,status text,collected_at timestamptz);
create table public.operation_audit(store_id uuid,order_id uuid,actor uuid,action text,details jsonb);
\ir ../docs/sql/99food-sandbox-departure-intents.sql
begin;
do $test$
declare s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); o2 uuid:=gen_random_uuid(); d2 uuid:=gen_random_uuid(); r jsonb;
begin
 r:='{"provider_status":200,"provider_sandbox":true,"is_test":true,"test":true,"environment":"sandbox","logistics":"loja","external_order_id":"9000000000000000001"}';
 insert into public.stores values(s);
 insert into public.couriers values(c,s,a,true,'propria');
 insert into public.orders values(o,s,'99food','accepted','ready',q,r,clock_timestamp());
 insert into public.deliveries values(d,s,o,c,null,'99food','loja','aceita',now());
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('fixture.session_ready','yes',true);
 insert into pitacco_private.food99_departure_pilots(store_id,enabled,cutover_at) values(s,false,now()-interval '1 minute');
 insert into public.operation_audit values(s,o,a,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert not exists(select 1 from pitacco_private.food99_departure_intents),'disabled';
 update pitacco_private.food99_departure_pilots set enabled=true where store_id=s;
 insert into public.operation_audit values(s,o,a,'courier_collected',jsonb_build_object('delivery',d));
 insert into public.operation_audit values(s,o,a,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert not exists(select 1 from pitacco_private.food99_departure_intents),'collection is not departure';
 update public.deliveries set status='retirada' where id=d;
 perform set_config('fixture.session_ready','no',true);
 insert into public.operation_audit values(s,o,a,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert not exists(select 1 from pitacco_private.food99_departure_intents),'session required';
 perform set_config('fixture.session_ready','yes',true);
 insert into public.operation_audit values(s,o,gen_random_uuid(),'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert not exists(select 1 from pitacco_private.food99_departure_intents),'actor required';
 insert into public.operation_audit values(s,o,a,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 insert into public.operation_audit values(s,o,a,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert (select count(*)=1 from pitacco_private.food99_departure_intents where delivery_id=d and state='queued' and actor_id=a),'exactly one individual intent';
 insert into public.delivery_batches values(b,s,c,now(),null);
 insert into public.orders values(o2,s,'99food','accepted','ready',gen_random_uuid(),r||'{"external_order_id":"9000000000000000002"}',clock_timestamp());
 insert into public.deliveries values(d2,s,o2,c,b,'99food','loja','retirada',now());
 insert into public.operation_audit values(s,null,a,'route_departed',jsonb_build_object('route',b));
 assert (select count(*)=1 from pitacco_private.food99_departure_intents where delivery_id=d2 and state='queued'),'grouped departure';
 assert not has_table_privilege('authenticated','pitacco_private.food99_departure_intents','INSERT');
 assert not has_table_privilege('service_role','pitacco_private.food99_departure_intents','UPDATE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_capture_departure()','EXECUTE');
end $test$;
rollback;
