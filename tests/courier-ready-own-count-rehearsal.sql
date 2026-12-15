\set ON_ERROR_STOP on
-- Disposable CI schema only.
do $$begin if current_database()<>'pitacco_ready_count_test' then raise exception 'Disposable database required';end if;end$$;
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema pitacco_private;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create function public.pitacco_courier_session_ready() returns boolean language sql stable as $$select auth.uid() is not null$$;
create function public.pitacco_courier_test_access(uuid,uuid) returns boolean language sql stable as $$select false$$;
create table public.orders(id uuid primary key,store_id uuid,status text,preparation_status text,receipt jsonb,source text);
create table public.deliveries(id uuid primary key,order_id uuid,store_id uuid,logistics_provider text,status text,collected_at timestamptz,capacity_released_at timestamptz,external_delivery_status text,batch_id uuid,courier_id uuid);
create table public.couriers(id uuid primary key,user_id uuid,store_id uuid,active boolean,fleet_type text);
create table public.delivery_batches(id uuid primary key,store_id uuid,courier_id uuid,departed_at timestamptz,completed_at timestamptz);
create table pitacco_private.own_delivery_returns(delivery_id uuid primary key);
\ir ../docs/sql/courier-ready-own-orders-count-candidate.sql
begin;
do $test$
declare s uuid:=gen_random_uuid(); other_store uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); o uuid; d uuid; i int; ready_ids uuid[]:='{}';
begin
 insert into couriers values(c,actor,s,true,'propria');
 insert into delivery_batches(id,store_id,courier_id) values(b,s,c);
 perform set_config('request.jwt.claim.sub',actor::text,true);
 for i in 1..3 loop
  o:=gen_random_uuid();d:=gen_random_uuid();ready_ids:=array_append(ready_ids,d);
  insert into orders values(o,s,'accepted','ready','{"logistics":"loja"}',case i when 1 then 'proprio' when 2 then 'ifood' else '99food' end);
  insert into deliveries(id,order_id,store_id,logistics_provider,status,batch_id,courier_id) values(d,o,s,'loja',case when i=1 then 'pendente' else 'atribuida' end,case when i=1 then null else b end,case when i=1 then null else c end);
 end loop;
 assert public.pitacco_driver_ready_own_orders_count()=3,'all three channels, two grouped';
 -- Duplicate active row must not double count.
 insert into deliveries(id,order_id,store_id,logistics_provider,status) select gen_random_uuid(),order_id,store_id,'loja','pendente' from deliveries where id=ready_ids[1];
 assert public.pitacco_driver_ready_own_orders_count()=3,'unique orders';
 for i in 1..8 loop
  o:=gen_random_uuid();d:=gen_random_uuid();
  insert into orders values(o,case when i=8 then other_store else s end,case when i=4 then 'cancelled' else 'accepted' end,case when i=3 then 'preparing' else 'ready' end,case when i=2 then '{"logistics":"retirada"}'::jsonb else '{}'::jsonb end,'ifood');
  insert into deliveries(id,order_id,store_id,logistics_provider,status,collected_at,capacity_released_at,external_delivery_status)
  values(d,o,case when i=8 then other_store else s end,case when i=1 then 'marketplace' else 'loja' end,case when i=5 then 'entregue' else 'pendente' end,case when i=6 then now() end,null,case when i=7 then 'SHIPPING_UNCERTAIN' end);
 end loop;
 assert public.pitacco_driver_ready_own_orders_count()=3,'excluded native, pickup, not ready, cancelled, completed, collected, shipping and other store';
 update deliveries set collected_at=now(),status='aceita' where id=ready_ids[2];
 assert public.pitacco_driver_ready_own_orders_count()=2,'collection decrements individually';
 insert into pitacco_private.own_delivery_returns values(ready_ids[3]);
 assert public.pitacco_driver_ready_own_orders_count()=1,'physical return excluded';
 perform set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
 assert public.pitacco_driver_ready_own_orders_count()=0,'other identity cannot read store count';
 perform set_config('request.jwt.claim.sub','',true);
 begin perform public.pitacco_driver_ready_own_orders_count();raise exception 'anonymous accepted';exception when insufficient_privilege then null;end;
end $test$;
rollback;
select 'PASS own-ready count scope, channels, grouping, exclusions and collection';
