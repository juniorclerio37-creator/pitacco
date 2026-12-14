-- Candidate: final accounting only for orders completed locally AND at 99Food.
-- This is not a payment release and must not be installed before the separate
-- operational-payment journal and terminal synchronization are validated.
begin;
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
commit;
