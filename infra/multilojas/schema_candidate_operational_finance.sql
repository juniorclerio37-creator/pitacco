-- Rehearsal only. Scope-specific ledger prevents legacy workers from
-- claiming new accounts' orders. Never install this file directly in production.
-- Operational admission is standard for every verified and released account.
-- The existing authorization, scope, rollout, admission and commercial gates
-- still block pending/revoked/unreleased connections. This is NOT activation
-- of the host, and finance workers must be validated before rollout.
-- Explicit false remains available as an emergency operator kill switch.
alter table pitacco_private.marketplace_99food_runtime_v2 add column operational_admission_enabled boolean not null default true;
create table pitacco_private.marketplace_99food_operational_finance_v2 (
 order_id uuid primary key references public.orders(id) deferrable initially deferred,
 connection_id uuid not null references pitacco_private.marketplace_connections_v2(id),
 store_id uuid not null references public.stores(id),
 provider_order_id text not null check(provider_order_id~'^[1-9][0-9]{0,18}$'),
 request_id uuid not null unique,
 event_digest text not null check(event_digest~'^[a-f0-9]{64}$'),
 state text not null default 'unreconciled' check(state in ('unreconciled','verified')),
 created_at timestamptz not null default clock_timestamp(),
 operational_payment_patch jsonb, operational_payment_verified_at timestamptz,
 payment_attempts bigint not null default 0, next_payment_at timestamptz not null default clock_timestamp(),
 reconciled_at timestamptz, reconciliation_patch jsonb,
 reconcile_attempts bigint not null default 0, next_reconcile_at timestamptz not null default clock_timestamp(),
 unique(connection_id,provider_order_id),
 check((operational_payment_patch is null)=(operational_payment_verified_at is null)),
 check((state='verified')=(reconciled_at is not null and reconciliation_patch is not null))
);
alter table pitacco_private.marketplace_99food_operational_finance_v2 enable row level security;
revoke all on pitacco_private.marketplace_99food_operational_finance_v2 from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_operational_guard_v2()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f pitacco_private.marketplace_99food_operational_finance_v2%rowtype; k text;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where order_id=new.id;
 if found then
  if f.store_id is distinct from new.store_id or f.request_id is distinct from new.request_id
   or new.source is distinct from '99food' or new.receipt->>'source' is distinct from '99food'
   or new.receipt->>'environment' is distinct from 'production'
   or new.receipt->>'external_order_id' is distinct from f.provider_order_id
   or new.receipt->>'marketplace_connection_id' is distinct from f.connection_id::text
   or not exists(select 1 from pitacco_private.marketplace_connections_v2 c
     join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
     where c.id=f.connection_id and c.store_id=f.store_id and c.provider='99food' and c.environment='production'
     and c.external_shop_id=new.receipt->>'provider_shop_id'
     and s.app_id=new.receipt->>'provider_app_id' and s.app_shop_id=new.receipt->>'provider_app_shop_id')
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
 elsif (new.receipt?'marketplace_connection_id' or (tg_op='UPDATE' and old.receipt?'marketplace_connection_id'))
 and (new.gross is null or new.fees is null or new.receipt->>'provider_finance_state'='unreconciled'
  or new.receipt->'provider_operational_payment_verified'='true'::jsonb)
  then raise exception '99FOOD_UNAUTHORIZED_UNKNOWN_MONEY' using errcode='23514';
 end if;
 return new;
end $function$
;
revoke all on function pitacco_private.marketplace_99food_operational_guard_v2() from public,anon,authenticated,service_role;
create trigger zz_marketplace_99food_operational_guard_v2 before insert or update on public.orders for each row execute function pitacco_private.marketplace_99food_operational_guard_v2();
create function pitacco_private.marketplace_99food_admit_operational_v2(p_connection uuid,p_store uuid, p_request uuid, p_event_digest text, p_event_time bigint, p_receipt jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare oid text; prev pitacco_private.food99_production_admissions%rowtype;
 cutoff timestamptz; recovered boolean; new_order uuid; existing public.orders%rowtype;
 scope_app text; scope_app_shop text; scope_shop text; native_enabled boolean;
begin
 select rt.cutover_at,s.app_id,s.app_shop_id,c.external_shop_id,rt.native_enabled and rt.partner_enabled
 into cutoff,scope_app,scope_app_shop,scope_shop,native_enabled
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
 and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled and rt.operational_admission_enabled
 for update of c for share of s,rt,ro;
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
 or p_receipt->>'provider_app_id' is distinct from scope_app
 or p_receipt->>'provider_shop_id' is distinct from scope_shop
 or p_receipt->>'provider_app_shop_id' is distinct from scope_app_shop
 or p_receipt?'marketplace_connection_id' or p_receipt?'marketplace_identity'
 or p_receipt ?| array['subtotal','discount','total','provider_merchant_rule_basis','delivery_fee_customer','courier_collection','provider_operational_payment_verified']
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
 if p_receipt->>'logistics'='marketplace' and native_enabled is not true
 then raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_OPERATIONAL_ID';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request or not exists(
 select 1 from pitacco_private.marketplace_99food_operational_finance_v2 f where f.order_id=prev.order_id and f.connection_id=p_connection and f.store_id=p_store
 ) then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
 (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_CONFLICT';end if;
 new_order:=gen_random_uuid();
 insert into pitacco_private.marketplace_99food_operational_finance_v2(order_id,connection_id,store_id,provider_order_id,request_id,event_digest)
 values(new_order,p_connection,p_store,oid,p_request,p_event_digest);
 p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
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
 if not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,scope_shop,oid,p_request,p_event_digest) then raise exception '99FOOD_OPERATIONAL_IDENTITY';end if;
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
end $function$
;
revoke all on function pitacco_private.marketplace_99food_admit_operational_v2(uuid,uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_verify_operational_payment_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=p_store;
 f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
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
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'OP_PAYMENT_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)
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
 update pitacco_private.marketplace_99food_operational_finance_v2
 set operational_payment_patch=patch,operational_payment_verified_at=clock_timestamp() where order_id=o.id;
 update public.orders set receipt=r where id=o.id returning * into saved;
 if saved.receipt is distinct from r or saved.gross is not null or saved.fees is not null
 or saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 then raise exception 'OP_PAYMENT_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_operational_payment_verified',jsonb_build_object('accounting_authorized',false));
 return jsonb_build_object('status','verified');
end $function$
;
revoke all on function pitacco_private.marketplace_99food_verify_operational_payment_v2(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_finalize_completed_finance_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=p_store;
 f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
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
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'FINAL_FINANCE_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'completed'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)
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
 update pitacco_private.marketplace_99food_operational_finance_v2 set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 update public.orders set gross=round(g::numeric/100,2),fees=0,receipt=r where id=o.id returning * into saved;
 if saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 or saved.receipt is distinct from r or saved.gross is distinct from round(g::numeric/100,2) or saved.fees is distinct from 0::numeric
 then raise exception 'FINAL_FINANCE_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_completed_financial_reconciled',jsonb_build_object('base_cents',base,'settlement_verified',false));
 return jsonb_build_object('status','verified');
end $function$
;
revoke all on function pitacco_private.marketplace_99food_finalize_completed_finance_v2(uuid,uuid,jsonb) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_native_completion_eligible_v2(p_order uuid,p_store uuid,p_request uuid,p_receipt jsonb)
returns boolean language sql stable security invoker set search_path='' as $native_finance$
 select coalesce((p_receipt->>'provider_finance_state' is distinct from 'unreconciled' and pitacco_private.food99_native_financial_basis(p_receipt) is not null)
 or (p_receipt->>'provider_finance_state'='unreconciled' and p_receipt->>'logistics'='marketplace'
 and p_receipt->'provider_operational_verified'='true'::jsonb and exists(select 1 from pitacco_private.marketplace_99food_operational_finance_v2 f
 join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=f.order_id and a.store_id=f.store_id and a.request_id=f.request_id and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
 where f.order_id=p_order and f.store_id=p_store and f.request_id=p_request and f.provider_order_id=p_receipt->>'external_order_id'
 and f.connection_id::text=p_receipt->>'marketplace_connection_id' and f.state='unreconciled'
 and o.gross is null and o.fees is null and o.receipt is not distinct from p_receipt
 and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id))),false)
$native_finance$;
revoke all on function pitacco_private.marketplace_99food_native_completion_eligible_v2(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create or replace function pitacco_private.marketplace_99food_complete_native_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s uuid:=p_store;
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and pitacco_private.marketplace_99food_native_completion_eligible_v2(p.id,p.store_id,p.request_id,p.receipt) for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;
create or replace function pitacco_private.marketplace_99food_reconcile_native_accept_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $native_accept$
declare o public.orders%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=p_connection and p.created_at>=rt.cutover_at
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='marketplace' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,p_store)
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and pitacco_private.marketplace_99food_native_completion_eligible_v2(p.id,p.store_id,p.request_id,p.receipt) for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status is distinct from 'pending' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '100'::jsonb
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and (j.state in ('reserved','acknowledged','uncertain') or j.action<>'confirm'))
 then return 'review';end if;
 update public.orders set status='accepted',
 preparation_status=case when p_status=200 then 'preparing' else 'ready' end,
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',p_status,
 'provider_accept_confirmed_at',clock_timestamp(),
 'provider_external_accept_reconciled',true,
 'provider_recovered_accepted',p_status=200 and o.created_at>=clock_timestamp()-interval '5 minutes')
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action='confirm' and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_production_external_accept_reconciled',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance';
end $native_accept$;
create or replace function pitacco_private.marketplace_99food_record_partner_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s uuid:=p_store;
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status in (200,400,500) then
  perform pitacco_private.marketplace_99food_reconcile_native_accept_v2(p_connection,s,p_external,p_request,p_status,p_observed);
 end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and pitacco_private.marketplace_99food_native_completion_eligible_v2(id,store_id,request_id,receipt)) then
  if pitacco_private.marketplace_99food_complete_native_v2(p_connection,s,p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;

-- Keep the deployed payment semantics; secondary accounts require the exact persisted evidence.
CREATE OR REPLACE FUNCTION pitacco_private.courier_payment_details(p_receipt jsonb, p_total numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
 r jsonb:=coalesce(p_receipt,'{}'::jsonb);
 m text;
 s text;
 timing text;
 amount numeric:=coalesce(p_total,0);
 changeto numeric:=null;
 already boolean;
 providerpaid boolean;
 collect boolean;
 amttext text;
 changetext text;
begin
 -- 99FOOD_UNRECONCILED_PAYMENT_GUARD_V1
 
 if r->>'source'='99food' and r->>'environment'='production' and r->>'provider_finance_state'='unreconciled' then
  -- Only the independently verified operational payment may be used.
  -- Do not use total, commission, payment aliases or estimated amounts.
  if r->'provider_operational_payment_verified'='true'::jsonb
   and r->'provider_payment_review'='false'::jsonb
   and r->>'logistics' in ('loja','marketplace')
   and r->'is_test'='false'::jsonb and r->'test'='false'::jsonb and r->'provider_sandbox'='false'::jsonb
   and (
    (not (r?'marketplace_connection_id')
     and r->>'provider_app_id'='5764607618813790295'
     and r->>'provider_shop_id'='5764608224175853542'
     and r->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9')
    or exists(select 1
     from pitacco_private.marketplace_99food_operational_finance_v2 f
     join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
     join pitacco_private.food99_production_admissions a on a.order_id=f.order_id and a.store_id=f.store_id
      and a.request_id=f.request_id and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
     where f.connection_id::text=r->>'marketplace_connection_id'
      and f.provider_order_id=r->>'external_order_id'
      and f.state='unreconciled' and f.operational_payment_patch is not null
      and o.receipt is not distinct from r and o.gross is null and o.fees is null
      and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)))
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

  return pg_catalog.jsonb_build_object('state','unknown','method','Não informada','amount',null,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
 end if;

 -- Isolamento: o entregador não recebe a modalidade fiado, limite nem saldo.
 if lower(coalesce(r->>'payment',''))='fiado' or
   lower(coalesce(r->>'payment_method',''))='fiado' then
  return pg_catalog.jsonb_build_object(
   'state','no_collect','method','Sem cobrança na entrega',
   'amount',null,'change_for',null,'change_due',null,
   'received_by_courier',false,'received_at',null);
 end if;
 m:=lower(pg_catalog.btrim(coalesce(nullif(r->>'payment_method',''),nullif(r->'payment'->>'method',''),
   case when jsonb_typeof(r->'payment')='string' then r->>'payment' else null end,
   nullif(r->>'payment_type',''),'')));
 s:=lower(pg_catalog.btrim(coalesce(nullif(r->>'payment_status',''),r->'payment'->>'status','')));
 timing:=lower(coalesce(r->>'payment_timing','')||' '||coalesce(r->>'payment_when','')||' '||
   coalesce(r->>'payment_location','')||' '||coalesce(r->>'payment_channel',''));
 already:=coalesce(r->'courier_collection'->>'received','false')='true';
 providerpaid:=coalesce(r->>'payment_confirmed','false')='true' or coalesce(r->>'paid','false')='true'
    or coalesce(r->>'is_paid','false')='true'
    or s in ('paid','approved','captured','confirmed','settled','pago','aprovado');
 collect:=not (already or providerpaid) and (
    coalesce(r->>'payment_on_delivery','false')='true'
    or coalesce(r->>'collect_on_delivery','false')='true'
    or timing ~ '(entrega|delivery|on.arrival|na_entrega|offline)'
    or m ~ '(^|[^a-z])(dinheiro|cash|cod|na entrega)([^a-z]|$)'
    or m in ('cartao_entrega','cartao_na_entrega','card_on_delivery','cartao_credito','cartao_debito','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket')
 );
 if coalesce(r->>'payment_on_delivery','')='false' and coalesce(r->>'collect_on_delivery','')='false'
   then collect:=false;
 end if;
 amttext:=coalesce(nullif(r->>'amount_to_collect',''),nullif(r->>'amount_due',''));
 if amttext is not null and amttext ~ '^[0-9]+(\.[0-9]{1,2})?$'
    then amount:=amttext::numeric; end if;
 -- Campos novos são estruturados; para pedidos anteriores, ler a
 -- observação explícita apenas em pagamento por dinheiro.
 changeto:=pitacco_private.cash_change_for(r,amount);
 return pg_catalog.jsonb_build_object(
  'state',case when already or providerpaid then 'paid'
    when collect and amount>0 then 'collect' else 'unknown' end,
  'method',case
    when m in ('cartao_entrega','cartao_na_entrega','card_on_delivery') then 'Cartão na entrega'
    when m in ('dinheiro','cash','cod') then 'Dinheiro'
    when m in ('pix','pix_manual') then 'Pix'
    when m in ('cartao','card') then 'Cartão'
    when m in ('credit_card','cartao_credito','credit') or m like '%credit%' then 'Cartão de crédito'
    when m in ('debit_card','cartao_debito','debit') or m like '%debit%' then 'Cartão de débito'
    when m='pix_maquininha' then 'Pix na maquininha' when m='voucher_alelo' then 'Vale-refeição — Alelo' when m='voucher_pluxee' then 'Vale-refeição — Pluxee' when m='voucher_vr' then 'Vale-refeição — VR' when m='voucher_ticket' then 'Vale-refeição — Ticket' when m='online' then 'Online'
    when m='' then 'Não informada' else left(m,70) end,
  'amount',amount,'change_for',changeto,
  'change_due',case when changeto is not null then greatest(changeto-amount,0) else null end,
  'received_by_courier',already,
  'received_at',r->'courier_collection'->>'received_at'
 );
end $function$
;

-- Account-bound claim lanes. Independent leases and bounded backoff prevent
-- one account or an unavailable provider detail from monopolizing processing.
-- Only already-admitted orders with exact immutable identity are eligible.
create function pitacco_private.marketplace_99food_claim_finance_v2(p_connection uuid,p_store uuid,p_lane text)
returns jsonb language plpgsql security invoker set search_path='' as $claim_finance$
declare f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
begin
 if p_lane not in ('payment','reconciliation') then raise exception 'FINANCE_LANE';end if;
 if not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store) then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.marketplace_99food_operational_finance_v2 q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id and o.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.request_id=q.request_id and a.provider_order_id=q.provider_order_id and a.event_digest=q.event_digest
 where q.connection_id=p_connection and q.store_id=p_store and q.state='unreconciled'
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text
 and o.gross is null and o.fees is null and o.receipt->>'provider_finance_state'='unreconciled'
 and (
 (p_lane='payment' and q.operational_payment_patch is null and q.next_payment_at<=clock_timestamp()
  and o.receipt->>'logistics' in ('loja','marketplace')
  and ((o.status in ('pending','accepted') and o.preparation_status<>'completed'
   and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
   or (o.status='accepted' and o.preparation_status='completed' and o.receipt->>'logistics'='marketplace' and o.receipt->'provider_status'='600'::jsonb)))
 or (p_lane='reconciliation' and q.operational_payment_patch is not null and q.next_reconcile_at<=clock_timestamp()
  and o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
  and o.receipt->'provider_operational_payment_verified'='true'::jsonb))
 order by case when p_lane='payment' then q.next_payment_at else q.next_reconcile_at end,q.created_at,q.order_id
 limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 if p_lane='payment' then
  update pitacco_private.marketplace_99food_operational_finance_v2 set payment_attempts=payment_attempts+1,
   next_payment_at=clock_timestamp()+make_interval(secs=>15*power(2,least(payment_attempts,4))::integer) where order_id=f.order_id;
 else
  update pitacco_private.marketplace_99food_operational_finance_v2 set reconcile_attempts=reconcile_attempts+1,
   next_reconcile_at=clock_timestamp()+make_interval(secs=>60*power(2,least(reconcile_attempts,3))::integer) where order_id=f.order_id;
 end if;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'connection_id',f.connection_id,'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,'event_digest',f.event_digest));
end $claim_finance$;
revoke all on function pitacco_private.marketplace_99food_claim_finance_v2(uuid,uuid,text) from public,anon,authenticated,service_role;
