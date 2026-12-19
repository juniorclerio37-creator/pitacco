-- Candidate ONLY. Operational payment is an independent, host-verified
-- transition. It must not mark accounting verified or populate gross/fees.
begin;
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
commit;
