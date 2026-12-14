-- CANDIDATE ONLY: apply in a rollback trial, not in production.
-- Preserves the active admission function and all existing triggers.
-- No enabling statement is included. Financial consumers and actions must
-- pass compatibility tests before the operator ever enables this path.
begin;
alter table pitacco_private.food99_production_pilot
 add column if not exists operational_admission_enabled boolean not null default false;

create table if not exists pitacco_private.food99_operational_finance(
 order_id uuid primary key references public.orders(id) deferrable initially deferred,
 store_id uuid not null references public.stores(id),
 provider_order_id text not null check(provider_order_id ~ '^[1-9][0-9]{0,18}$'),
 request_id uuid not null unique,
 event_digest text not null unique check(event_digest ~ '^[a-f0-9]{64}$'),
 state text not null default 'unreconciled' check(state in ('unreconciled','verified')),
 created_at timestamptz not null default clock_timestamp(),
 unique(store_id,provider_order_id)
);
alter table pitacco_private.food99_operational_finance enable row level security;
revoke all on pitacco_private.food99_operational_finance from public,anon,authenticated,service_role;

-- Protect the null representation with an authoritative private record.
-- All other order sources continue to require the original non-null amounts.
create or replace function pitacco_private.food99_operational_finance_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare f pitacco_private.food99_operational_finance%rowtype;
begin
 select * into f from pitacco_private.food99_operational_finance where order_id=new.id;
 if found then
  if f.store_id is distinct from new.store_id or f.request_id is distinct from new.request_id
   or new.source is distinct from '99food'
   or new.receipt->>'environment' is distinct from 'production'
   or new.receipt->>'external_order_id' is distinct from f.provider_order_id
   or new.receipt->>'provider_app_id' is distinct from '5764607618813790295'
   or new.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
   or new.receipt->>'provider_app_shop_id' is distinct from new.store_id::text
   or new.receipt->'is_test' is distinct from 'false'::jsonb
   or new.receipt->'test' is distinct from 'false'::jsonb
   or new.receipt->'provider_sandbox' is distinct from 'false'::jsonb
   then raise exception '99FOOD_OPERATIONAL_IDENTITY' using errcode='23514';end if;
  if f.state='unreconciled' then
   if new.gross is not null or new.fees is not null
    or new.receipt->>'provider_finance_state' is distinct from 'unreconciled'
    or new.receipt->'provider_operational_verified' is distinct from 'true'::jsonb
    or new.receipt->'provider_payment_review' is distinct from 'true'::jsonb
    or new.receipt->>'payment_status' is distinct from 'unknown'
    or new.receipt->>'payment' is not null or new.receipt->>'amount_to_collect' is not null
    or new.receipt->>'payment_online' is not null or new.receipt->>'payment_on_delivery' is not null
    or new.receipt->>'collect_on_delivery' is not null
    then raise exception '99FOOD_UNVERIFIED_MONEY' using errcode='23514';end if;
  elsif new.gross is null or new.fees is null
    or new.receipt->>'provider_finance_state' is distinct from 'verified'
    then raise exception '99FOOD_VERIFIED_MONEY_REQUIRED' using errcode='23514';
  end if;
 elsif new.gross is null or new.fees is null or new.receipt->>'provider_finance_state'='unreconciled'
  then raise exception '99FOOD_UNAUTHORIZED_UNKNOWN_MONEY' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_operational_finance_guard() from public,anon,authenticated,service_role;
drop trigger if exists zz_food99_operational_finance_guard on public.orders;
create trigger zz_food99_operational_finance_guard before insert or update on public.orders
 for each row execute function pitacco_private.food99_operational_finance_guard();

alter table public.orders alter column gross drop not null,alter column fees drop not null;
alter table public.orders add constraint food99_operational_unknown_amounts
 check ((gross is not null and fees is not null)
 or (gross is null and fees is null and source='99food'
 and coalesce(receipt->>'provider_finance_state'='unreconciled',false)));

-- Explicitly separate, private, host-only entry. Scope and freshness mirror
-- the live admission contract, sharing the same lock and deduplication table.
create or replace function pitacco_private.food99_production_admit_operational(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare oid text; prev pitacco_private.food99_production_admissions%rowtype;
 cutoff timestamptz; recovered boolean; new_order uuid; existing public.orders%rowtype;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 then raise exception '99FOOD_OPERATIONAL_SCOPE';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled and operational_admission_enabled for share;
 if not found then raise exception '99FOOD_OPERATIONAL_DISABLED';end if;
 recovered:=coalesce(p_receipt->'provider_status'='200'::jsonb,false);
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-(case when recovered then 86400 else 250 end)
 or p_event_time>extract(epoch from clock_timestamp())+30
 or (recovered and (coalesce(p_receipt->>'provider_recovery_observed_epoch','')!~'^[0-9]{10}$'
 or (p_receipt->>'provider_recovery_observed_epoch')::numeric not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5))
 then raise exception '99FOOD_OPERATIONAL_EVENT';end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace','retirada')
 or (p_receipt->'provider_status' is distinct from '100'::jsonb and not recovered)
 or p_receipt->'provider_operational_verified' is distinct from 'true'::jsonb
 or p_receipt->>'provider_finance_state' is distinct from 'unreconciled'
 or p_receipt->'provider_payment_review' is distinct from 'true'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 then raise exception '99FOOD_OPERATIONAL_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items') not between 1 and 500
 then raise exception '99FOOD_OPERATIONAL_ITEMS';end if;
 if p_receipt->>'logistics'='marketplace' and not exists(
 select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled)
 then raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_OPERATIONAL_ID';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
 (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_CONFLICT';end if;
 new_order:=gen_random_uuid();
 insert into pitacco_private.food99_operational_finance(order_id,store_id,provider_order_id,request_id,event_digest)
 values(new_order,p_store,oid,p_request,p_event_digest);
 insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,fees,request_id,receipt)
 values(new_order,p_store,'99Food','99food','pending','preparing',null,null,p_request,p_receipt);
 select * into existing from public.orders where id=new_order;
 if not found or existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is not null or existing.fees is not null or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_OPERATIONAL_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 if recovered then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_accept_confirmed_at',clock_timestamp(),'provider_recovered_accepted',true)
  where id=new_order;
  if not exists(select 1 from public.orders where id=new_order and status='accepted' and preparation_status='preparing')
   then raise exception '99FOOD_RECOVERY_STATE';end if;
 end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,new_order,'99food_operational_admitted',jsonb_build_object('provider_status',p_receipt->'provider_status','financial_reconciliation','automatic'));
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
commit;
