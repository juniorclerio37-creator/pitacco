-- Upgrade only the already deployed private admission function; preserve all other live hotfixes.
begin;
set local lock_timeout='4s';
do $upgrade$
declare actual text;
begin
 select prosrc into strict actual from pg_proc where oid='pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)'::regprocedure;
 if actual=$expected_new$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 paid_own boolean; verified_own boolean; recovered boolean; product_discount numeric;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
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
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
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
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled) then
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
end $expected_new$ then return;end if;
 if actual is distinct from $expected_old$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 paid_own boolean; recovered boolean; product_discount numeric;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
 paid_own:=coalesce(p_receipt->'provider_paid_own_verified'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 recovered:=paid_own and coalesce(p_receipt->'provider_status'='200'::jsonb,false);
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
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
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
   and (p_receipt->>'provider_customer_total' is null or p_receipt->>'provider_customer_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$')
   and not (p_receipt?'provider_dispatch')),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 else
 if (not paid_own and p_receipt->'discount' is distinct from '0'::jsonb) or nullif(btrim(p_receipt->>'address'),'') is null then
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
 if paid_own then
  if coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
   or coalesce(p_receipt->>'provider_original_payment_time','') !~ '^[0-9]{10}$'
   or p_receipt->>'provider_pay_channel' not in ('212','260','280')
   or p_receipt->>'payment' not in ('PIX','ONLINE')
   or p_receipt->'payment_online' is distinct from 'true'::jsonb
   or p_receipt->>'payment_status' is distinct from 'paid'
   or p_receipt->'collect_on_delivery' is distinct from 'false'::jsonb
   or p_receipt->'payment_on_delivery' is distinct from 'false'::jsonb
   or collect<>0 then raise exception '99FOOD_PAID_OWN_REVIEW';end if;
  product_discount:=(p_receipt->>'discount')::numeric;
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
end $expected_old$ then
  raise exception '99FOOD_ADMISSION_DEFINITION_UNEXPECTED';
 end if;
 execute $ddl$create or replace function pitacco_private.food99_production_admit(
 p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 paid_own boolean; verified_own boolean; recovered boolean; product_discount numeric;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
  raise exception '99FOOD_PRODUCTION_SCOPE';
 end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=p_store and enabled for share;
 if not found then raise exception '99FOOD_PRODUCTION_DISABLED';end if;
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
 or p_receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or p_receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or p_receipt->>'provider_app_shop_id' is distinct from p_store::text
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
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=p_store and partner_status_enabled) then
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
end $admit$;$ddl$;
end $upgrade$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
commit;
