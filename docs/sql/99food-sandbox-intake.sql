-- Staged intake only. Apply on the VPS after verifying the private inbox
-- schema and the receiver/renewal coordination. No pilot enabled by default.
begin;
create table if not exists pitacco_private.food99_intake_pilots(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 baseline_id bigint not null check(baseline_id>=0),
 cutover_at timestamptz not null default clock_timestamp()
);
create table if not exists pitacco_private.food99_intake_results(
 store_id uuid not null references public.stores(id),
 inbox_id bigint not null,
 disposition text not null check(disposition in ('admitted','duplicate','terminal','expired','review','cancelled')),
 order_id uuid references public.orders(id),
 processed_at timestamptz not null default clock_timestamp(),
 primary key(store_id,inbox_id)
);
alter table pitacco_private.food99_intake_pilots enable row level security;
alter table pitacco_private.food99_intake_results enable row level security;
revoke all on pitacco_private.food99_intake_pilots,pitacco_private.food99_intake_results from public,anon,authenticated,service_role;
-- The worker authenticates/decrypts the event, reads official detail twice,
-- and supplies the verified V8 receipt. This function is private.
create or replace function pitacco_private.food99_admit_event(
 p_store uuid,p_app text,p_shop text,p_app_shop text,p_revision integer,
 p_inbox bigint,p_digest text,p_request uuid,p_receipt jsonb,p_base bigint
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare v uuid; existing public.orders%rowtype; gross_value numeric; payment jsonb; ts bigint;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3 then
  raise exception '99FOOD_INTAKE_SCOPE';
 end if;
 perform 1 from pitacco_private.food99_intake_pilots where store_id=p_store and enabled and p_inbox>baseline_id for share;
 if not found then raise exception '99FOOD_INTAKE_DISABLED';end if;
 perform 1 from pitacco_99food_sandbox.account a where a.store_id=p_store and a.app_id=p_app
 and a.shop_id=p_shop and a.app_shop_id=p_app_shop and a.revision=p_revision and a.enabled for update;
 if not found or not exists(select 1 from pitacco_99food_sandbox.enrollment where store_id=p_store)
 then raise exception '99FOOD_ACCOUNT_DISABLED';end if;
 select event_timestamp into ts from pitacco_99food_sandbox.inbox where id=p_inbox and store_id=p_store
 and app_id=p_app and app_shop_id=p_app_shop and revision=p_revision and event_type='orderNew'
 and disposition='quarantined' and digest=p_digest for share;
 if not found or ts is null or ts>extract(epoch from clock_timestamp())+30 or ts<extract(epoch from clock_timestamp())-250
 then raise exception '99FOOD_EVENT_INVALID';end if;
 if p_request is null or p_receipt->'is_test' is distinct from 'true'::jsonb or p_receipt->'test' is distinct from 'true'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'true'::jsonb or p_receipt->>'environment' is distinct from 'sandbox'
 or p_receipt->>'source' is distinct from '99food' or p_receipt->>'provider_admission_origin' is distinct from 'authenticated_webhook'
 or p_receipt->'provider_status' is distinct from '100'::jsonb or p_receipt->>'logistics' is distinct from 'loja'
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[0-9]{1,12}$'
 or p_receipt->>'payment' is distinct from 'CASH' or p_receipt->>'payment_status' is distinct from 'pending'
 or p_receipt->'collect_on_delivery' is distinct from 'true'::jsonb or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'discount' is distinct from '0'::jsonb or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 then raise exception '99FOOD_RECEIPT_INVALID';end if;
 gross_value:=(p_receipt->>'total')::numeric;
 payment:=pitacco_private.courier_payment_details(p_receipt,gross_value);
 if gross_value is null or gross_value<=0 or p_base is null or p_base<=0
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from p_base
 or payment->>'state' is distinct from 'collect'
 or (payment->>'amount')::numeric is distinct from gross_value
 or (p_receipt->>'amount_to_collect')::numeric is distinct from gross_value
 then raise exception '99FOOD_FINANCIAL_MISMATCH';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_COMMERCIAL_GATE';end if;
 if exists(select 1 from pitacco_private.merchant_push_devices where store_id=p_store and expires_at>now())
 or exists(select 1 from pitacco_private.device_print_routes where store_id=p_store and enabled)
 or exists(select 1 from public.print_devices where store_id=p_store)
 then raise exception '99FOOD_DEVICE_ISOLATION';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-sandbox:'||p_app||':'||p_shop||':'||(p_receipt->>'external_order_id'),0));
 if exists(select 1 from pitacco_private.food99_intake_results where store_id=p_store and inbox_id=p_inbox) then
  return jsonb_build_object('status','duplicate');
 end if;
 select * into existing from public.orders where store_id=p_store
 and (request_id=p_request or (source='99food' and receipt->>'external_order_id'=p_receipt->>'external_order_id')) limit 1;
 if found then
  if existing.request_id is distinct from p_request or existing.source is distinct from '99food'
  or existing.receipt->>'external_order_id' is distinct from p_receipt->>'external_order_id'
  or existing.receipt->'provider_sandbox' is distinct from 'true'::jsonb then
   return jsonb_build_object('status','review');
  end if;
  insert into pitacco_private.food99_intake_results(store_id,inbox_id,disposition,order_id) values(p_store,p_inbox,'duplicate',existing.id);
  return jsonb_build_object('status','duplicate');
 end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',gross_value,p_request,p_receipt) returning id into v;
 if not exists(select 1 from public.orders where id=v and store_id=p_store and source='99food' and status='pending'
 and gross=gross_value and request_id=p_request and receipt->>'external_order_id'=p_receipt->>'external_order_id')
 or exists(select 1 from public.deliveries where order_id=v)
 or exists(select 1 from public.print_jobs where order_id=v)
 or exists(select 1 from pitacco_private.merchant_push_outbox where order_id=v)
 then raise exception '99FOOD_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_intake_results(store_id,inbox_id,disposition,order_id) values(p_store,p_inbox,'admitted',v);
 return jsonb_build_object('status','admitted');
end $admit$;
revoke all on function pitacco_private.food99_admit_event(uuid,text,text,text,integer,bigint,text,uuid,jsonb,bigint) from public,anon,authenticated,service_role;

-- Persist the result of an authenticated event that did not insert an order.
-- No mutation to the original signed inbox and no automatic reattempt after
-- review; a trusted operator reconciles uncertain outcomes separately.
create or replace function pitacco_private.food99_record_intake_result(
 p_store uuid,p_inbox bigint,p_digest text,p_disposition text
) returns boolean language plpgsql security invoker set search_path='' as $record$
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_disposition is null or p_disposition not in ('duplicate','terminal','expired','review','cancelled') then return false;end if;
 if not exists(select 1 from pitacco_private.food99_intake_pilots p
 join pitacco_99food_sandbox.inbox i on i.store_id=p.store_id and i.id>p.baseline_id
 join pitacco_99food_sandbox.account a on a.store_id=p.store_id and a.app_id=i.app_id and a.app_shop_id=i.app_shop_id and a.revision=i.revision
 where p.store_id=p_store and p.enabled and i.id=p_inbox and i.digest=p_digest
 and i.event_type in ('orderNew','orderCancel') and i.disposition='quarantined'
 and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453'
 and a.app_shop_id='10001' and a.revision=3 and a.enabled) then return false;end if;
 insert into pitacco_private.food99_intake_results(store_id,inbox_id,disposition)
 values(p_store,p_inbox,p_disposition) on conflict(store_id,inbox_id) do nothing;
 return exists(select 1 from pitacco_private.food99_intake_results where store_id=p_store and inbox_id=p_inbox);
end $record$;
revoke all on function pitacco_private.food99_record_intake_result(uuid,bigint,text,text) from public,anon,authenticated,service_role;
commit;
