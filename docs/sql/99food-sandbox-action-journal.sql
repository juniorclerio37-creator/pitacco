-- Staged, private worker journal for the 99Food sandbox. No browser RPC,
-- no credential storage, no production enrollment, no change to iFood.
-- Apply only after legacy filesystem journals have been reconciled.
begin;
create table if not exists pitacco_private.food99_action_journal (
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null, order_id uuid not null, request_id uuid not null,
 provider_order_id text not null check(provider_order_id ~ '^[1-9][0-9]{0,18}$'),
 action text not null check(action in ('confirm','ready','verify_code')),
 actor_id uuid not null,
 expected_status integer not null,
 state text not null default 'reserved' check(state in ('reserved','api_acknowledged','unconfirmed','rejected_or_uncertain','invalid_code','committed')),
 provider_errno integer, provider_status integer,
 created_at timestamptz not null default clock_timestamp(), acknowledged_at timestamptz, committed_at timestamptz,
 check(state<>'invalid_code' or (action='verify_code' and provider_errno is not distinct from 12040 and provider_status is not distinct from expected_status)),
 check((action='confirm' and expected_status=100) or (action='ready' and expected_status=200) or (action='verify_code' and expected_status in (400,500)))
);
create unique index if not exists food99_one_active_external_action on pitacco_private.food99_action_journal(store_id,provider_order_id,action) where state<>'invalid_code';
create unique index if not exists food99_one_active_local_action on pitacco_private.food99_action_journal(order_id,action) where state<>'invalid_code';
alter table pitacco_private.food99_action_journal enable row level security;
revoke all on pitacco_private.food99_action_journal from public,anon,authenticated,service_role;

-- The trusted worker validates the actual account, store, enrollment,
-- session, and provider detail before this call. This function is not exposed.
create or replace function pitacco_private.food99_reserve_action(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_actor uuid,p_action text,p_expected integer
) returns uuid language plpgsql security invoker set search_path='' as $$
declare o public.orders%rowtype; v uuid;
begin
 if p_actor is null or p_request is null or p_expected is null or p_external is null
 or p_action is null or p_action not in ('confirm','ready','verify_code') then
  raise exception '99FOOD_INVALID_ACTION';
 end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'external_order_id' is distinct from p_external
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected) then
  raise exception '99FOOD_SCOPE_MISMATCH';
 end if;
 if not ((p_action='confirm' and p_expected=100 and o.status='pending' and o.preparation_status='preparing')
 or (p_action='ready' and p_expected=200 and o.status='accepted' and o.preparation_status='preparing')
 or (p_action='verify_code' and p_expected in (400,500) and o.status='accepted' and o.preparation_status='ready')) then
  raise exception '99FOOD_STATE_BLOCKED';
 end if;
 if exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=p_order and j.state not in ('committed','invalid_code')) then
  return null;
 end if;
 if p_action='verify_code' and (select count(*) from pitacco_private.food99_action_journal j where j.store_id=p_store and j.provider_order_id=p_external and j.action='verify_code' and j.state='invalid_code')>=5 then
  raise exception '99FOOD_CODE_ATTEMPTS_EXHAUSTED';
 end if;
 insert into pitacco_private.food99_action_journal(store_id,order_id,request_id,provider_order_id,actor_id,action,expected_status)
 values(p_store,p_order,p_request,p_external,p_actor,p_action,p_expected)
 on conflict do nothing returning id into v;
 return v;
end $$;

create or replace function pitacco_private.food99_record_action(
 p_id uuid,p_state text,p_errno integer default null,p_status integer default null
) returns boolean language plpgsql security invoker set search_path='' as $$
begin
 if p_state is null or p_state not in ('api_acknowledged','unconfirmed','rejected_or_uncertain') then
  raise exception '99FOOD_INVALID_JOURNAL_STATE';
 end if;
 update pitacco_private.food99_action_journal
 set state=p_state,provider_errno=p_errno,provider_status=p_status,
 acknowledged_at=case when p_state='api_acknowledged' then clock_timestamp() else acknowledged_at end
 where id=p_id and (
 (state='reserved') or (state='api_acknowledged' and p_state='unconfirmed')
 ) and (p_state<>'api_acknowledged' or p_errno=0);
 return found;
end $$;

-- Dedicated rejection path. Only exact, freshly reconciled invalid-code evidence
-- releases the unique reservation; the rejected attempt remains auditable.
create or replace function pitacco_private.food99_record_invalid_code(p_id uuid,p_errno integer,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $invalid_code$
begin
 update pitacco_private.food99_action_journal set state='invalid_code',provider_errno=p_errno,provider_status=p_status
 where id=p_id and action='verify_code' and state='reserved'
 and p_errno=12040 and p_status in (400,500) and expected_status=p_status;
 return found;
end $invalid_code$;
revoke all on function pitacco_private.food99_record_invalid_code(uuid,integer,integer) from public,anon,authenticated,service_role;

-- The worker supplies a fresh, authenticated provider read after acknowledgement.
-- Verify-code completion is deliberately NOT implemented here: it must use
-- the existing courier payment/collection/arrival/completion contract.
create or replace function pitacco_private.food99_commit_preparation(p_id uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $$
declare j pitacco_private.food99_action_journal%rowtype; o public.orders%rowtype;
begin
 select * into j from pitacco_private.food99_action_journal where id=p_id;
 if not found then return false; end if;
 -- Keep lock ordering identical to reserve (order first, journal second).
 select * into o from public.orders where id=j.order_id and store_id=j.store_id for update;
 if not found then return false; end if;
 select * into j from pitacco_private.food99_action_journal where id=p_id for update;
 if j.state<>'api_acknowledged' or j.acknowledged_at is null or j.provider_errno is distinct from 0
 or o.source is distinct from '99food' or o.request_id is distinct from j.request_id
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'external_order_id' is distinct from j.provider_order_id
 or o.receipt->'provider_status' is distinct from to_jsonb(j.expected_status)
 or o.preparation_status is distinct from 'preparing' then return false; end if;
 if j.action='confirm' and p_status=200 and o.status='pending' then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
    receipt=receipt||jsonb_build_object('provider_status',200,'provider_accept_confirmed_at',clock_timestamp()) where id=o.id;
 elsif j.action='ready' and p_status in (400,500) and o.status='accepted'
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada')) then
  update public.orders set preparation_status='ready',
    receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_ready_confirmed_at',clock_timestamp()) where id=o.id;
 else return false;
 end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(j.store_id,o.id,j.actor_id,'99food_sandbox_'||j.action,jsonb_build_object('journal_id',j.id,'provider_status',p_status));
 update pitacco_private.food99_action_journal set state='committed',provider_status=p_status,committed_at=clock_timestamp() where id=j.id;
 return true;
end $$;
revoke all on function pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer),
 pitacco_private.food99_record_action(uuid,text,integer,integer),
 pitacco_private.food99_commit_preparation(uuid,integer) from public,anon,authenticated,service_role;
commit;
