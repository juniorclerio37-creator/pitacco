-- Use the original customer freight, not the discounted amount or settlement.
-- The ordinary courier earnings rule remains authoritative.
begin;
set local lock_timeout='4s';
create or replace function pitacco_private.food99_original_courier_fee(p_order uuid,p_store uuid)
returns numeric language sql stable security invoker set search_path='' as $fee$
 select case
 when jsonb_typeof(o.receipt->'delivery_fee_original')='number'
 and (o.receipt->>'delivery_fee_original')::numeric between 0 and 9999.99
 then (o.receipt->>'delivery_fee_original')::numeric
 when jsonb_typeof(o.receipt->'delivery_fee_customer')='number'
 and (not (o.receipt?'delivery_fee_discount') or jsonb_typeof(o.receipt->'delivery_fee_discount')='number')
 and (o.receipt->>'delivery_fee_customer')::numeric>=0
 and coalesce((o.receipt->>'delivery_fee_discount')::numeric,0)>=0
 and (o.receipt->>'delivery_fee_customer')::numeric+coalesce((o.receipt->>'delivery_fee_discount')::numeric,0) between 0 and 9999.99
 then (o.receipt->>'delivery_fee_customer')::numeric+coalesce((o.receipt->>'delivery_fee_discount')::numeric,0)
 else null end
 from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 and a.provider_order_id=o.receipt->>'external_order_id'
 where o.id=p_order and o.store_id=p_store and o.source='99food'
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='loja'
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and o.receipt->'provider_sandbox'='false'::jsonb
$fee$;
revoke all on function pitacco_private.food99_original_courier_fee(uuid,uuid) from public,anon,authenticated,service_role;
do $patch$
declare f text; patched text; anchor text;
begin
 f:=pg_get_functiondef('pitacco_private.capture_original_delivery_fee()'::regprocedure);
 if strpos(f,'food99_original_courier_fee')=0 then
  anchor:='\n[[:blank:]]*begin[[:blank:]\r]*\n';
  if f !~* anchor or strpos(f,'v_original')=0 then raise exception 'ORIGINAL_FEE_CAPTURE_UNEXPECTED';end if;
  patched:=regexp_replace(f,anchor,E'\nbegin\n if new.source=''99food'' and new.logistics_provider=''loja'' then\n  v_original:=pitacco_private.food99_original_courier_fee(new.order_id,new.store_id);\n  if v_original is not null then new.original_delivery_fee:=v_original;return new;end if;\n end if;\n','i');
  if patched=f then raise exception 'ORIGINAL_FEE_CAPTURE_UNCHANGED';end if;
  execute patched;
 end if;
 f:=pg_get_functiondef('pitacco_private.assign_courier_completion_earnings()'::regprocedure);
 if strpos(f,'food99_original_courier_fee')=0 then
  anchor:='v_original:=new.original_delivery_fee;';
  if strpos(f,anchor)=0 then raise exception 'COURIER_EARNINGS_UNEXPECTED';end if;
  execute replace(f,anchor,anchor||E'\n if new.source=''99food'' then\n  v_original:=coalesce(pitacco_private.food99_original_courier_fee(new.order_id,new.store_id),v_original);\n  new.original_delivery_fee:=v_original;\n end if;');
 end if;
end $patch$;

-- Repair only an independently authenticated, exact production order.
-- Never change payments from the customer, settled payouts or nonzero earnings.
create or replace function pitacco_private.food99_recover_courier_fee(
 p_delivery uuid,p_external text,p_net integer,p_discount integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $repair$
declare d public.deliveries%rowtype; o public.orders%rowtype; s uuid; oid uuid; fee numeric; r public.pitacco_courier_pay_rules%rowtype; snap public.pitacco_delivery_pay_snapshots%rowtype;
begin
 if session_user<>'postgres' or current_user<>'postgres'
 or p_external is null or p_external !~ '^[1-9][0-9]{0,18}$'
 or p_net is null or p_discount is null or p_net<0 or p_discount<0
 or p_net::bigint+p_discount::bigint>999999
 or p_status not in (100,200,400,500,600) or p_status is null
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select store_id,order_id into s,oid from public.deliveries where id=p_delivery;
 if s is null or oid is null then return 'not_found';end if;
 select * into o from public.orders where id=oid and store_id=s for update;
 if not found then return 'review';end if;
 select * into d from public.deliveries where id=p_delivery and order_id=oid and store_id=s for update;
 if not found then return 'review';end if;
 if o.source is distinct from '99food' or d.source is distinct from '99food'
 or d.logistics_provider is distinct from 'loja' or d.status='cancelada'
 or o.status is distinct from 'accepted'
 or o.receipt->>'external_order_id' is distinct from p_external
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=o.request_id and a.provider_order_id=p_external)
 or (jsonb_typeof(o.receipt->'delivery_fee_customer')='number' and (o.receipt->>'delivery_fee_customer')::numeric<>p_net/100.0)
 or (jsonb_typeof(o.receipt->'delivery_fee_discount')='number' and (o.receipt->>'delivery_fee_discount')::numeric<>p_discount/100.0)
 then return 'review';end if;
 fee:=(p_net::numeric+p_discount)/100;
 if d.courier_id is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=s and c.fleet_type='propria') then return 'review';end if;
 if jsonb_typeof(o.receipt->'delivery_fee_original')='number' and (o.receipt->>'delivery_fee_original')::numeric<>fee then return 'review_original_conflict';end if;
 if o.receipt->'delivery_fee_original' is distinct from to_jsonb(fee) then
  update public.orders set receipt=receipt||jsonb_build_object('delivery_fee_original',fee,'provider_original_freight_observed_at',to_timestamp(p_observed)) where id=o.id;
 end if;
 if d.original_delivery_fee is distinct from fee then
  update public.deliveries set original_delivery_fee=fee where id=d.id;
 end if;
 if d.status<>'entregue' then return 'fee_saved';end if;
 if p_status<>600 or d.courier_id is null or d.collected_at is null or coalesce(d.courier_payment,0)<>0 or fee<=0 then return 'fee_saved_no_credit_change';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text||d.courier_id::text,0));
 select * into r from public.pitacco_courier_pay_rules where store_id=s and courier_id=d.courier_id;
 if not found or r.mode is distinct from 'customer_fee' or coalesce(r.rate,0)<>0 then return 'fee_saved_rule_review';end if;
 select * into snap from public.pitacco_delivery_pay_snapshots where delivery_id=d.id for update;
 if found and (snap.store_id is distinct from s or snap.courier_id is distinct from d.courier_id or coalesce(snap.delivery_amount,0)<>0) then return 'fee_saved_snapshot_review';end if;
 if exists(select 1 from public.pitacco_courier_payouts p where p.store_id=s and p.courier_id=d.courier_id and (d.updated_at at time zone 'America/Sao_Paulo')::date between p.period_start and p.period_end) then
  return 'fee_saved_payout_review';
 end if;
 insert into public.pitacco_delivery_pay_snapshots(delivery_id,store_id,courier_id,pay_mode,rule_snapshot,delivery_amount)
 values(d.id,s,d.courier_id,'customer_fee',jsonb_build_object('original_delivery_fee',fee,'customer_paid_delivery_fee',p_net/100.0,'calculated_on','official_freight_recovery'),fee)
 on conflict(delivery_id) do update set delivery_amount=excluded.delivery_amount,rule_snapshot=coalesce(public.pitacco_delivery_pay_snapshots.rule_snapshot,'{}'::jsonb)||excluded.rule_snapshot;
 update public.deliveries set courier_payment=fee,updated_at=d.updated_at where id=d.id and coalesce(courier_payment,0)=0;
 if not exists(select 1 from public.deliveries x where x.id=d.id and x.courier_payment=fee and x.updated_at=d.updated_at and x.status='entregue') then raise exception 'COURIER_CREDIT_NOT_PRESERVED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_courier_original_fee_recovered',jsonb_build_object('delivery',d.id,'fee',fee,'customer_paid_fee',p_net/100.0,'provider_status',p_status));
 return 'credit_recovered';
end $repair$;
revoke all on function pitacco_private.food99_recover_courier_fee(uuid,text,integer,integer,integer,bigint) from public,anon,authenticated,service_role;
commit;
