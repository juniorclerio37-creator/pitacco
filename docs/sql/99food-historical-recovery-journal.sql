-- Private completed-order recovery journal. Does not create an operational
-- order, delivery, print job, receivable, stock movement or commission.
begin;
create table if not exists pitacco_private.food99_historical_recovery(
 store_id uuid not null references public.stores(id),
 provider_order_id text not null check(provider_order_id ~ '^[1-9][0-9]{0,18}$'),
 request_id uuid not null unique,
 event_digest text not null unique check(event_digest ~ '^[a-f0-9]{64}$'),
 event_timestamp bigint not null,
 evidence jsonb not null,
 captured_at timestamptz not null default clock_timestamp(),
 state text not null default 'captured' check(state in ('captured','posted')),
 posted_order_id uuid unique references public.orders(id),
 primary key(store_id,provider_order_id),
 check((state='posted')=(posted_order_id is not null))
);
alter table pitacco_private.food99_historical_recovery enable row level security;
revoke all on pitacco_private.food99_historical_recovery from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_capture_historical(p_evidence jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare s uuid; oid text; req uuid; digest text; ts bigint; observed bigint;
 old pitacco_private.food99_historical_recovery%rowtype;
begin
 if jsonb_typeof(p_evidence) is distinct from 'object'
 or p_evidence->>'store_id' is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'
 or p_evidence->'provider_status' is distinct from '600'::jsonb
 or p_evidence->'historical_only' is distinct from 'true'::jsonb
 or p_evidence->'reopen_allowed' is distinct from 'false'::jsonb
 or p_evidence->'print_allowed' is distinct from 'false'::jsonb
 or p_evidence->'courier_assignment_allowed' is distinct from 'false'::jsonb
 or p_evidence->'collection_authorized' is distinct from 'false'::jsonb
 or p_evidence->'accounting_authorized' is distinct from 'false'::jsonb
 or p_evidence->'database_write_allowed' is distinct from 'false'::jsonb
 or p_evidence->>'merchant_settlement_cents' is not null
 or coalesce(p_evidence->>'provider_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_evidence->>'event_digest','') !~ '^[a-f0-9]{64}$'
 or coalesce(p_evidence->>'event_timestamp','') !~ '^[0-9]{10}$'
 or coalesce(p_evidence->>'observed_epoch','') !~ '^[0-9]{10}$'
 or coalesce(p_evidence->>'mode','') not in ('own','platform','pickup')
 or coalesce(p_evidence->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or jsonb_typeof(p_evidence->'original_finance_cents') is distinct from 'object'
 or jsonb_typeof(p_evidence->'final_finance_cents') is distinct from 'object'
 or jsonb_typeof(p_evidence->'original_items') is distinct from 'array'
 or jsonb_typeof(p_evidence->'final_items') is distinct from 'array'
 then raise exception '99FOOD_HISTORY_INVALID';end if;
 if pg_column_size(p_evidence)>1048576 then raise exception '99FOOD_HISTORY_SIZE';end if;
 s:=(p_evidence->>'store_id')::uuid;oid:=p_evidence->>'provider_order_id';
 req:=(p_evidence->>'request_id')::uuid;digest:=p_evidence->>'event_digest';
 ts:=(p_evidence->>'event_timestamp')::bigint;observed:=(p_evidence->>'observed_epoch')::bigint;
 if req is null or oid::numeric>9223372036854775807 or observed<extract(epoch from clock_timestamp())-90
 or observed>extract(epoch from clock_timestamp())+5 or ts>observed+30 or ts<observed-86400
 then raise exception '99FOOD_HISTORY_FRESHNESS';end if;
 if not exists(select 1 from pitacco_private.food99_production_pilot
 where store_id=s and enabled and ts>=extract(epoch from cutover_at))
 then raise exception '99FOOD_HISTORY_PILOT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 if exists(select 1 from pitacco_private.food99_production_admissions
 where store_id=s and (provider_order_id=oid or request_id=req))
 or exists(select 1 from public.orders where store_id=s and
 (request_id=req or (source='99food' and receipt->>'external_order_id'=oid)))
 then return jsonb_build_object('status','already_order');end if;
 select * into old from pitacco_private.food99_historical_recovery where store_id=s and provider_order_id=oid;
 if found then
  if old.request_id is distinct from req or old.event_digest is distinct from digest
  then raise exception '99FOOD_HISTORY_IDENTITY_CONFLICT';end if;
  return jsonb_build_object('status','already_captured');
 end if;
 insert into pitacco_private.food99_historical_recovery(store_id,provider_order_id,request_id,event_digest,event_timestamp,evidence)
 values(s,oid,req,digest,ts,p_evidence);
 return jsonb_build_object('status','captured');
end $fn$;
revoke all on function pitacco_private.food99_capture_historical(jsonb) from public,anon,authenticated,service_role;
commit;
