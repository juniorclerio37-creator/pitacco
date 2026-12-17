-- CLONE ONLY: production-derived common admission + own completion scope reconciliation.
-- Never install directly. Requires stage3b first rehearsal, disabled production flags.
SET LOCAL plpgsql.check_asserts=on;
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR to_regprocedure('pitacco_private.marketplace_99food_shared_action_gate_v2(uuid)') IS NULL
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated
 AND conrelid IN ('pitacco_private.marketplace_intake_rollout_v2'::regclass,'pitacco_private.marketplace_99food_scope_v2'::regclass,'pitacco_private.marketplace_99food_runtime_v2'::regclass))<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'ISOLATED_STAGE3B_REQUIRED'; END IF;
END $pre$;
CREATE TEMP TABLE ml3b2_hashes(signature text,expected text) ON COMMIT DROP;
INSERT INTO ml3b2_hashes VALUES
('pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)','4f6759c852da570fa0580c4d766ad228'),
('pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)','b033745bbce9663164336f6c55da472c'),
('pitacco_private.food99_native_financial_basis(jsonb)','3799af87300aa8f7e6dbc82c384380ab'),
('pitacco_private.commission_product_base_by_source(text,jsonb)','db908c6cc45275683f8754f30c1ab61e'),
('pitacco_private.food99_prod_own_eligible(uuid,uuid,text,integer)','f298f342e8150d2e2cd5f953fef48d6f'),
('pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint)','5169a30acfa90ad31eda8bb9ec393a7b'),
('pitacco_private.food99_prod_reconcile_external_completion(uuid,text,integer,bigint)','a725a1692bee3decb4a12174dfe6ad7e');
CREATE TEMP TABLE ml3b2_before ON COMMIT DROP AS
SELECT p.oid,pg_get_functiondef(p.oid) AS definition,p.proacl,p.proowner FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
WHERE ns.nspname IN ('public','pitacco_private') AND p.prokind IN ('f','p');
DO $hash$
DECLARE r record;
BEGIN
 FOR r IN SELECT * FROM pg_temp.ml3b2_hashes LOOP
 IF md5(pg_get_functiondef(to_regprocedure(r.signature))) IS DISTINCT FROM r.expected
 THEN RAISE EXCEPTION 'LIVE_DEFINITION_CHANGED: %',r.signature; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM pg_depend d JOIN pg_class c ON c.oid=d.objid
 WHERE d.classid='pg_class'::regclass AND d.refclassid='pg_proc'::regclass
 AND d.refobjid IN ('pitacco_private.food99_native_financial_basis(jsonb)'::regprocedure,'pitacco_private.commission_product_base_by_source(text,jsonb)'::regprocedure)
 AND c.relkind IN ('i','I'))
 THEN RAISE EXCEPTION 'FINANCE_EXPRESSION_INDEX_REQUIRES_REVIEW'; END IF;
END $hash$;

CREATE OR REPLACE FUNCTION pitacco_private.food99_native_financial_basis(p_receipt jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare subtotal numeric; discounts numeric; freight_discount numeric; freight numeric; basis numeric;
begin
 if p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->>'logistics' is distinct from 'marketplace'
 or not coalesce(case when p_receipt?'marketplace_connection_id' then exists(
  select 1 from pitacco_private.marketplace_connections_v2 c
  join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
  where c.id::text=p_receipt->>'marketplace_connection_id' and c.provider='99food' and c.environment='production'
  and s.app_id=p_receipt->>'provider_app_id' and s.app_shop_id=p_receipt->>'provider_app_shop_id' and c.external_shop_id=p_receipt->>'provider_shop_id')
 else (p_receipt->>'provider_app_id'='5764607618813790295' and p_receipt->>'provider_shop_id'='5764608224175853542'
 and p_receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9') end,false)
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_merchant_rule_basis_kind' is distinct from 'products_minus_item_and_delivery_discounts_minus_store_freight'
 or pitacco_private.commission_product_base(p_receipt) is null
 or coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_store_charged_delivery','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_merchant_rule_basis','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then return null;end if;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 discounts:=(p_receipt->>'discount')::numeric;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 freight:=(p_receipt->>'provider_store_charged_delivery')::numeric;
 basis:=greatest(0,subtotal-discounts-freight_discount-freight);
 if (p_receipt->>'provider_merchant_rule_basis')::numeric<>basis then return null;end if;
 return round(basis*100)::bigint;
end $function$
;
CREATE OR REPLACE FUNCTION pitacco_private.commission_product_base_by_source(p_source text, p_receipt jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare product_discount numeric; freight_discount numeric; total_discount numeric;
begin
 -- 99FOOD_UNRECONCILED_COMMISSION_GUARD_V1
 if p_source='99food' and p_receipt->>'environment'='production' and p_receipt->>'provider_finance_state'='unreconciled' then
  return null;
 end if;

 if p_source='99food' and p_receipt->>'environment'='production' and p_receipt->>'logistics'='marketplace' and p_receipt?'provider_merchant_rule_basis_kind' then return pitacco_private.food99_native_financial_basis(p_receipt);end if;
 if p_source is distinct from 'ifood' then return pitacco_private.commission_product_base(p_receipt);end if;
 -- iFood total.benefits includes DELIVERY_FEE benefits. The ingestion
 -- explicitly stores delivery_fee_discount separately; don't subtract it twice.
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
 total_discount:=(p_receipt->>'discount')::numeric;
 if not (p_receipt?'delivery_fee_discount') then
  -- Old payloads with no benefits are unambiguous; otherwise require review.
  if total_discount=0 then return pitacco_private.commission_product_base(p_receipt);end if;
  return null;
 end if;
 if coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 if freight_discount>total_discount then return null;end if;
 if freight_discount>0 then
  if coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
  if freight_discount>coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee')::numeric then return null;end if;
 end if;
 product_discount:=total_discount-freight_discount;
 -- Preserve the existing fail-closed refund/cancelled item checks and subtotal validation.
 return pitacco_private.commission_product_base(jsonb_set(p_receipt,'{discount}',to_jsonb(product_discount),false));
end $function$
;
CREATE FUNCTION pitacco_private.food99_admit_common_v2(p_connection uuid, p_store uuid, p_request uuid, p_event_digest text, p_event_time bigint, p_receipt jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 paid_own boolean; verified_own boolean; recovered boolean; product_discount numeric;
 scope_app text:= '5764607618813790295'; scope_shop text:= '5764608224175853542'; scope_app_shop text:=p_store::text; scope_native boolean;
begin
 if p_receipt?'marketplace_identity' or p_receipt?'marketplace_connection_id' then raise exception '99FOOD_SCOPED_IDENTITY_INPUT';end if;
 if p_connection is null then
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 else
 select s.app_id,c.external_shop_id,s.app_shop_id,rt.cutover_at,rt.native_enabled
 into scope_app,scope_shop,scope_app_shop,cutoff,scope_native
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
 and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled
 for update of c for share of s,rt,ro;
 if not found then raise exception '99FOOD_SCOPED_ADMISSION_DISABLED';end if;
 end if;
 paid_own:=coalesce(p_receipt->'provider_paid_own_verified'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 verified_own:=paid_own or coalesce(p_receipt->'provider_verified_own'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 recovered:=(verified_own or coalesce(p_receipt->'provider_verified_platform'='true'::jsonb and p_receipt->>'logistics'='marketplace',false)) and coalesce(p_receipt->'provider_status'='200'::jsonb,false);
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-(case when recovered then 86400 else 250 end)
 or (recovered and (coalesce(p_receipt->>'provider_recovery_observed_epoch','')!~'^[0-9]{10}$' or
  (p_receipt->>'provider_recovery_observed_epoch')::numeric not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5))
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from scope_app
 or p_receipt->>'provider_shop_id' is distinct from scope_shop
 or p_receipt->>'provider_app_shop_id' is distinct from scope_app_shop
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace')
 or (p_receipt->'provider_status' is distinct from '100'::jsonb and not recovered)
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
 if p_connection is not null then
  if p_receipt->>'provider_finance_state'='unreconciled' or p_receipt->'provider_operational_payment_verified'='true'::jsonb or p_receipt->'provider_operational_verified'='true'::jsonb then raise exception '99FOOD_SCOPED_UNRECONCILED_NOT_ENABLED';end if;
  p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
 end if;
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if (p_connection is null and not exists(select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled)) or (p_connection is not null and scope_native is not true) then
   raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
  basis:=pitacco_private.food99_native_financial_basis(p_receipt);
  if basis is null or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from basis then
   raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
  total:=basis::numeric/100;
  if not coalesce((((p_receipt->>'payment' in ('PIX','ONLINE')
   and p_receipt->>'payment_status'='paid' and p_receipt->'payment_online'='true'::jsonb)
   or (p_receipt->'provider_verified_platform'='true'::jsonb
   and p_receipt->'provider_platform_payment_on_delivery'='true'::jsonb
   and p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->>'payment_status'='pending' and p_receipt->'payment_online'='false'::jsonb
   and coalesce(p_receipt->>'provider_platform_store_collection','') ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'))
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and p_receipt->'amount_to_collect'='0'::jsonb
   and p_receipt->'provider_customer_total_unknown'=to_jsonb(p_receipt->>'provider_customer_total' is null)
   and p_receipt->'total' is not distinct from p_receipt->'provider_customer_total'
   and (p_receipt->>'provider_customer_total' is null or p_receipt->>'provider_customer_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$')
   and not (p_receipt?'provider_dispatch')),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 else
 if (not verified_own and p_receipt->'discount' is distinct from '0'::jsonb) or nullif(btrim(p_receipt->>'address'),'') is null then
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
 product_discount:=0;
 if verified_own then
  if coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then
   raise exception '99FOOD_OWN_DISCOUNT_REVIEW';end if;
  product_discount:=(p_receipt->>'discount')::numeric;
  if not paid_own and not coalesce((
   p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->'payment_online'='false'::jsonb
   and p_receipt->>'payment_status'='pending'
   and coalesce(p_receipt->>'provider_original_payment_time','0')='0'
  ),false) then raise exception '99FOOD_OFFLINE_OWN_REVIEW';end if;
 end if;
 if paid_own then
  if coalesce(p_receipt->>'provider_original_payment_time','') !~ '^[0-9]{10}$'
   or coalesce(p_receipt->>'provider_pay_channel','') !~ '^[1-9][0-9]{0,11}$'
   or p_receipt->>'payment' not in ('PIX','ONLINE')
   or p_receipt->'payment_online' is distinct from 'true'::jsonb
   or p_receipt->>'payment_status' is distinct from 'paid'
   or p_receipt->'collect_on_delivery' is distinct from 'false'::jsonb
   or p_receipt->'payment_on_delivery' is distinct from 'false'::jsonb
   or collect<>0 then raise exception '99FOOD_PAID_OWN_REVIEW';end if;
 end if;
 if subtotal<=0 or product_discount<0 or product_discount>=subtotal or total<>subtotal-product_discount+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from ((subtotal-product_discount)*100)::bigint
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
  if prev.request_id is distinct from p_request
  or (p_connection is null and exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=prev.order_id))
  or (p_connection is not null and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x
    where x.order_id=prev.order_id and x.store_id=p_store and x.connection_id=p_connection and x.external_order_id=oid))
  then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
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
 if p_connection is not null and not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,scope_shop,oid,p_request,p_event_digest)
 then raise exception '99FOOD_SCOPED_IDENTITY';end if;
 if recovered then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_accept_confirmed_at',clock_timestamp(),'provider_recovered_accepted',true)
  where id=new_order;
  insert into public.operation_audit(store_id,order_id,action,details)
  values(p_store,new_order,'99food_production_recovered_accepted',jsonb_build_object('provider_status',200,'official_observed_epoch',p_receipt->'provider_recovery_observed_epoch'));
  if not exists(select 1 from public.orders where id=new_order and status='accepted' and preparation_status='preparing') then
   raise exception '99FOOD_RECOVERY_STATE';end if;
 end if;
 return jsonb_build_object('status','admitted','order_id',new_order);
end $function$
;
CREATE FUNCTION pitacco_private.food99_operational_admit_common_v2(p_connection uuid, p_store uuid, p_request uuid, p_event_digest text, p_event_time bigint, p_receipt jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare oid text; prev pitacco_private.food99_production_admissions%rowtype;
 cutoff timestamptz; recovered boolean; new_order uuid; existing public.orders%rowtype;
 scope_app text:= '5764607618813790295'; scope_shop text:= '5764608224175853542'; scope_app_shop text:=p_store::text; scope_native boolean;
begin
 if p_receipt?'marketplace_identity' or p_receipt?'marketplace_connection_id' then raise exception '99FOOD_SCOPED_IDENTITY_INPUT';end if;
 if p_connection is null then
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 then raise exception '99FOOD_OPERATIONAL_SCOPE';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled and operational_admission_enabled for share;
 if not found then raise exception '99FOOD_OPERATIONAL_DISABLED';end if;
 else
 select s.app_id,c.external_shop_id,s.app_shop_id,rt.cutover_at,rt.native_enabled and rt.partner_enabled
 into scope_app,scope_shop,scope_app_shop,cutoff,scope_native
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
 and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled and rt.operational_admission_enabled
 for update of c for share of s,rt,ro;
 if not found then raise exception '99FOOD_OPERATIONAL_DISABLED';end if;
 end if;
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
 select 1 where (p_connection is null and exists(select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled)) or (p_connection is not null and scope_native is true))
 then raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_OPERATIONAL_ID';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request
  or (p_connection is null and exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=prev.order_id))
  or (p_connection is not null and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x
    where x.order_id=prev.order_id and x.store_id=p_store and x.connection_id=p_connection and x.external_order_id=oid))
  or (p_connection is not null and not exists(select 1 from pitacco_private.marketplace_99food_operational_finance_v2 f where f.order_id=prev.order_id and f.connection_id=p_connection and f.store_id=p_store))
  then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
 (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_CONFLICT';end if;
 new_order:=gen_random_uuid();
 if p_connection is null then
  insert into pitacco_private.food99_operational_finance(order_id,store_id,provider_order_id,request_id,event_digest)
  values(new_order,p_store,oid,p_request,p_event_digest);
 else
  -- As in live v4, descriptive values may be present without authorizing
  -- settlement; guard gross/fees and commission independently.
  if p_receipt ?| array['provider_merchant_rule_basis','courier_collection','provider_operational_payment_verified']
   or exists(select 1 from jsonb_each(p_receipt) x(k,v)
      where k in ('subtotal','discount','total','delivery_fee_customer','delivery_fee_discount','provider_service_fee')
      and case when v='null'::jsonb then false
               when jsonb_typeof(v)='number' and v::text ~ '^[0-9]{1,11}([.][0-9]{1,2})?$'
               then (v::text)::numeric>10000000000 else true end)
   or exists(select 1 from jsonb_each(p_receipt) x(k,v)
      where k in ('payment','payment_online','payment_on_delivery','collect_on_delivery','amount_to_collect',
                  'provider_platform_payment_on_delivery','provider_platform_store_collection','change_for')
      and v<>'null'::jsonb)
  then raise exception '99FOOD_OPERATIONAL_RECEIPT';end if;
  insert into pitacco_private.marketplace_99food_operational_finance_v2(order_id,connection_id,store_id,provider_order_id,request_id,event_digest)
  values(new_order,p_connection,p_store,oid,p_request,p_event_digest);
  p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
 end if;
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
 if p_connection is not null and not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,scope_shop,oid,p_request,p_event_digest)
 then raise exception '99FOOD_SCOPED_IDENTITY';end if;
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
CREATE OR REPLACE FUNCTION pitacco_private.food99_prod_own_eligible(p_delivery uuid, p_actor uuid, p_action text, p_expected integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare o public.orders%rowtype; d public.deliveries%rowtype; active_return boolean;
begin
 if p_actor is null or p_action is null or p_action not in ('dispatch','track','verify_code')
 or p_expected is null or p_expected not in (200,400,500) then return false;end if;
 select * into d from public.deliveries where id=p_delivery;
 if not found then return false;end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id;
 if not found or (not (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)) and o.store_id is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)
 or o.source is distinct from '99food' or d.source is distinct from '99food'
 or d.logistics_provider is distinct from 'loja' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'is_test' is distinct from 'false'::jsonb
 or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or (case when (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)) then not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 else (o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from o.store_id::text) end)
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.delivery_code_verified_at is not null
 or d.requires_delivery_code is distinct from true
 or not exists(select 1 from pitacco_private.food99_production_admissions a
  where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
  and a.provider_order_id=o.receipt->>'external_order_id')
 or (case when (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)) then not exists(select 1 from pitacco_private.marketplace_99food_own_gate_v2(o.id) p where o.created_at>=p.cutover_at)
 else not exists(select 1 from pitacco_private.food99_production_pilot p
  where p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled and p.own_logistics_enabled and o.created_at>=p.cutover_at) end)
 or not exists(select 1 from public.couriers c join auth.users u on u.id=c.user_id
  where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor
  and c.active and c.fleet_type='propria' and (u.banned_until is null or u.banned_until<=now()))
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 or exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.state<>'committed' and not (a.action='confirm' and a.state='review' and a.reserved_at is null and a.acknowledged_at is null and a.provider_status=200 and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))
 then return false;end if;
 -- A deployment without the physical return workflow cannot send logistics.
 if to_regclass('pitacco_private.own_delivery_returns') is null then return false;end if;
 select exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id) into active_return;
 if active_return then return false;end if;
 if p_action='dispatch' then
  return p_expected=200 and not(o.receipt ? 'provider_dispatch_confirmed_at') and (
   (d.batch_id is null and exists(select 1 from public.operation_audit a
    where a.store_id=d.store_id and a.order_id=o.id and a.actor=p_actor
    and a.action='courier_departed_single' and a.details->>'delivery'=d.id::text
    and a.details->>'courier'=d.courier_id::text))
   or (d.batch_id is not null and exists(select 1 from public.delivery_batches b
    where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
    and b.departed_at is not null and b.completed_at is null)));
 end if;
 if p_expected not in (400,500) or (not exists(select 1 from pitacco_private.food99_production_own_journal j
 where j.order_id=o.id and j.delivery_id=d.id and j.courier_id=d.courier_id and j.action='dispatch' and j.state='committed')
 and not pitacco_private.food99_prod_ready_departed(d.id,p_actor))
 then return false;end if;
 if p_action='track' then return true;end if;
 -- The same canonical collection check used by the sandbox courier flow.
 return p_action='verify_code' and d.arrived_at is not null
 and pitacco_private.food99_prod_payment_ready(o.receipt,o.gross,d.courier_id);
end $function$
;
CREATE OR REPLACE FUNCTION pitacco_private.food99_prod_own_commit_code(p_id uuid, p_delivery uuid, p_actor uuid, p_status integer, p_observed bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare j pitacco_private.food99_production_own_journal%rowtype; o public.orders%rowtype;
 d public.deliveries%rowtype; payment jsonb; stamp timestamptz;
begin
 if p_status is distinct from 600 or p_observed is null or
 p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=j.order_id and store_id=j.store_id for update;
 if not found then return false;end if;
 select * into d from public.deliveries where id=j.delivery_id and order_id=o.id and store_id=o.store_id for update;
 if not found then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id for update;
 if j.action is distinct from 'verify_code' or j.delivery_id is distinct from p_delivery or j.actor_id is distinct from p_actor
 or d.courier_id is distinct from j.courier_id then return false;end if;
 if j.state='committed' then return d.status='entregue' and pitacco_private.food99_prod_has_delivery_proof(d.id,d.store_id,o.id,d.courier_id,d.delivery_code_verified_at);end if;
 if j.state is distinct from 'acknowledged' or j.provider_errno is distinct from 0 or j.acknowledged_at is null
 or d.status is distinct from 'retirada' or d.collected_at is null or d.arrived_at is null or d.delivery_code_verified_at is not null
 or d.requires_delivery_code is distinct from true or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or o.source is distinct from '99food' or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->>'logistics' is distinct from 'loja'
 or (case when (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)) then not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 else (o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from o.store_id::text) end)
 or o.receipt->'provider_status' is distinct from to_jsonb(j.expected_status)
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.fleet_type='propria' and c.active)
 or (not exists(select 1 from pitacco_private.food99_production_own_journal x where x.order_id=o.id and x.delivery_id=d.id and x.courier_id=d.courier_id and x.action='dispatch' and x.state='committed')
 and not pitacco_private.food99_prod_ready_departed(d.id,p_actor))
 or exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
 then return false;end if;
 payment:=pitacco_private.courier_payment_details(o.receipt,o.gross);
 if not pitacco_private.food99_prod_payment_ready(o.receipt,o.gross,d.courier_id) then return false;end if;
 stamp:=clock_timestamp();
 update pitacco_private.food99_production_own_journal set state='committed',provider_status=600,resolved_at=stamp where id=j.id;
 update public.orders set preparation_status='completed',
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_code_verified_at',stamp) where id=o.id;
 -- Existing completion/pay triggers run normally. Never post a separate payout.
 update public.deliveries set status='entregue',delivery_code_verified_at=stamp,updated_at=stamp where id=d.id;
 if d.batch_id is not null then
  perform 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id for update;
  if not found then raise exception '99FOOD_PRODUCTION_ROUTE_SCOPE';end if;
  update public.delivery_batches b set completed_at=stamp where b.id=d.batch_id and b.completed_at is null
  and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada'));
 end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(o.store_id,o.id,p_actor,'99food_production_code_verified',jsonb_build_object('delivery',d.id,'journal_id',j.id,'provider_status',600));
 return true;
end $function$
;
CREATE FUNCTION pitacco_private.food99_external_completion_common_v2(p_connection uuid,p_expected_store uuid,p_delivery uuid, p_external text, p_status integer, p_observed bigint)
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare d public.deliveries%rowtype; o public.orders%rowtype; s uuid; oid uuid; stamp timestamptz; review_payment boolean;
begin
 if session_user<>'postgres' or current_user<>'postgres'
 or p_external is null or p_external !~ '^[1-9][0-9]{0,18}$'
 or p_status is distinct from 600 or p_observed is null
 or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return 'review';end if;
 select store_id,order_id into s,oid from public.deliveries where id=p_delivery;
 if s is null or oid is null then return 'not_found';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text,13));
 select * into o from public.orders where id=oid and store_id=s for update;
 if not found then return 'review';end if;
 select * into d from public.deliveries where id=p_delivery and store_id=s and order_id=oid for update;
 if not found then return 'review';end if;
 if d.status='entregue' then return 'already_completed';end if;
 if d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or o.source is distinct from '99food' or o.status is distinct from 'accepted'
 or o.preparation_status not in ('ready','completed')
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'external_order_id' is distinct from p_external
 or (case when p_connection is not null then
   s is distinct from p_expected_store or pitacco_private.marketplace_99food_resolve_order_v2(o.id,s)->>'connection_id' is distinct from p_connection::text
 else ((o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)) or o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from s::text) end)
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=o.request_id and a.provider_order_id=p_external)
 or not ((d.status='retirada' and d.collected_at is not null and d.courier_id is not null and exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=s and c.fleet_type='propria'))
 or (d.status='pendente' and d.courier_id is null and d.collected_at is null and d.batch_id is null))
 or exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
 then return 'review';end if;
 if d.batch_id is not null then
  perform 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=s and b.courier_id=d.courier_id for update;
  if not found then return 'review';end if;
 end if;
 stamp:=clock_timestamp();
 review_payment:=pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state' is distinct from 'paid';
 insert into pitacco_private.food99_prod_external_completion(delivery_id,order_id,store_id,request_id,courier_id,provider_order_id,observed_at,provider_status)
 values(d.id,o.id,s,o.request_id,d.courier_id,p_external,to_timestamp(p_observed),600);
 update public.orders set preparation_status='completed',
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_external_completion_observed_at',to_timestamp(p_observed),'provider_completion_evidence','production_official_read','provider_completion_payment_review',review_payment)
 where id=o.id;
 update public.deliveries set status='entregue',updated_at=stamp where id=d.id;
 if d.batch_id is not null then
  update public.delivery_batches b set completed_at=stamp where b.id=d.batch_id and b.completed_at is null
  and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada') and x.capacity_released_at is null);
 end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_external_completion',jsonb_build_object('delivery',d.id,'provider_status',600,'official_observed_epoch',p_observed,'local_pin_synthesized',false,'payment_review',review_payment));
 return 'completed';
end $function$
;

REVOKE ALL ON FUNCTION pitacco_private.food99_admit_common_v2(uuid,uuid,uuid,text,bigint,jsonb) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_production_admit(p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 RETURN pitacco_private.food99_admit_common_v2(NULL,p_store,p_request,p_event_digest,p_event_time,p_receipt);
 END $common$;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_admit_v2(p_connection uuid,p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 IF p_connection IS NULL THEN RAISE EXCEPTION '99FOOD_SCOPED_IDENTITY_INPUT'; END IF;
 RETURN pitacco_private.food99_admit_common_v2(p_connection,p_store,p_request,p_event_digest,p_event_time,p_receipt);
 END $common$;

REVOKE ALL ON FUNCTION pitacco_private.food99_operational_admit_common_v2(uuid,uuid,uuid,text,bigint,jsonb) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_production_admit_operational(p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 RETURN pitacco_private.food99_operational_admit_common_v2(NULL,p_store,p_request,p_event_digest,p_event_time,p_receipt);
 END $common$;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_admit_operational_v2(p_connection uuid,p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 IF p_connection IS NULL THEN RAISE EXCEPTION '99FOOD_SCOPED_IDENTITY_INPUT'; END IF;
 RETURN pitacco_private.food99_operational_admit_common_v2(p_connection,p_store,p_request,p_event_digest,p_event_time,p_receipt);
 END $common$;

REVOKE ALL ON FUNCTION pitacco_private.food99_external_completion_common_v2(uuid,uuid,uuid,text,integer,bigint) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_prod_reconcile_external_completion(p_delivery uuid,p_external text,p_status integer,p_observed bigint)
 RETURNS text LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 RETURN pitacco_private.food99_external_completion_common_v2(NULL,NULL,p_delivery,p_external,p_status,p_observed);
 END $common$;
CREATE FUNCTION pitacco_private.marketplace_99food_reconcile_external_completion_v2(p_connection uuid,p_store uuid,p_delivery uuid,p_external text,p_status integer,p_observed bigint)
 RETURNS text LANGUAGE plpgsql SET search_path='' AS $common$ BEGIN
 IF p_connection IS NULL OR p_store IS NULL THEN RETURN 'review'; END IF;
 RETURN pitacco_private.food99_external_completion_common_v2(p_connection,p_store,p_delivery,p_external,p_status,p_observed);
 END $common$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_reconcile_external_completion_v2(uuid,uuid,uuid,text,integer,bigint) FROM public,anon,authenticated,service_role;
DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml3b2_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR p.proacl IS DISTINCT FROM b.proacl OR p.proowner IS DISTINCT FROM b.proowner
 OR (p.oid NOT IN (SELECT to_regprocedure(signature) FROM pg_temp.ml3b2_hashes)
 AND p.oid NOT IN ('pitacco_private.marketplace_99food_admit_v2(uuid,uuid,uuid,text,bigint,jsonb)'::regprocedure,'pitacco_private.marketplace_99food_admit_operational_v2(uuid,uuid,uuid,text,bigint,jsonb)'::regprocedure)
 AND pg_get_functiondef(p.oid) IS DISTINCT FROM b.definition))
 THEN RAISE EXCEPTION 'UNEXPECTED_FUNCTION_CHANGE'; END IF;
 IF pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR pitacco_private.food99_prod_own_eligible(gen_random_uuid(),gen_random_uuid(),'verify_code',500) IS DISTINCT FROM false
 OR pitacco_private.food99_prod_own_commit_code(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),600,extract(epoch from now())::bigint) IS DISTINCT FROM false
 OR pitacco_private.marketplace_99food_reconcile_external_completion_v2(NULL,NULL,gen_random_uuid(),'1',600,extract(epoch from now())::bigint) IS DISTINCT FROM 'review'
 THEN RAISE EXCEPTION 'NEGATIVE_SCOPE_TEST_FAILED'; END IF;
END $post$;
SELECT 'MULTILOJAS_3B_SHARED_ADMISSION_AND_COMPLETION_REHEARSAL_OK' AS result;
