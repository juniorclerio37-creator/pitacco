\set ON_ERROR_STOP on
-- Disposable fixture: exercises candidate DDL against PostgreSQL, not the live schema.
-- Never run against a live DB. Only CI DB named pitacco_queue_return_test.
do $$begin if current_database()<>'pitacco_queue_return_test' then raise exception 'Isolated database required';end if;end$$;
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema pitacco_private;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create function public.pitacco_courier_session_ready() returns boolean language sql stable as $$select auth.uid() is not null$$;
create function public.pitacco_courier_test_access(uuid,uuid) returns boolean language sql stable as $$select false$$;
create table public.stores(id uuid primary key);
create table public.couriers(id uuid primary key,store_id uuid,user_id uuid,active boolean,fleet_type text);
create table public.orders(id uuid primary key,store_id uuid,status text,preparation_status text,source text,receipt jsonb);
create table public.delivery_batches(id uuid primary key,store_id uuid,courier_id uuid,departed_at timestamptz,completed_at timestamptz);
create table public.deliveries(id uuid primary key,store_id uuid,order_id uuid,courier_id uuid,batch_id uuid,status text,source text,logistics_provider text,collected_at timestamptz,arrived_at timestamptz,capacity_released_at timestamptz,delivery_code_verified_at timestamptz,external_delivery_status text,manual_dispatch_hold boolean default false,updated_at timestamptz default now());
create table public.operation_audit(store_id uuid,order_id uuid,actor uuid,action text,details jsonb);
create table pitacco_private.courier_store_arrivals(delivery_id uuid primary key,courier_id uuid,arrived_at timestamptz);
create table pitacco_private.ifood_courier_dispatch(delivery_id uuid primary key,state text);
create table pitacco_private.ifood_order_links(order_id uuid,merchant_id uuid);
create table pitacco_private.ifood_merchants(merchant_id uuid,store_id uuid,enabled boolean);
create table pitacco_private.food99_production_admissions(order_id uuid,store_id uuid,provider_order_id text);
create table pitacco_private.food99_production_actions(order_id uuid,store_id uuid,action text,state text,provider_errno integer,provider_status integer);
create table pitacco_private.food99_production_own_journal(order_id uuid,action text,state text);
create function public.is_store_manager(s uuid) returns boolean language sql stable as $$select s='00000000-0000-4000-8000-000000000001'::uuid and auth.uid()='00000000-0000-4000-8000-000000000009'::uuid$$;
-- Existing RPC contracts are stubs in this isolated candidate-only test.
create function public.pitacco_driver_depart(b uuid) returns void language sql as $$update public.deliveries set status='retirada' where batch_id=b and status='aceita'$$;
create function public.pitacco_driver_depart_single(d uuid) returns void language sql as $$update public.deliveries set status='retirada' where id=d and status='aceita'$$;
create function public.dg_assign_route(d uuid,c uuid,confirmed boolean,automatic boolean) returns uuid language plpgsql as $$begin update public.deliveries set courier_id=c,status='atribuida' where id=d;return d;end$$;
create function pitacco_private.group_auto_one(s uuid) returns uuid language plpgsql as $a$
declare q record;
begin
 for q in select d.id did,c.id cid from public.deliveries d join public.couriers c on c.store_id=s
 where d.store_id=s and d.status='pendente' and d.courier_id is null order by d.id,c.id limit 25
 loop return public.dg_assign_route(q.did,q.cid,true,true);end loop;
 return null;
end $a$;
\ir ../docs/sql/courier-pickup-group-and-queue-return-candidate.sql
begin;
do $t$
declare s uuid:='00000000-0000-4000-8000-000000000001'; other_store uuid:=gen_random_uuid();
 c uuid:='00000000-0000-4000-8000-000000000002'; c2 uuid:='00000000-0000-4000-8000-000000000003';
 actor uuid:=gen_random_uuid(); actor2 uuid:=gen_random_uuid(); manager uuid:='00000000-0000-4000-8000-000000000009';
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); z uuid:=gen_random_uuid(); o1 uuid:=gen_random_uuid(); o2 uuid:=gen_random_uuid(); o3 uuid:=gen_random_uuid(); req uuid:=gen_random_uuid(); req2 uuid:=gen_random_uuid(); batch uuid:=gen_random_uuid();
begin
 insert into stores values(s),(other_store);
 insert into couriers values(c,s,actor,true,'propria'),(c2,s,actor2,true,'propria');
 insert into orders values(o1,s,'accepted','ready','proprio','{"logistics":"loja"}'),(o2,s,'accepted','ready','proprio','{"logistics":"loja"}'),(o3,s,'accepted','ready','proprio','{"logistics":"loja"}');
 insert into delivery_batches(id,store_id,courier_id) values(batch,s,c);
 insert into deliveries(id,store_id,order_id,courier_id,batch_id,status,source,logistics_provider)
 values(a,s,o1,c,batch,'atribuida','proprio','loja'),(b,s,o2,c,batch,'atribuida','proprio','loja'),(z,s,o3,c,batch,'atribuida','proprio','loja');
 perform set_config('request.jwt.claim.sub',actor2::text,true);
 begin perform pitacco_driver_return_to_queue(a,c,req);raise exception 'Unauthorized return accepted';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 if not pitacco_driver_return_to_queue(a,c,req) then raise exception 'Return failed';end if;
 if not pitacco_driver_return_to_queue(a,c,req) then raise exception 'Replay failed';end if;
 if (select count(*) from operation_audit where action='courier_returned_to_queue')<>1 then raise exception 'Duplicate audit';end if;
 if not exists(select 1 from deliveries where id=a and courier_id is null and batch_id is null and status='pendente') or (select count(*) from deliveries where id in (b,z) and courier_id=c and batch_id=batch and status='atribuida')<>2 then raise exception 'Return affected siblings';end if;
 if not pitacco_private.courier_queue_return_blocked(a,c) or pitacco_private.courier_queue_return_blocked(a,c2) then raise exception 'Wrong courier eligibility';end if;
 begin update deliveries set courier_id=c where id=a;raise exception 'Immediate reassignment accepted';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub',manager::text,true);
 if (select count(*) from pitacco_merchant_queue_returns(s))<>1 then raise exception 'Queue notice missing';end if;
 begin perform pitacco_merchant_queue_returns(other_store);raise exception 'Cross-store notice read accepted';exception when insufficient_privilege then null;end;
 perform pitacco_private.group_auto_one(s);
 if not exists(select 1 from deliveries where id=a and courier_id=c2) then raise exception 'Other courier not assigned';end if;
 if exists(select 1 from pitacco_merchant_queue_returns(s)) then raise exception 'Notice persisted after allocation';end if;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform pitacco_driver_store_arrive_group(s,c,array[b,z]);
 if (select count(*) from pitacco_driver_store_arrival_snapshot())<>2 then raise exception 'Group arrival not recorded';end if;
 -- A fresh stop inserted after arrival is not automatically confirmed.
 insert into deliveries(id,store_id,order_id,courier_id,batch_id,status,source,logistics_provider)
 values(req2,s,o1,c,batch,'atribuida','proprio','loja');
 if exists(select 1 from pitacco_driver_store_arrival_snapshot() where delivery_id=req2) then raise exception 'New assignment inherited arrival';end if;
 perform set_config('request.jwt.claim.sub',manager::text,true);
 if (select count(*) from pitacco_merchant_courier_store_arrivals(s))<>2 then raise exception 'Merchant sees unconfirmed arrival';end if;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 delete from deliveries where id=req2;
 begin perform pitacco_driver_return_to_queue(b,c,req2);raise exception 'Post-arrival return accepted';exception when invalid_parameter_value then null;end;
 begin perform pitacco_driver_depart_group(s,c,array[b,z]);raise exception 'Uncollected departure accepted';exception when raise_exception then if SQLERRM='Uncollected departure accepted' then raise;end if;end;
 update deliveries set collected_at=now(),status='aceita' where id=b;
 begin perform pitacco_driver_depart_group(s,c,array[b,z]);raise exception 'Partial departure accepted';exception when raise_exception then if SQLERRM='Partial departure accepted' then raise;end if;end;
 update deliveries set collected_at=now(),status='aceita' where id=z;
 perform pitacco_driver_depart_group(s,c,array[b,z]);
 if (select count(*) from deliveries where id in(b,z) and status='retirada')<>2 then raise exception 'Group departure failed';end if;
 update deliveries set status='entregue' where id=b;
 if not pitacco_private.courier_queue_return_blocked(a,c) then raise exception 'Block lifted too early';end if;
 update deliveries set status='entregue' where id=z;
 if pitacco_private.courier_queue_return_blocked(a,c) then raise exception 'Block not lifted';end if;
 if (select count(*) from orders where status='accepted' and preparation_status='ready')<>3 then raise exception 'Order status mutated';end if;
end $t$;
do $provider$
declare s uuid:='00000000-0000-4000-8000-000000000001'; c uuid:='00000000-0000-4000-8000-000000000002';
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); m uuid:=gen_random_uuid(); oi uuid:=gen_random_uuid(); onine uuid:=gen_random_uuid();
 req uuid:=gen_random_uuid(); actor uuid;
begin
 select user_id into actor from couriers where id=c;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 insert into orders values
 (oi,s,'accepted','ready','ifood','{"logistics":"loja","ifood_status":"READY_TO_PICKUP"}'),
 (onine,s,'accepted','ready','99food','{"logistics":"loja","environment":"production","is_test":false,"test":false,"provider_sandbox":false,"provider_status":400,"external_order_id":"1000001"}');
 insert into deliveries(id,store_id,order_id,courier_id,status,source,logistics_provider)
 values(a,s,oi,c,'atribuida','ifood','loja'),(b,s,onine,c,'atribuida','99food','loja');
 insert into pitacco_private.ifood_order_links values(oi,m);
 insert into pitacco_private.ifood_merchants values(m,s,true);
 if not pitacco_private.courier_queue_channel_eligible(a) then raise exception 'iFood own ready not eligible';end if;
 if not exists(select 1 from pitacco_driver_queue_return_eligible() where delivery_id=a) then raise exception 'iFood eligible snapshot absent';end if;
 insert into pitacco_private.ifood_courier_dispatch values(a,'uncertain');
 if pitacco_private.courier_queue_channel_eligible(a) then raise exception 'iFood dispatch uncertainty ignored';end if;
 delete from pitacco_private.ifood_courier_dispatch where delivery_id=a;
 update orders set receipt=receipt||'{"ifood_status":"DISPATCHED"}'::jsonb where id=oi;
 if pitacco_private.courier_queue_channel_eligible(a) then raise exception 'Dispatched iFood eligible';end if;
 update orders set receipt=receipt||'{"ifood_status":"READY_TO_PICKUP"}'::jsonb where id=oi;
 insert into pitacco_private.food99_production_admissions values(onine,s,'1000001');
 insert into pitacco_private.food99_production_actions values(onine,s,'ready','committed',0,400);
 if pitacco_private.courier_queue_channel_eligible(b) then raise exception '99Food enabled by default';end if;
 -- Isolated test flag only; no production enablement.
 insert into pitacco_private.courier_queue_marketplace_gates values(s,'99food',true);
 if not pitacco_private.courier_queue_channel_eligible(b) then raise exception '99Food ready-only evidence rejected';end if;
 insert into pitacco_private.food99_production_own_journal values(onine,'dispatch','reserved');
 if pitacco_private.courier_queue_channel_eligible(b) then raise exception '99Food pending external dispatch ignored';end if;
 delete from pitacco_private.food99_production_own_journal where order_id=onine;
 update deliveries set logistics_provider='marketplace' where id=b;
 if pitacco_private.courier_queue_channel_eligible(b) then raise exception '99Food native logistics eligible';end if;
 update deliveries set logistics_provider='loja' where id=b;
 if not pitacco_driver_return_to_queue(a,c,req) then raise exception 'iFood local return failed';end if;
 if not exists(select 1 from deliveries where id=a and status='pendente' and courier_id is null) then raise exception 'iFood not queued';end if;
 if (select receipt->>'ifood_status' from orders where id=oi)<>'READY_TO_PICKUP' then raise exception 'iFood status mutated';end if;
end $provider$;
rollback;
select 'PASS: isolated queue return, exclusion, merchant notice, arrival and departure';
