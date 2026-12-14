\set ON_ERROR_STOP on
-- Synthetic disposable database only. Never run on the VPS.
do $$ begin
 if current_database() <> 'pitacco_operational_fixture' or to_regclass('public.orders') is not null then
  raise exception 'DISPOSABLE_EMPTY_DATABASE_REQUIRED';
 end if;
end $$;
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create schema pitacco_private;
create table public.stores(id uuid primary key);
create table public.orders(
 id uuid primary key default gen_random_uuid(),store_id uuid not null references public.stores,
 channel text not null,source text not null,status text not null,preparation_status text not null,
 gross numeric not null,fees numeric not null default 0,request_id uuid unique,receipt jsonb,accepted_at timestamptz
);
create table public.deliveries(order_id uuid);
create table public.print_jobs(order_id uuid);
create table public.operation_audit(store_id uuid,order_id uuid,action text,details jsonb);
create table pitacco_private.food99_production_pilot(
 store_id uuid primary key,enabled boolean not null,cutover_at timestamptz not null,
 partner_status_enabled boolean not null
);
create table pitacco_private.food99_production_admissions(
 store_id uuid,provider_order_id text,request_id uuid unique,order_id uuid unique references public.orders,
 event_digest text unique,primary key(store_id,provider_order_id)
);
create function pitacco_private.control_store_order_gate(uuid) returns jsonb language sql as
$$ select '{"orders_blocked":"false","plan_access":"ready"}'::jsonb $$;
insert into public.stores values('8732707e-e0e4-47af-b930-3e7d2d9042b9');
insert into pitacco_private.food99_production_pilot values('8732707e-e0e4-47af-b930-3e7d2d9042b9',true,now()-interval '1 day',true);
\ir 99food-operational-admission-candidate.sql
begin;
do $test$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 req uuid:=gen_random_uuid(); epoch bigint:=extract(epoch from clock_timestamp())::bigint;
 r jsonb:=jsonb_build_object(
 'source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
 'provider_app_id','5764607618813790295','provider_shop_id','5764608224175853542',
 'provider_app_shop_id',s::text,'external_order_id','991234567890001','display_number','9001','external_order_number','9001',
 'provider_status',100,'logistics','loja','provider_operational_verified',true,'provider_finance_state','unreconciled',
 'provider_payment_review',true,'provider_settlement_unverified',true,'payment_status','unknown',
 'payment',null,'payment_online',null,'payment_on_delivery',null,'collect_on_delivery',null,'amount_to_collect',null,
 'items',jsonb_build_array(jsonb_build_object('name','Synthetic item','quantity',2)));
 result jsonb; id1 uuid;
begin
 begin
  perform pitacco_private.food99_production_admit_operational(s,req,repeat('a',64),epoch,r);
  raise exception 'EXPECTED_DISABLED';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;
 end;
 update pitacco_private.food99_production_pilot set operational_admission_enabled=true where store_id=s;
 result:=pitacco_private.food99_production_admit_operational(s,req,repeat('a',64),epoch,r);
 if result->>'status' is distinct from 'admitted' then raise exception 'EXPECTED_ADMITTED';end if;
 id1:=(result->>'order_id')::uuid;
 if not exists(select 1 from public.orders where id=id1 and status='pending' and gross is null and fees is null) then raise exception 'EXPECTED_UNKNOWN_AMOUNTS';end if;
 result:=pitacco_private.food99_production_admit_operational(s,req,repeat('a',64),epoch,r);
 if result->>'status' is distinct from 'duplicate' or (result->>'order_id')::uuid is distinct from id1 then raise exception 'EXPECTED_DUPLICATE';end if;
 if (select count(*) from public.orders)<>1 then raise exception 'DUPLICATE_ORDER';end if;
 begin
  update public.orders set gross=0,fees=0 where id=id1;
  raise exception 'EXPECTED_UNVERIFIED_MONEY_REJECTED';
 exception when check_violation then null;end;
 begin
  insert into public.orders(store_id,channel,source,status,preparation_status,gross,fees)
  values(s,'local','proprio','pending','preparing',null,null);
  raise exception 'EXPECTED_OTHER_SOURCE_REJECTED';
 exception when check_violation then null;end;
 if has_function_privilege('authenticated','pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)','EXECUTE') then raise exception 'CLIENT_RPC_EXPOSED';end if;
 r:=r||jsonb_build_object('external_order_id','991234567890002','external_order_number','9002','display_number','9002',
 'provider_status',200,'provider_recovery_observed_epoch',epoch,'logistics','marketplace');
 result:=pitacco_private.food99_production_admit_operational(s,gen_random_uuid(),repeat('b',64),epoch,r);
 if result->>'status' is distinct from 'admitted' or not exists(select 1 from public.orders where id=(result->>'order_id')::uuid and status='accepted' and accepted_at is not null) then raise exception 'EXPECTED_RECOVERED_ACCEPTED';end if;
 if (select count(*) from public.orders)<>2 or (select count(*) from pitacco_private.food99_operational_finance)<>2 then raise exception 'EXPECTED_ATOMIC_RECORDS';end if;
 if exists(select 1 from public.deliveries) or exists(select 1 from public.print_jobs) then raise exception 'UNEXPECTED_EFFECT';end if;
end $test$;
set constraints all immediate;
rollback;
select 'OPERATIONAL_FIXTURE_OK' as result;

\ir 99food-historical-recovery-journal.sql
begin;
do $history$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 req uuid:=gen_random_uuid(); ep bigint:=extract(epoch from clock_timestamp())::bigint;
 h jsonb; answer jsonb;
begin
 h:=jsonb_build_object('store_id',s,'provider_order_id','991234567890003','request_id',req,'event_digest',repeat('c',64),
  'event_timestamp',ep-300,'observed_epoch',ep,'provider_status',600,'mode','platform','display_number','9003',
  'original_items',jsonb_build_array(jsonb_build_object('name','synthetic','quantity',1)),
  'final_items',jsonb_build_array(jsonb_build_object('name','synthetic','quantity',1)),
  'original_finance_cents',jsonb_build_object('order_price',3990),
  'final_finance_cents',jsonb_build_object('order_price',3990),'merchant_settlement_cents',null,
  'historical_only',true,'reopen_allowed',false,'print_allowed',false,'courier_assignment_allowed',false,
  'collection_authorized',false,'accounting_authorized',false,'database_write_allowed',false);
 answer:=pitacco_private.food99_capture_historical(h);
 if answer->>'status' is distinct from 'captured' then raise exception 'HISTORY_CAPTURE_FAILED';end if;
 answer:=pitacco_private.food99_capture_historical(h);
 if answer->>'status' is distinct from 'already_captured' then raise exception 'HISTORY_DEDUP_FAILED';end if;
 begin
  perform pitacco_private.food99_capture_historical(h||jsonb_build_object('provider_status',200));
  raise exception 'EXPECTED_NONTERMINAL_REJECTED';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_HISTORY_INVALID' then raise;end if;
 end;
 begin
  perform pitacco_private.food99_capture_historical(h||jsonb_build_object('collection_authorized',true));
  raise exception 'EXPECTED_COLLECTION_REJECTED';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_HISTORY_INVALID' then raise;end if;
 end;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,fees,request_id,receipt)
 values(s,'99Food','99food','accepted','ready',10,0,gen_random_uuid(),jsonb_build_object('external_order_id','991234567890004'));
 answer:=pitacco_private.food99_capture_historical(h||jsonb_build_object('provider_order_id','991234567890004',
  'request_id',gen_random_uuid(),'event_digest',repeat('d',64)));
 if answer->>'status' is distinct from 'already_order' then raise exception 'HISTORY_ORDER_DEDUP_FAILED';end if;
 if (select count(*) from pitacco_private.food99_historical_recovery)<>1
 or (select count(*) from public.orders)<>1
 or exists(select 1 from public.deliveries) or exists(select 1 from public.print_jobs) or exists(select 1 from public.operation_audit)
 then raise exception 'HISTORY_UNEXPECTED_OPERATIONAL_EFFECT';end if;
 if has_function_privilege('authenticated','pitacco_private.food99_capture_historical(jsonb)','EXECUTE')
 or has_table_privilege('authenticated','pitacco_private.food99_historical_recovery','SELECT')
 then raise exception 'HISTORY_PUBLIC_ACCESS';end if;
end $history$;
rollback;
select 'HISTORICAL_JOURNAL_FIXTURE_OK' as result;
