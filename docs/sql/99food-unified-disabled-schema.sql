\set ON_ERROR_STOP on
-- DDL compatibility rehearsal only. Does not insert/update/delete orders,
-- deliveries, payments or pilots; no provider API calls or new notifications.
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='20s';
DO $pre$
BEGIN
 IF to_regclass('pitacco_private.food99_operational_finance') IS NOT NULL
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot p
 WHERE coalesce(to_jsonb(p)->>'operational_admission_enabled','false')<>'false')
 THEN RAISE EXCEPTION 'CANDIDATE_ALREADY_PRESENT_OR_ENABLED';END IF;
END $pre$;
CREATE TEMP TABLE preserved_native_orders ON COMMIT DROP AS
SELECT id,store_id,request_id,receipt,
 pitacco_private.food99_native_financial_basis(receipt) AS old_basis
FROM public.orders WHERE source='99food' AND receipt->>'logistics'='marketplace'
ORDER BY created_at DESC LIMIT 100;
-- BEGIN CANDIDATE 99food-operational-admission-candidate.sql
-- CANDIDATE ONLY: apply in a rollback trial, not in production.
-- Preserves the active admission function and all existing triggers.
-- No enabling statement is included. Financial consumers and actions must
-- pass compatibility tests before the operator ever enables this path.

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

-- END CANDIDATE 99food-operational-admission-candidate.sql

-- BEGIN CANDIDATE 99food-operational-payment-candidate.sql
-- Candidate ONLY. Operational payment is an independent, host-verified
-- transition. It must not mark accounting verified or populate gross/fees.

alter table pitacco_private.food99_operational_finance
 add column if not exists operational_payment_patch jsonb,
 add column if not exists operational_payment_verified_at timestamptz;

create or replace function pitacco_private.food99_operational_finance_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare f pitacco_private.food99_operational_finance%rowtype; k text;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 select * into f from pitacco_private.food99_operational_finance where order_id=new.id;
 if found then
  if f.store_id is distinct from new.store_id or f.request_id is distinct from new.request_id
   or new.source is distinct from '99food' or new.receipt->>'source' is distinct from '99food'
   or new.receipt->>'environment' is distinct from 'production'
   or new.receipt->>'external_order_id' is distinct from f.provider_order_id
   or new.receipt->>'provider_app_id' is distinct from '5764607618813790295'
   or new.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
   or new.receipt->>'provider_app_shop_id' is distinct from new.store_id::text
   or new.receipt->'is_test' is distinct from 'false'::jsonb
   or new.receipt->'test' is distinct from 'false'::jsonb
   or new.receipt->'provider_sandbox' is distinct from 'false'::jsonb
   then raise exception '99FOOD_OPERATIONAL_IDENTITY' using errcode='23514';end if;
  if tg_op='UPDATE' and (old.receipt->'items' is distinct from new.receipt->'items'
   or old.receipt->'logistics' is distinct from new.receipt->'logistics'
   or old.receipt->'display_number' is distinct from new.receipt->'display_number')
   then raise exception '99FOOD_OPERATIONAL_CONTENT_CHANGED' using errcode='23514';end if;
  if f.state='unreconciled' then
   if new.gross is not null or new.fees is not null
    or new.receipt->>'provider_finance_state' is distinct from 'unreconciled'
    or new.receipt->'provider_operational_verified' is distinct from 'true'::jsonb
    or new.receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
    then raise exception '99FOOD_UNVERIFIED_MONEY' using errcode='23514';end if;
   if f.operational_payment_patch is null then
    if new.receipt->'provider_payment_review' is distinct from 'true'::jsonb
    or new.receipt->>'payment_status' is distinct from 'unknown'
    or new.receipt->>'payment' is not null or new.receipt->>'amount_to_collect' is not null
    or new.receipt->>'payment_online' is not null or new.receipt->>'payment_on_delivery' is not null
    or new.receipt->>'collect_on_delivery' is not null
    or new.receipt->'provider_operational_payment_verified'='true'::jsonb
    then raise exception '99FOOD_UNVERIFIED_PAYMENT' using errcode='23514';end if;
   else
    foreach k in array keys loop
     if new.receipt->k is distinct from f.operational_payment_patch->k then
      raise exception '99FOOD_OPERATIONAL_PAYMENT_CHANGED' using errcode='23514';
     end if;
    end loop;
   end if;
  elsif new.gross is null or new.fees is null
    or new.receipt->>'provider_finance_state' is distinct from 'verified'
    then raise exception '99FOOD_VERIFIED_MONEY_REQUIRED' using errcode='23514';
  end if;
 elsif new.gross is null or new.fees is null or new.receipt->>'provider_finance_state'='unreconciled'
  or new.receipt->'provider_operational_payment_verified'='true'::jsonb
  then raise exception '99FOOD_UNAUTHORIZED_UNKNOWN_MONEY' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_operational_finance_guard() from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_verify_operational_payment(p jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $payment$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; ps integer; patch jsonb; r jsonb; method text; channel bigint;
 amount numeric; change numeric;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'accounting_authorized' is distinct from 'false'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 or coalesce(p->>'provider_status','') not in ('100','200','400','500','600')
 or jsonb_typeof(p->'payment_patch') is distinct from 'object'
 then raise exception 'OP_PAYMENT_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 ps:=(p->>'provider_status')::integer;patch:=p->'payment_patch';
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 or exists(select 1 from jsonb_object_keys(patch) k where not(k=any(keys)))
 or patch->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or patch->'provider_payment_review' is distinct from 'false'::jsonb
 or jsonb_typeof(patch->'payment_online') is distinct from 'boolean'
 or jsonb_typeof(patch->'collect_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'provider_platform_payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'amount_to_collect') is distinct from 'number'
 or jsonb_typeof(patch->'provider_pay_channel') is distinct from 'number'
 or coalesce(patch->>'provider_pay_channel','')!~'^[1-9][0-9]{0,12}$'
 then raise exception 'OP_PAYMENT_PATCH';end if;
 method:=patch->>'payment';channel:=(patch->>'provider_pay_channel')::bigint;
 amount:=(patch->>'amount_to_collect')::numeric;
 if amount<0 or amount>10000000000 or amount<>round(amount,2) then raise exception 'OP_PAYMENT_AMOUNT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 select * into f from pitacco_private.food99_operational_finance where store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'OP_PAYMENT_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->>'environment' is distinct from 'production'
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s
 and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'OP_PAYMENT_IDENTITY';end if;
 if f.operational_payment_patch is not null then
  if f.operational_payment_patch is distinct from patch then raise exception 'OP_PAYMENT_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null
 or o.status not in ('pending','accepted')
 or (o.preparation_status='completed' and not (o.status='accepted' and o.receipt->>'logistics'='marketplace' and ps=600))
 or (ps=600 and not (o.status='accepted' and o.preparation_status='completed' and o.receipt->>'logistics'='marketplace'))
 or o.receipt->'provider_status' is distinct from to_jsonb(ps)
 or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'OP_PAYMENT_LOCAL_STATE';end if;
 if patch->'payment_online'='true'::jsonb then
  if not coalesce(method in ('PIX','ONLINE') and patch->>'payment_status'='paid'
   and amount=0 and patch->'collect_on_delivery'='false'::jsonb
   and patch->'payment_on_delivery'='false'::jsonb and patch->'provider_platform_payment_on_delivery'='false'::jsonb
   and not (patch ? 'change_for') and not (patch ? 'provider_platform_store_collection'),false)
  then raise exception 'OP_PAYMENT_ONLINE';end if;
 elsif channel not in (153,154,262,263,264) or method is distinct from (case when channel=153 then 'CASH' else 'card_on_delivery' end)
 or patch->>'payment_status' is distinct from 'pending'
 then raise exception 'OP_PAYMENT_OFFLINE';
 elsif o.receipt->>'logistics'='loja' then
  if amount<=0 or patch->'collect_on_delivery' is distinct from 'true'::jsonb
  or patch->'payment_on_delivery' is distinct from 'true'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'false'::jsonb
  or patch ? 'provider_platform_store_collection' then raise exception 'OP_PAYMENT_OWN';end if;
  if patch ? 'change_for' then
   if jsonb_typeof(patch->'change_for') is distinct from 'number' or channel<>153 then raise exception 'OP_PAYMENT_CHANGE';end if;
   change:=(patch->>'change_for')::numeric;
   if change<amount or change>10000000000 or change<>round(change,2) then raise exception 'OP_PAYMENT_CHANGE';end if;
  end if;
 elsif o.receipt->>'logistics'='marketplace' then
  if amount<>0 or patch->'collect_on_delivery' is distinct from 'false'::jsonb
  or patch->'payment_on_delivery' is distinct from 'false'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'true'::jsonb
  or jsonb_typeof(patch->'provider_platform_store_collection') is distinct from 'number'
  or (patch->>'provider_platform_store_collection')::numeric<=0 or patch ? 'change_for'
  then raise exception 'OP_PAYMENT_PLATFORM';end if;
 else raise exception 'OP_PAYMENT_MODE';end if;
 if coalesce(o.receipt->>'logistics','') not in ('loja','marketplace') then raise exception 'OP_PAYMENT_MODE';end if;
 r:=(o.receipt-keys)||patch;
 update pitacco_private.food99_operational_finance
 set operational_payment_patch=patch,operational_payment_verified_at=clock_timestamp() where order_id=o.id;
 update public.orders set receipt=r where id=o.id returning * into saved;
 if saved.receipt is distinct from r or saved.gross is not null or saved.fees is not null
 or saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 then raise exception 'OP_PAYMENT_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_operational_payment_verified',jsonb_build_object('accounting_authorized',false));
 return jsonb_build_object('status','verified');
end $payment$;
revoke all on function pitacco_private.food99_verify_operational_payment(jsonb) from public,anon,authenticated,service_role;

-- END CANDIDATE 99food-operational-payment-candidate.sql

-- BEGIN CANDIDATE 99food-operational-payment-queue-candidate.sql
-- Candidate persistent queue for the separate operational payment lane.
-- The pilot switch is never enabled by this file.

alter table pitacco_private.food99_operational_finance
 add column if not exists payment_attempts bigint not null default 0,
 add column if not exists next_payment_at timestamptz not null default clock_timestamp();
create index if not exists food99_operational_payment_due_idx
 on pitacco_private.food99_operational_finance(store_id,next_payment_at,created_at,order_id)
 where state='unreconciled' and operational_payment_patch is null;
create or replace function pitacco_private.food99_claim_operational_payment()
returns jsonb language plpgsql security invoker set search_path='' as $claim$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype;
begin
 if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.food99_operational_finance q
 join public.orders p on p.id=q.order_id and p.store_id=q.store_id and p.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.request_id=q.request_id and a.provider_order_id=q.provider_order_id and a.event_digest=q.event_digest
 where q.store_id=s and q.state='unreconciled' and q.operational_payment_patch is null
 and q.next_payment_at<=clock_timestamp() and p.source='99food'
 and p.gross is null and p.fees is null and p.receipt->>'environment'='production'
 and p.receipt->>'external_order_id'=q.provider_order_id
 and p.receipt->>'provider_finance_state'='unreconciled'
 and p.receipt->>'logistics' in ('loja','marketplace')
 and ((p.status in ('pending','accepted') and p.preparation_status<>'completed'
 and p.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
 or (p.status='accepted' and p.preparation_status='completed' and p.receipt->>'logistics'='marketplace' and p.receipt->'provider_status'='600'::jsonb))
 order by q.next_payment_at,q.created_at,q.order_id limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 update pitacco_private.food99_operational_finance set payment_attempts=payment_attempts+1,
 next_payment_at=clock_timestamp()+make_interval(secs=>15*power(2,least(payment_attempts,4))::integer)
 where order_id=f.order_id;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,'event_digest',f.event_digest));
end $claim$;
revoke all on function pitacco_private.food99_claim_operational_payment() from public,anon,authenticated,service_role;

-- END CANDIDATE 99food-operational-payment-queue-candidate.sql

-- BEGIN CANDIDATE 99food-completed-finance-candidate.sql
-- Candidate: final accounting only for orders completed locally AND at 99Food.
-- This is not a payment release and must not be installed before the separate
-- operational-payment journal and terminal synchronization are validated.

alter table pitacco_private.food99_operational_finance
 add column if not exists reconciled_at timestamptz,
 add column if not exists reconciliation_patch jsonb;

create or replace function pitacco_private.food99_finalize_completed_finance(p jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $final$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; k text;
 sub bigint; disc bigint; dd bigint; freight bigint; service bigint; sf bigint; total bigint; base bigint; g bigint;
 r jsonb; patch jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'provider_status' is distinct from '600'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or p->'merchant_settlement_cents' is distinct from 'null'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 then raise exception 'FINAL_FINANCE_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 then raise exception 'FINAL_FINANCE_FRESHNESS';end if;
 foreach k in array array['subtotal_cents','discount_cents','delivery_discount_cents','base_cents','gross_cents'] loop
  if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 foreach k in array array['freight_cents','service_cents','store_freight_cents','customer_total_cents'] loop
  if p->k is distinct from 'null'::jsonb and (jsonb_typeof(p->k) is distinct from 'number'
    or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000)
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 sub:=(p->>'subtotal_cents')::bigint;disc:=(p->>'discount_cents')::bigint;dd:=(p->>'delivery_discount_cents')::bigint;
 freight:=(p->>'freight_cents')::bigint;service:=(p->>'service_cents')::bigint;sf:=(p->>'store_freight_cents')::bigint;total:=(p->>'customer_total_cents')::bigint;
 if sub<=0 or disc>sub then raise exception 'FINAL_FINANCE_PRODUCT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 select * into f from pitacco_private.food99_operational_finance where store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'FINAL_FINANCE_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'completed'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->'provider_status' is distinct from '600'::jsonb
 or o.receipt->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or o.receipt->>'logistics' is distinct from p->>'mode'
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'FINAL_FINANCE_COMPLETION';end if;
 patch:=jsonb_build_object('subtotal',round(sub::numeric/100,2),'discount',round(disc::numeric/100,2),
 'delivery_fee_discount',round(dd::numeric/100,2),'delivery_fee_customer',round(freight::numeric/100,2),
 'provider_service_fee',round(service::numeric/100,2),'provider_store_charged_delivery',round(sf::numeric/100,2),
 'total',round(total::numeric/100,2),'provider_settlement_unverified',true);
 if p->>'mode'='loja' then
  if total is null or freight is null or service is null or total<>sub-disc+freight+service
  then raise exception 'FINAL_FINANCE_OWN_TOTAL';end if;
  if o.receipt->'payment_online'='false'::jsonb and (
   o.receipt#>'{courier_collection,received}' is distinct from 'true'::jsonb
   or jsonb_typeof(o.receipt->'amount_to_collect') is distinct from 'number'
   or (o.receipt->>'amount_to_collect')::numeric*100 is distinct from total)
  then raise exception 'FINAL_FINANCE_COLLECTION';end if;
  if not coalesce(o.receipt->'payment_online'='false'::jsonb or
   (o.receipt->'payment_online'='true'::jsonb and o.receipt->>'payment_status'='paid'),false)
  then raise exception 'FINAL_FINANCE_PAYMENT';end if;
  base:=sub-disc;g:=total;
 elsif p->>'mode'='marketplace' then
  if sf is null then raise exception 'FINAL_FINANCE_NATIVE_FREIGHT';end if;
  base:=greatest(0,sub-disc-dd-sf);g:=base;
  patch:=patch||jsonb_build_object('provider_product_net',round((sub-disc)::numeric/100,2),
   'provider_gross_basis','product_net_after_customer_discount','provider_merchant_rule_basis',round(base::numeric/100,2),
   'provider_merchant_rule_basis_kind','products_minus_item_and_delivery_discounts_minus_store_freight',
   'provider_customer_total',round(total::numeric/100,2),'provider_customer_total_unknown',total is null);
 else raise exception 'FINAL_FINANCE_MODE';end if;
 if base is distinct from (p->>'base_cents')::bigint or g is distinct from (p->>'gross_cents')::bigint
 then raise exception 'FINAL_FINANCE_BASE_CONFLICT';end if;
 if f.state='verified' then
  if f.reconciliation_patch is distinct from patch then raise exception 'FINAL_FINANCE_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'FINAL_FINANCE_LOCAL_STATE';end if;
 r:=o.receipt||patch||jsonb_build_object('provider_finance_state','verified');
 if pitacco_private.commission_product_base_by_source('99food',r) is distinct from base
 or (p->>'mode'='marketplace' and pitacco_private.food99_native_financial_basis(r) is distinct from base)
 then raise exception 'FINAL_FINANCE_LEGACY_BASIS';end if;
 update pitacco_private.food99_operational_finance set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 update public.orders set gross=round(g::numeric/100,2),fees=0,receipt=r where id=o.id returning * into saved;
 if saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 or saved.receipt is distinct from r or saved.gross is distinct from round(g::numeric/100,2) or saved.fees is distinct from 0::numeric
 then raise exception 'FINAL_FINANCE_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_completed_financial_reconciled',jsonb_build_object('base_cents',base,'settlement_verified',false));
 return jsonb_build_object('status','verified');
end $final$;
revoke all on function pitacco_private.food99_finalize_completed_finance(jsonb) from public,anon,authenticated,service_role;

-- END CANDIDATE 99food-completed-finance-candidate.sql

-- BEGIN CANDIDATE 99food-finance-reconciliation-queue-candidate.sql
-- Candidate: bounded host-only queue for completed independent admissions.
-- Admission remains disabled. A lease survives a worker crash and prevents
-- a persistent financial format error from starving newer orders.

alter table pitacco_private.food99_operational_finance
 add column if not exists reconcile_attempts bigint not null default 0,
 add column if not exists next_reconcile_at timestamptz not null default clock_timestamp();
create index if not exists food99_operational_finance_due_idx
 on pitacco_private.food99_operational_finance(store_id,next_reconcile_at,created_at,order_id)
 where state='unreconciled';

create or replace function pitacco_private.food99_claim_finance_reconciliation()
returns jsonb language plpgsql security invoker set search_path='' as $claim$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype; o public.orders%rowtype;
begin
 -- Allow already admitted orders to be reconciled after the intake switch
 -- is disabled. The existing production pilot must still be enabled.
 if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.food99_operational_finance q
 join public.orders p on p.id=q.order_id and p.store_id=q.store_id and p.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.provider_order_id=q.provider_order_id and a.request_id=q.request_id and a.event_digest=q.event_digest
 where q.store_id=s and q.state='unreconciled' and q.next_reconcile_at<=clock_timestamp()
 and p.source='99food' and p.gross is null and p.fees is null
 and p.receipt->>'provider_finance_state'='unreconciled'
 and p.receipt->>'external_order_id'=q.provider_order_id
 and p.receipt->>'environment'='production'
 and p.status='accepted' and p.preparation_status='completed'
 and p.receipt->'provider_status'='600'::jsonb
 and p.receipt->'provider_operational_payment_verified'='true'::jsonb
 order by q.next_reconcile_at,q.created_at,q.order_id limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 select * into strict o from public.orders where id=f.order_id;
 -- 60/120/240/480 seconds, capped at eight minutes.
 update pitacco_private.food99_operational_finance
 set reconcile_attempts=reconcile_attempts+1,
 next_reconcile_at=clock_timestamp()+make_interval(secs=>60*power(2,least(reconcile_attempts,3))::integer)
 where order_id=f.order_id;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,
 'event_digest',f.event_digest,'state',f.state,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object(
 'source',o.source,'environment',o.receipt->'environment',
 'external_order_id',o.receipt->'external_order_id','provider_finance_state',o.receipt->'provider_finance_state',
 'logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status',
 'provider_operational_payment_verified',o.receipt->'provider_operational_payment_verified',
 'provider_pay_channel',o.receipt->'provider_pay_channel','payment_online',o.receipt->'payment_online',
 'payment_status',o.receipt->'payment_status','amount_to_collect',o.receipt->'amount_to_collect',
 'courier_collection',jsonb_build_object('received',o.receipt#>'{courier_collection,received}'))));
end $claim$;
revoke all on function pitacco_private.food99_claim_finance_reconciliation() from public,anon,authenticated,service_role;

-- END CANDIDATE 99food-finance-reconciliation-queue-candidate.sql

-- BEGIN CANDIDATE 99food-native-terminal-independence-candidate.sql
-- Candidate only; install after the private operational admission journal.
-- Keep existing native financial validation for legacy orders. Only an
-- authenticated, journal-linked operational admission is an alternative
-- for terminal native completion. No accounting function is relaxed.

create or replace function pitacco_private.food99_native_completion_eligible(
 p_order uuid,p_store uuid,p_request uuid,p_receipt jsonb
) returns boolean language sql stable security invoker set search_path='' as $eligible$
 select coalesce(
 (p_receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p_receipt) is not null)
 or (
 p_store='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 and p_receipt->>'source'='99food' and p_receipt->>'environment'='production'
 and p_receipt->>'logistics'='marketplace'
 and p_receipt->>'provider_app_id'='5764607618813790295'
 and p_receipt->>'provider_shop_id'='5764608224175853542'
 and p_receipt->>'provider_app_shop_id'=p_store::text
 and p_receipt->'is_test'='false'::jsonb and p_receipt->'test'='false'::jsonb
 and p_receipt->'provider_sandbox'='false'::jsonb
 and p_receipt->>'provider_finance_state'='unreconciled'
 and p_receipt->'provider_operational_verified'='true'::jsonb
 and exists(
  select 1 from pitacco_private.food99_operational_finance f
  join pitacco_private.food99_production_admissions a
   on a.order_id=f.order_id and a.store_id=f.store_id and a.request_id=f.request_id
   and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
  join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
  where f.order_id=p_order and f.store_id=p_store and f.request_id=p_request
  and f.provider_order_id=p_receipt->>'external_order_id' and f.state='unreconciled'
  and o.source='99food' and o.gross is null and o.fees is null
  and o.receipt is not distinct from p_receipt
 )),false)
$eligible$;
revoke all on function pitacco_private.food99_native_completion_eligible(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;

-- Modify exactly two audited call sites, retaining all existing checks on
-- scope, freshness, cancellation, local deliveries and official status.
do $patch$
declare d text; old text; replacement text; target regprocedure; hits integer;
begin
 target:='pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint)'::regprocedure;
 select pg_get_functiondef(target) into strict d;
 old:='pitacco_private.food99_native_financial_basis(p.receipt) is not null';
 replacement:='pitacco_private.food99_native_completion_eligible(p.id,p.store_id,p.request_id,p.receipt)';
 if strpos(d,replacement)=0 then
  hits:=(length(d)-length(replace(d,old,'')))/length(old);
  if hits<>1 or strpos(d,'provider_native_completion_confirmed_at')=0 then raise exception 'NATIVE_COMPLETION_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end if;
 target:='pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)'::regprocedure;
 select pg_get_functiondef(target) into strict d;
 old:='pitacco_private.food99_native_financial_basis(receipt) is not null';
 replacement:='pitacco_private.food99_native_completion_eligible(id,store_id,request_id,receipt)';
 if strpos(d,replacement)=0 then
  hits:=(length(d)-length(replace(d,old,'')))/length(old);
  if hits<>1 or strpos(d,'if p_status=600 and exists(')=0 then raise exception 'NATIVE_PARTNER_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end if;
end $patch$;

-- END CANDIDATE 99food-native-terminal-independence-candidate.sql

-- BEGIN CANDIDATE 99food-native-cancel-independence-candidate.sql
-- Candidate only: apply after journal-backed native eligibility.
-- Retain every pre-existing cancellation, actor, custody and refund check.

do $patch$
declare
 target regprocedure;
 d text;
 old constant text:='pitacco_private.food99_native_financial_basis(o.receipt) is not null';
 replacement constant text:='pitacco_private.food99_native_completion_eligible(o.id,o.store_id,o.request_id,o.receipt)';
begin
 foreach target in array array[
 'pitacco_private.food99_production_can_send(uuid,boolean)'::regprocedure,
 'pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure]
 loop
  select pg_get_functiondef(target) into strict d;
  if strpos(d,replacement)>0 then continue;end if;
  if (length(d)-length(replace(d,old,'')))/length(old)<>1
   or strpos(d,'o.receipt->>''logistics''=''marketplace'' and '||old)=0
   or strpos(d,'provider_status')=0
   or (target='pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure
    and (strpos(d,'99FOOD_PRODUCTION_RETURN_NOT_PRESERVED')=0
     or strpos(d,'provider_refund_review_required')=0
     or strpos(d,'delivery_code_verified_at')=0))
  then raise exception 'NATIVE_CANCEL_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end loop;
end $patch$;
-- Never make the older pre-completion accounting RPC available in this path.
drop function if exists pitacco_private.food99_promote_operational_finance(jsonb);

-- END CANDIDATE 99food-native-cancel-independence-candidate.sql

CREATE TEMP TABLE op_payment_baseline ON COMMIT DROP AS
SELECT id,pitacco_private.courier_payment_details(receipt,gross) AS payment
FROM public.orders
WHERE receipt->>'provider_finance_state' IS DISTINCT FROM 'unreconciled'
ORDER BY created_at DESC LIMIT 200;

DO $patch$
DECLARE
 d text;
 old constant text:='if r->>''source''=''99food'' and r->>''environment''=''production'' and r->>''provider_finance_state''=''unreconciled'' then';
 replacement constant text:=$replacement$
 if r->>'source'='99food' and r->>'environment'='production' and r->>'provider_finance_state'='unreconciled' then
  -- Only the independently verified operational payment may be used.
  -- Do not use total, commission, payment aliases or estimated amounts.
  if r->'provider_operational_payment_verified'='true'::jsonb
   and r->'provider_payment_review'='false'::jsonb
   and r->>'logistics' in ('loja','marketplace')
   and r->'is_test'='false'::jsonb and r->'test'='false'::jsonb and r->'provider_sandbox'='false'::jsonb
   and r->>'provider_app_id'='5764607618813790295'
   and r->>'provider_shop_id'='5764608224175853542'
   and r->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9'
   and jsonb_typeof(r->'amount_to_collect')='number'
   and coalesce(r->>'amount_to_collect','') ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
  then
   amount:=(r->>'amount_to_collect')::numeric;
   if r->'payment_online'='true'::jsonb and r->>'payment' in ('PIX','ONLINE')
    and r->>'payment_status'='paid' and amount=0
    and r->'payment_on_delivery'='false'::jsonb and r->'collect_on_delivery'='false'::jsonb
    and not (r ? 'courier_collection')
   then
    return pg_catalog.jsonb_build_object('state','paid','method',case when r->>'payment'='PIX' then 'Pix' else 'Online' end,
     'amount',0,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
   elsif r->'payment_online'='false'::jsonb and r->>'payment_status' in ('pending','paid')
    and r->>'payment' in ('CASH','card_on_delivery')
    and coalesce(r->>'provider_pay_channel','') in ('153','154','262','263','264')
    and (r->>'payment'='CASH')=(r->>'provider_pay_channel'='153')
   then
    m:=case when r->>'payment'='CASH' then 'Dinheiro' else 'Cartão na entrega' end;
    if r->>'logistics'='marketplace' and amount=0
     and r->'payment_on_delivery'='false'::jsonb and r->'collect_on_delivery'='false'::jsonb
     and r->'provider_platform_payment_on_delivery'='true'::jsonb
     and not (r ? 'courier_collection')
    then
     return pg_catalog.jsonb_build_object('state','no_collect','method','Sem cobrança pelo entregador próprio',
      'amount',null,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
    elsif r->>'logistics'='loja' and amount>0
     and r->'payment_on_delivery'='true'::jsonb and r->'collect_on_delivery'='true'::jsonb
     and r->'provider_platform_payment_on_delivery'='false'::jsonb
    then
     changeto:=null;
     if r ? 'change_for' then
      if r->>'payment'<>'CASH' or jsonb_typeof(r->'change_for') is distinct from 'number'
       or coalesce(r->>'change_for','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
       or (r->>'change_for')::numeric<amount
      then
       return pg_catalog.jsonb_build_object('state','unknown','method','Não informada','amount',null,
        'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
      end if;
      changeto:=(r->>'change_for')::numeric;
     end if;
     already:=coalesce(r#>'{courier_collection,received}'='true'::jsonb,false)
      and coalesce(r#>>'{courier_collection,courier_id}','') ~ '^[a-f0-9-]{36}$'
      and nullif(r#>>'{courier_collection,received_at}','') is not null
      and r#>'{courier_collection,amount}'=to_jsonb(amount)
      and r#>>'{courier_collection,confirmation}'='declared_by_courier';
     return pg_catalog.jsonb_build_object('state',case when already then 'paid' else 'collect' end,'method',m,
      'amount',amount,'change_for',changeto,'change_due',case when changeto is not null then changeto-amount end,
      'received_by_courier',already,'received_at',case when already then r#>>'{courier_collection,received_at}' end);
    end if;
   end if;
  end if;
  -- Retain the original fail-closed unknown return below.
$replacement$;
BEGIN
 SELECT pg_get_functiondef('pitacco_private.courier_payment_details(jsonb,numeric)'::regprocedure) INTO STRICT d;
 IF strpos(d,'99FOOD_UNRECONCILED_PAYMENT_GUARD_V1')=0 OR
 (length(d)-length(replace(d,old,'')))/length(old)<>1 OR
 strpos(d,'Only the independently verified operational payment')>0
 THEN RAISE EXCEPTION 'OP_PAYMENT_GUARD_CONTRACT_CHANGED';END IF;
 EXECUTE replace(d,old,replacement);
END $patch$;

DO $test$
DECLARE
 r jsonb:='{"source":"99food","environment":"production","logistics":"loja","provider_finance_state":"unreconciled","provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","is_test":false,"test":false,"provider_sandbox":false}'::jsonb;
 cash jsonb; online jsonb; native jsonb; received jsonb; v jsonb;
 courier constant uuid:='a1234567-1234-1234-1234-123456789abc';
BEGIN
 cash:=r||'{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"CASH","payment_online":false,"payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"provider_platform_payment_on_delivery":false,"provider_pay_channel":153,"amount_to_collect":30.04,"change_for":50}'::jsonb;
 online:=r||'{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"PIX","payment_online":true,"payment_status":"paid","payment_on_delivery":false,"collect_on_delivery":false,"provider_platform_payment_on_delivery":false,"provider_pay_channel":212,"amount_to_collect":0}'::jsonb;
 native:=(cash-'change_for')||'{"logistics":"marketplace","amount_to_collect":0,"payment_on_delivery":false,"collect_on_delivery":false,"provider_platform_payment_on_delivery":true,"provider_platform_store_collection":30.04}'::jsonb;
 received:=cash||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',courier,'received_at',clock_timestamp(),'amount',30.04,'confirmation','declared_by_courier'));
 v:=pitacco_private.courier_payment_details(cash,NULL);
 IF v->>'state' IS DISTINCT FROM 'collect' OR (v->>'amount')::numeric IS DISTINCT FROM 30.04 OR (v->>'change_due')::numeric IS DISTINCT FROM 19.96
 OR pitacco_private.food99_prod_payment_ready(cash,NULL,courier) THEN RAISE EXCEPTION 'OP_PAYMENT_CASH';END IF;
 IF NOT pitacco_private.food99_prod_payment_ready(received,NULL,courier)
 OR pitacco_private.food99_prod_payment_ready(received,NULL,gen_random_uuid())
 OR NOT pitacco_private.food99_prod_payment_ready(online,NULL,courier)
 THEN RAISE EXCEPTION 'OP_PAYMENT_PIN_GATE';END IF;
 IF pitacco_private.courier_payment_details(native,NULL)->>'state' IS DISTINCT FROM 'no_collect'
 OR pitacco_private.courier_payment_details(native,NULL)->'amount' IS DISTINCT FROM 'null'::jsonb
 THEN RAISE EXCEPTION 'OP_PAYMENT_NATIVE';END IF;
 FOR v IN SELECT pitacco_private.courier_payment_details(x,999) FROM unnest(ARRAY[
  r, cash||'{"provider_operational_payment_verified":false}'::jsonb,
  cash||'{"provider_payment_review":true}'::jsonb,
  cash||'{"amount_to_collect":null}'::jsonb,
  cash||'{"change_for":10}'::jsonb,
  online||'{"amount_to_collect":10}'::jsonb,
  cash||'{"provider_app_shop_id":"other"}'::jsonb]) x
 LOOP
  IF v->>'state' IS DISTINCT FROM 'unknown' OR v->'amount' IS DISTINCT FROM 'null'::jsonb
  THEN RAISE EXCEPTION 'OP_PAYMENT_UNKNOWN_NOT_BLOCKED';END IF;
 END LOOP;
 IF pitacco_private.commission_product_base_by_source('99food',cash) IS NOT NULL
 OR pitacco_private.commission_product_base_by_source('99food',online) IS NOT NULL
 THEN RAISE EXCEPTION 'OP_PAYMENT_EARLY_COMMISSION';END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.op_payment_baseline b JOIN public.orders o ON o.id=b.id
 WHERE pitacco_private.courier_payment_details(o.receipt,o.gross) IS DISTINCT FROM b.payment)
 THEN RAISE EXCEPTION 'OP_PAYMENT_LEGACY_REGRESSION';END IF;
END $test$;
SELECT 'OPERATIONAL_PAYMENT_ROLLBACK_TEST '||jsonb_build_object(
 'own_cash',true,'online_no_collection',true,'native_no_own_collection',true,
 'pin_payment_guard_preserved',true,'early_commission_blocked',true,
 'existing_payments_unchanged',(SELECT count(*) FROM pg_temp.op_payment_baseline))::text;
DO $assert$
DECLARE name text; target regprocedure;
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE operational_admission_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_operational_finance)
 THEN RAISE EXCEPTION 'PILOT_UNEXPECTEDLY_ACTIVE';END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.preserved_native_orders b
 WHERE pitacco_private.food99_native_financial_basis(b.receipt) IS DISTINCT FROM b.old_basis
 OR pitacco_private.food99_native_completion_eligible(b.id,b.store_id,b.request_id,b.receipt) IS DISTINCT FROM (b.old_basis IS NOT NULL))
 THEN RAISE EXCEPTION 'NATIVE_LEGACY_REGRESSION';END IF;
 FOREACH name IN ARRAY ARRAY[
 'pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)',
 'pitacco_private.food99_verify_operational_payment(jsonb)',
 'pitacco_private.food99_finalize_completed_finance(jsonb)',
 'pitacco_private.food99_claim_finance_reconciliation()',
 'pitacco_private.food99_claim_operational_payment()',
 'pitacco_private.food99_native_completion_eligible(uuid,uuid,uuid,jsonb)']
 LOOP
  target:=to_regprocedure(name);
  IF target IS NULL OR has_function_privilege('anon',target,'EXECUTE') OR has_function_privilege('authenticated',target,'EXECUTE')
  OR has_function_privilege('service_role',target,'EXECUTE')
  THEN RAISE EXCEPTION 'CANDIDATE_PRIVATE_RPC_CONTRACT';END IF;
 END LOOP;
 IF to_regprocedure('pitacco_private.food99_promote_operational_finance(jsonb)') IS NOT NULL
 THEN RAISE EXCEPTION 'EARLY_ACCOUNTING_RPC_REMAINS';END IF;
END $assert$;
SELECT 'DIRECT_DDL_ROLLBACK_TEST '||jsonb_build_object(
 'legacy_native_orders_unchanged',(SELECT count(*) FROM pg_temp.preserved_native_orders),
 'operational_enabled',false,'private_rpcs',true,
 'native_completion_and_cancel_patched',true,'old_early_finance_rpc_absent',true)::text;
ROLLBACK;
SELECT 'UNIFIED_DISABLED_SCHEMA_REHEARSAL_OK';
