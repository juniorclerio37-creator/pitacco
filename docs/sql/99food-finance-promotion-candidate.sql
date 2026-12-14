-- Candidate only; requires the operational admission journal.
-- Do not activate direct intake yet. Host must verify two official reads.
begin;
alter table pitacco_private.food99_operational_finance
 add column if not exists reconciled_at timestamptz,
 add column if not exists reconciliation_patch jsonb;

create or replace function pitacco_private.food99_promote_operational_finance(p jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $promote$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype;
 o public.orders%rowtype; updated public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; observed_status integer;
 patch jsonb; r jsonb; gross_value numeric; base bigint; payment jsonb;
 allowed constant text[]:=array[
 'subtotal','discount','delivery_fee_customer','delivery_fee_discount','provider_service_fee',
 'provider_store_charged_delivery','provider_item_shop_subsidy','provider_freight_shop_subsidy',
 'provider_product_net','provider_gross_basis','provider_merchant_rule_basis','provider_merchant_rule_basis_kind',
 'provider_customer_total','provider_customer_total_unknown','provider_gross','total','payment',
 'payment_status','payment_online','payment_on_delivery','collect_on_delivery','amount_to_collect',
 'provider_pay_channel','provider_payment_review','provider_settlement_unverified','provider_verified_own',
 'provider_paid_own_verified','provider_original_payment_time','provider_reported_payment_time',
 'provider_verified_platform','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for'];
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'merchant_settlement_verified' is distinct from 'false'::jsonb
 or p->'database_write_allowed' is distinct from 'false'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 or coalesce(p->>'provider_status','') not in ('100','200')
 or jsonb_typeof(p->'financial_patch') is distinct from 'object'
 then raise exception 'FINANCE_PROMOTION_SCOPE';end if;
 oid:=p->>'provider_order_id'; req:=(p->>'request_id')::uuid; dg:=p->>'event_digest';
 ep:=(p->>'observed_epoch')::bigint; observed_status:=(p->>'provider_status')::integer; patch:=p->'financial_patch';
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 or exists(select 1 from jsonb_object_keys(patch) k where not(k=any(allowed)))
 then raise exception 'FINANCE_PROMOTION_PATCH';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 select * into f from pitacco_private.food99_operational_finance where store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg
 then raise exception 'FINANCE_PROMOTION_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.source is distinct from '99food' or o.request_id is distinct from req
 or o.receipt->>'external_order_id' is distinct from oid
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'FINANCE_PROMOTION_IDENTITY';end if;
 if f.state='verified' then
  if f.reconciliation_patch is distinct from patch then raise exception 'FINANCE_PROMOTION_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 or o.gross is not null or o.fees is not null
 or o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' is distinct from to_jsonb(observed_status)
 then raise exception 'FINANCE_PROMOTION_LOCAL_STATE';end if;
 -- No collection, status, address, contact, or route overwrite. Only the
 -- verified financial fields may replace their provisional representations.
 r:=o.receipt||patch||jsonb_build_object('provider_finance_state','verified');
 if r->'provider_payment_review' is distinct from 'false'::jsonb
 or r->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or jsonb_typeof(r->'subtotal') is distinct from 'number'
 or jsonb_typeof(r->'discount') is distinct from 'number'
 or (r->>'subtotal')::numeric<=0 or (r->>'discount')::numeric<0
 or (r->>'discount')::numeric>=(r->>'subtotal')::numeric
 or jsonb_typeof(r->'payment_online') is distinct from 'boolean'
 or jsonb_typeof(r->'amount_to_collect') is distinct from 'number'
 then raise exception 'FINANCE_PROMOTION_UNVERIFIED';end if;
 base:=pitacco_private.commission_product_base_by_source('99food',r);
 if base is null or base<=0 then raise exception 'FINANCE_PROMOTION_BASE';end if;
 if r->>'logistics'='loja' then
  if r->'provider_verified_own' is distinct from 'true'::jsonb
   or jsonb_typeof(r->'total') is distinct from 'number'
   or jsonb_typeof(r->'delivery_fee_customer') is distinct from 'number'
   or jsonb_typeof(r->'provider_service_fee') is distinct from 'number'
   or (r->>'total')::numeric is distinct from ((r->>'subtotal')::numeric-(r->>'discount')::numeric+(r->>'delivery_fee_customer')::numeric+(r->>'provider_service_fee')::numeric)
   or base is distinct from (((r->>'subtotal')::numeric-(r->>'discount')::numeric)*100)::bigint
  then raise exception 'FINANCE_PROMOTION_OWN';end if;
  gross_value:=(r->>'total')::numeric;
  payment:=pitacco_private.courier_payment_details(r,gross_value);
  if not coalesce(((r->>'payment' in ('PIX','ONLINE') and r->>'payment_status'='paid'
   and r->'payment_online'='true'::jsonb and r->'provider_paid_own_verified'='true'::jsonb
   and r->'payment_on_delivery'='false'::jsonb and r->'collect_on_delivery'='false'::jsonb
   and r->'amount_to_collect'='0'::jsonb and payment->>'state'='paid')
   or (r->>'payment' in ('CASH','card_on_delivery') and r->>'payment_status'='pending'
   and r->'payment_online'='false'::jsonb and r->'payment_on_delivery'='true'::jsonb
   and r->'collect_on_delivery'='true'::jsonb and (r->>'amount_to_collect')::numeric=gross_value
   and payment->>'state'='collect' and (payment->>'amount')::numeric=gross_value)),false)
  then raise exception 'FINANCE_PROMOTION_COLLECTION';end if;
 elsif r->>'logistics'='marketplace' then
  if r->'provider_verified_platform' is distinct from 'true'::jsonb
   or pitacco_private.food99_native_financial_basis(r) is distinct from base
   or r->'payment_on_delivery' is distinct from 'false'::jsonb
   or r->'collect_on_delivery' is distinct from 'false'::jsonb
   or r->'amount_to_collect' is distinct from '0'::jsonb
   or r->'provider_customer_total_unknown' is distinct from to_jsonb(r->>'provider_customer_total' is null)
   or r->'total' is distinct from r->'provider_customer_total'
   or not coalesce(((r->>'payment' in ('PIX','ONLINE') and r->>'payment_status'='paid' and r->'payment_online'='true'::jsonb)
    or (r->>'payment' in ('CASH','card_on_delivery') and r->>'payment_status'='pending' and r->'payment_online'='false'::jsonb
    and r->'provider_platform_payment_on_delivery'='true'::jsonb and jsonb_typeof(r->'provider_platform_store_collection')='number')),false)
  then raise exception 'FINANCE_PROMOTION_NATIVE';end if;
  gross_value:=base::numeric/100;
 else raise exception 'FINANCE_PROMOTION_MODE';end if;
 if gross_value<=0 or gross_value<>round(gross_value,2) then raise exception 'FINANCE_PROMOTION_GROSS';end if;
 -- Update journal first so the existing authoritative order guard allows the
 -- transition. Both records and audit are committed or rolled back together.
 update pitacco_private.food99_operational_finance set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 update public.orders set gross=gross_value,fees=0,receipt=r where id=o.id returning * into updated;
 if updated.status is distinct from o.status or updated.preparation_status is distinct from o.preparation_status
 or updated.created_at is distinct from o.created_at or updated.accepted_at is distinct from o.accepted_at
 or updated.receipt is distinct from r or updated.gross is distinct from gross_value
 then raise exception 'FINANCE_PROMOTION_STATE_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_financial_reconciled',jsonb_build_object('base_cents',base,'merchant_settlement_verified',false));
 return jsonb_build_object('status','verified');
end $promote$;
revoke all on function pitacco_private.food99_promote_operational_finance(jsonb) from public,anon,authenticated,service_role;
commit;
