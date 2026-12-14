-- Candidate only; install after the private operational admission journal.
-- Keep existing native financial validation for legacy orders. Only an
-- authenticated, journal-linked operational admission is an alternative
-- for terminal native completion. No accounting function is relaxed.
begin;
create or replace function pitacco_private.food99_native_completion_eligible(
 p_order uuid,p_store uuid,p_request uuid,p_receipt jsonb
) returns boolean language sql stable security invoker set search_path='' as $eligible$
 select coalesce(
 (p_receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p_receipt) is not null)
 or (
 p_store='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 and p_receipt->>'source'='99food' and p_receipt->>'environment'='production'
 and p_receipt->>'logistics'='marketplace'
 and p_receipt->>'provider_app_id'='5764607618813790295'
 and p_receipt->>'provider_shop_id'='5764608224175853542'
 and p_receipt->>'provider_app_shop_id'=p_store::text
 and p_receipt->'is_test'='false'::jsonb and p_receipt->'test'='false'::jsonb
 and p_receipt->'provider_sandbox'='false'::jsonb
 and p_receipt->>'provider_finance_state'='unreconciled'
 and p_receipt->'provider_operational_verified'='true'::jsonb
 and exists(
  select 1 from pitacco_private.food99_operational_finance f
  join pitacco_private.food99_production_admissions a
   on a.order_id=f.order_id and a.store_id=f.store_id and a.request_id=f.request_id
   and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
  join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
  where f.order_id=p_order and f.store_id=p_store and f.request_id=p_request
  and f.provider_order_id=p_receipt->>'external_order_id' and f.state='unreconciled'
  and o.source='99food' and o.gross is null and o.fees is null
  and o.receipt is not distinct from p_receipt
 )),false)
$eligible$;
revoke all on function pitacco_private.food99_native_completion_eligible(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;

-- Modify exactly two audited call sites, retaining all existing checks on
-- scope, freshness, cancellation, local deliveries and official status.
do $patch$
declare d text; old text; replacement text; target regprocedure; hits integer;
begin
 target:='pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint)'::regprocedure;
 select pg_get_functiondef(target) into strict d;
 old:='pitacco_private.food99_native_financial_basis(p.receipt) is not null';
 replacement:='pitacco_private.food99_native_completion_eligible(p.id,p.store_id,p.request_id,p.receipt)';
 if strpos(d,replacement)=0 then
  hits:=(length(d)-length(replace(d,old,'')))/length(old);
  if hits<>1 or strpos(d,'provider_native_completion_confirmed_at')=0 then raise exception 'NATIVE_COMPLETION_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end if;
 target:='pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)'::regprocedure;
 select pg_get_functiondef(target) into strict d;
 old:='pitacco_private.food99_native_financial_basis(receipt) is not null';
 replacement:='pitacco_private.food99_native_completion_eligible(id,store_id,request_id,receipt)';
 if strpos(d,replacement)=0 then
  hits:=(length(d)-length(replace(d,old,'')))/length(old);
  if hits<>1 or strpos(d,'if p_status=600 and exists(')=0 then raise exception 'NATIVE_PARTNER_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end if;
end $patch$;
commit;
