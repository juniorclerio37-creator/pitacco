-- Staged production admission for one explicit pilot store.
-- No pilot row is inserted and no client gains permission. Deploy separately
-- only after provider action workers, fallback, privacy and live checks.
begin;
create table if not exists pitacco_private.food99_production_pilot(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp(),
 check(store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)
);
create table if not exists pitacco_private.food99_production_admissions(
 store_id uuid not null references public.stores(id),
 provider_order_id text not null check(provider_order_id~'^[1-9][0-9]{0,18}$'),
 request_id uuid not null unique,
 order_id uuid not null unique references public.orders(id),
 event_digest text not null unique check(event_digest~'^[a-f0-9]{64}$'),
 created_at timestamptz not null default clock_timestamp(),
 primary key(store_id,provider_order_id)
);
alter table pitacco_private.food99_production_pilot enable row level security;
alter table pitacco_private.food99_production_admissions enable row level security;
revoke all on pitacco_private.food99_production_pilot,pitacco_private.food99_production_admissions from public,anon,authenticated,service_role;

-- Recompute the agreed basis in SQL; never trust a client-supplied gross.
-- New native orders only. Other channels and legacy receipts are unchanged.
create or replace function pitacco_private.food99_native_financial_basis(p_receipt jsonb)
returns bigint language plpgsql immutable set search_path='' as $native$
declare subtotal numeric; discounts numeric; freight_discount numeric; freight numeric; basis numeric;
begin
 if p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->>'logistics' is distinct from 'marketplace'
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_merchant_rule_basis_kind' is distinct from 'products_minus_item_and_delivery_discounts_minus_store_freight'
 or pitacco_private.commission_product_base(p_receipt) is null
 or coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})? Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace')
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled) then
   raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
  basis:=pitacco_private.food99_native_financial_basis(p_receipt);
  if basis is null or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from basis then
   raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
  total:=basis::numeric/100;
  if not coalesce((p_receipt->>'payment' in ('PIX','ONLINE')
   and p_receipt->>'payment_status'='paid' and p_receipt->'payment_online'='true'::jsonb
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and p_receipt->'amount_to_collect'='0'::jsonb
   and p_receipt->'provider_customer_total_unknown'=to_jsonb(p_receipt->>'provider_customer_total' is null)
   and p_receipt->'total' is not distinct from p_receipt->'provider_customer_total'
   and (p_receipt->>'provider_customer_total' is null or p_receipt->>'provider_customer_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})? '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 or coalesce(p_receipt->>'provider_store_charged_delivery','') !~ '^[0-9]{1,10}([.][0-9]{1,2})? Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 or coalesce(p_receipt->>'provider_merchant_rule_basis','') !~ '^[0-9]{1,10}([.][0-9]{1,2})? Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 then return null;end if;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 discounts:=(p_receipt->>'discount')::numeric;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 freight:=(p_receipt->>'provider_store_charged_delivery')::numeric;
 basis:=greatest(0,subtotal-discounts-freight_discount-freight);
 if (p_receipt->>'provider_merchant_rule_basis')::numeric<>basis then return null;end if;
 return round(basis*100)::bigint;
end $native$;
revoke all on function pitacco_private.food99_native_financial_basis(jsonb) from public,anon,authenticated,service_role;

-- Only the exact new 99Food marketplace receipt format gets the new basis.
-- Preserve the installed iFood and ordinary source logic verbatim.
do $source_patch$
declare d text; anchor constant text:=' if p_source is distinct from ''ifood'' then return pitacco_private.commission_product_base(p_receipt);end if;';
begin
 select pg_get_functiondef('pitacco_private.commission_product_base_by_source(text,jsonb)'::regprocedure) into d;
 if strpos(d,'pitacco_private.food99_native_financial_basis(p_receipt)')=0 then
  if strpos(d,anchor)=0 then raise exception '99FOOD_COMMISSION_SOURCE_CHANGED';end if;
  execute replace(d,anchor,
   ' if p_source=''99food'' and p_receipt->>''environment''=''production'' and p_receipt->>''logistics''=''marketplace'' and p_receipt?''provider_merchant_rule_basis_kind'' then return pitacco_private.food99_native_financial_basis(p_receipt);end if;'||E'\n'||anchor);
 end if;
end $source_patch$;

-- Private, trusted-worker-only function. Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;
)
   and not (p_receipt?'provider_dispatch')),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 else
 if p_receipt->'discount' is distinct from '0'::jsonb or nullif(btrim(p_receipt->>'address'),'') is null then
  raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 or coalesce(p_receipt->>'provider_store_charged_delivery','') !~ '^[0-9]{1,10}([.][0-9]{1,2})? Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 or coalesce(p_receipt->>'provider_merchant_rule_basis','') !~ '^[0-9]{1,10}([.][0-9]{1,2})? Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;

 then return null;end if;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 discounts:=(p_receipt->>'discount')::numeric;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 freight:=(p_receipt->>'provider_store_charged_delivery')::numeric;
 basis:=greatest(0,subtotal-discounts-freight_discount-freight);
 if (p_receipt->>'provider_merchant_rule_basis')::numeric<>basis then return null;end if;
 return round(basis*100)::bigint;
end $native$;
revoke all on function pitacco_private.food99_native_financial_basis(jsonb) from public,anon,authenticated,service_role;

-- Only the exact new 99Food marketplace receipt format gets the new basis.
-- Preserve the installed iFood and ordinary source logic verbatim.
do $source_patch$
declare d text; anchor constant text:=' if p_source is distinct from ''ifood'' then return pitacco_private.commission_product_base(p_receipt);end if;';
begin
 select pg_get_functiondef('pitacco_private.commission_product_base_by_source(text,jsonb)'::regprocedure) into d;
 if strpos(d,'pitacco_private.food99_native_financial_basis(p_receipt)')=0 then
  if strpos(d,anchor)=0 then raise exception '99FOOD_COMMISSION_SOURCE_CHANGED';end if;
  execute replace(d,anchor,
   ' if p_source=''99food'' and p_receipt->>''environment''=''production'' and p_receipt->>''logistics''=''marketplace'' and p_receipt?''provider_merchant_rule_basis_kind'' then return pitacco_private.food99_native_financial_basis(p_receipt);end if;'||E'\n'||anchor);
 end if;
end $source_patch$;

-- Private, trusted-worker-only function. Caller must authenticate the durable
-- inbox and re-read official order detail immediately before this transaction.
-- New orders only; accepted/external/cancelled orders require reconciliation.
create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-250
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
 or p_receipt->>'logistics' is distinct from 'loja'
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 or nullif(btrim(p_receipt->>'address'),'') is null
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);
 if subtotal<=0 or total<>subtotal+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from (subtotal*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
-- Native 99Food logistics must never enter the own-fleet or purchased-job flow.
-- Only the exact production scope; existing sandbox and other channels unchanged.
create or replace function pitacco_private.food99_production_logistics_guard()
returns trigger language plpgsql security definer set search_path='' as $guard$
declare r jsonb;
begin
 select o.receipt into r from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food'
 and o.receipt->>'environment'='production';
 if not found then return new;end if;
 if r->>'logistics'='marketplace' then
  if new.source is distinct from '99food'
   or new.logistics_provider is distinct from 'marketplace'
   or new.courier_id is not null or new.batch_id is not null then
   raise exception '99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' using errcode='23514';
  end if;
 elsif r->>'logistics' is distinct from 'loja' then
  raise exception '99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' using errcode='23514';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_production_logistics_guard() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_logistics_guard on public.deliveries;
create trigger food99_production_logistics_guard before insert or update of order_id,store_id,source,logistics_provider,courier_id,batch_id on public.deliveries
for each row execute function pitacco_private.food99_production_logistics_guard();

commit;
