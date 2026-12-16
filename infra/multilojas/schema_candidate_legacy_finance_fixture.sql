-- CI ONLY: reproduce the installed primary finance guard and relevant
-- legacy ledger columns from the operator-provided schema audit.
create table pitacco_private.food99_operational_finance (
 order_id uuid primary key,store_id uuid not null,request_id uuid not null,
 provider_order_id text not null,state text not null,
 operational_payment_patch jsonb
);
alter table pitacco_private.food99_operational_finance enable row level security;
revoke all on pitacco_private.food99_operational_finance from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_operational_finance_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;
revoke all on function pitacco_private.food99_operational_finance_guard() from public,anon,authenticated,service_role;
create trigger zz_food99_operational_finance_guard before insert or update on public.orders
 for each row when (new.source='99food') execute function pitacco_private.food99_operational_finance_guard();
