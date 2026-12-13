-- Staged production own-fleet journal. No schedule or public mutation API.
-- Installation keeps all logistics operations disabled independently.
begin;
alter table pitacco_private.food99_production_pilot
 add column if not exists own_logistics_enabled boolean not null default false;
create table if not exists pitacco_private.food99_production_own_journal(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 order_id uuid not null references pitacco_private.food99_production_admissions(order_id),
 delivery_id uuid not null references public.deliveries(id),
 courier_id uuid not null references public.couriers(id),
 actor_id uuid not null,
 action text not null check(action in ('dispatch','track','verify_code')),
 expected_status integer not null check(expected_status in (200,400,500)),
 state text not null default 'reserved' check(state in ('reserved','acknowledged','uncertain','review','invalid_code','committed')),
 provider_errno integer,
 provider_status integer,
 reserved_at timestamptz not null default clock_timestamp(),
 acknowledged_at timestamptz,
 resolved_at timestamptz,
 check((action='dispatch' and expected_status=200) or (action<>'dispatch' and expected_status in (400,500)))
);
create unique index if not exists food99_prod_own_one_unresolved
 on pitacco_private.food99_production_own_journal(order_id)
 where state in ('reserved','acknowledged','uncertain','review');
create unique index if not exists food99_prod_own_dispatch_once
 on pitacco_private.food99_production_own_journal(order_id)
 where action='dispatch';
alter table pitacco_private.food99_production_own_journal enable row level security;
revoke all on pitacco_private.food99_production_own_journal from public,anon,authenticated,service_role;

-- Shared order-row lock excludes merchant mutations during an unresolved
-- courier operation, including a concurrent merchant cancellation reservation.
create or replace function pitacco_private.food99_prod_own_merchant_guard()
returns trigger language plpgsql security invoker set search_path='' as $guard$
begin
 if new.state not in ('queued','reserved') then return new;end if;
 perform 1 from public.orders where id=new.order_id for update;
 if exists(select 1 from pitacco_private.food99_production_own_journal j
 where j.order_id=new.order_id and j.state in ('reserved','acknowledged','uncertain','review'))
 then raise exception '99FOOD_OWN_OPERATION_UNRESOLVED';end if;
 return new;
end $guard$;
drop trigger if exists food99_prod_own_merchant_guard on pitacco_private.food99_production_actions;
create trigger food99_prod_own_merchant_guard before insert or update of state
 on pitacco_private.food99_production_actions for each row
 execute function pitacco_private.food99_prod_own_merchant_guard();

-- Compatibility with the deployed sandbox Ready/400 hotfix. A Ready ACK
-- alone is never evidence of departure: require the exact physical audit
-- (or active departed batch) as well. Do not manufacture a dispatch journal.
create or replace function pitacco_private.food99_prod_ready_departed(
 p_delivery uuid,p_actor uuid
) returns boolean language sql stable security invoker set search_path='' as $compat$
 select exists(select 1 from public.deliveries d
 join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
 and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id'
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.active and c.fleet_type='propria'
 join pitacco_private.food99_production_actions j on j.order_id=o.id and j.store_id=o.store_id
 and j.action='ready' and j.state='committed' and j.provider_errno=0
 and j.provider_status in (400,500) and j.acknowledged_at is not null and j.committed_at is not null
 where d.id=p_delivery and d.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 and d.source='99food' and d.logistics_provider='loja' and d.status='retirada' and d.collected_at is not null
 and o.source='99food' and o.status='accepted' and o.preparation_status='ready'
 and o.receipt->>'environment'='production' and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb)
 and o.receipt->'test'='false'::jsonb and o.receipt->'is_test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'logistics'='loja'
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text
 and not exists(select 1 from pitacco_private.food99_production_own_journal x where x.order_id=o.id and x.action='dispatch')
 and ((d.batch_id is null and exists(select 1 from public.operation_audit x
 where x.store_id=d.store_id and x.order_id=o.id and x.actor=p_actor and x.action='courier_departed_single'
 and x.details->>'delivery'=d.id::text and x.details->>'courier'=d.courier_id::text))
 or (d.batch_id is not null and exists(select 1 from public.delivery_batches b
 where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
 and b.departed_at is not null and b.completed_at is null))))
$compat$;
revoke all on function pitacco_private.food99_prod_ready_departed(uuid,uuid) from public,anon,authenticated,service_role;

-- Trusted adapter must supply the authenticated courier actor, never a
-- browser-supplied authorization flag. Local departure evidence is separate
-- from Ready. This function returns no customer data or PIN.
create or replace function pitacco_private.food99_prod_own_eligible(
 p_delivery uuid,p_actor uuid,p_action text,p_expected integer
) returns boolean language plpgsql security invoker set search_path='' as $eligible$
declare o public.orders%rowtype; d public.deliveries%rowtype; active_return boolean;
begin
 if p_actor is null or p_action is null or p_action not in ('dispatch','track','verify_code')
 or p_expected is null or p_expected not in (200,400,500) then return false;end if;
 select * into d from public.deliveries where id=p_delivery;
 if not found then return false;end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id;
 if not found or o.store_id is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 or o.source is distinct from '99food' or d.source is distinct from '99food'
 or d.logistics_provider is distinct from 'loja' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'is_test' is distinct from 'false'::jsonb
 or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from o.store_id::text
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.delivery_code_verified_at is not null
 or d.requires_delivery_code is distinct from true
 or not exists(select 1 from pitacco_private.food99_production_admissions a
  where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
  and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from pitacco_private.food99_production_pilot p
  where p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled and p.own_logistics_enabled and o.created_at>=p.cutover_at)
 or not exists(select 1 from public.couriers c join auth.users u on u.id=c.user_id
  where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor
  and c.active and c.fleet_type='propria' and (u.banned_until is null or u.banned_until<=now()))
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 or exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.state<>'committed')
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
 and pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state'='paid'
 and pitacco_private.courier_payment_details(o.receipt,o.gross)->>'received_by_courier'='true'
 and o.receipt->'courier_collection'->>'courier_id'=d.courier_id::text;
end $eligible$;

create or replace function pitacco_private.food99_prod_own_reserve(
 p_delivery uuid,p_actor uuid,p_action text,p_expected integer
) returns uuid language plpgsql security invoker set search_path='' as $reserve$
declare d public.deliveries%rowtype; oid uuid; j uuid;
begin
 select order_id into oid from public.deliveries where id=p_delivery;
 if not found then return null;end if;
 perform 1 from public.orders where id=oid for update;
 select * into d from public.deliveries where id=p_delivery and order_id=oid for update;
 if not found or pitacco_private.food99_prod_own_eligible(p_delivery,p_actor,p_action,p_expected) is distinct from true then return null;end if;
 if p_action='track' and exists(select 1 from pitacco_private.food99_production_own_journal
 where order_id=oid and action='track' and reserved_at>clock_timestamp()-interval '15 seconds') then return null;end if;
 if p_action='verify_code' and (select count(*) from pitacco_private.food99_production_own_journal
 where order_id=oid and action='verify_code' and reserved_at>clock_timestamp()-interval '1 minute')>=5 then return null;end if;
 insert into pitacco_private.food99_production_own_journal(store_id,order_id,delivery_id,courier_id,actor_id,action,expected_status)
 values(d.store_id,oid,d.id,d.courier_id,p_actor,p_action,p_expected)
 on conflict do nothing returning id into j;
 return j;
end $reserve$;
create or replace function pitacco_private.food99_prod_own_can_send(
 p_id uuid,p_delivery uuid,p_actor uuid,p_action text,p_expected integer
) returns boolean language sql security invoker set search_path='' as $send$
 select exists(select 1 from pitacco_private.food99_production_own_journal j
 join public.deliveries d on d.id=j.delivery_id and d.order_id=j.order_id and d.courier_id=j.courier_id
 where j.id=p_id and j.delivery_id=p_delivery and j.actor_id=p_actor and j.action=p_action
 and j.expected_status=p_expected and j.state='reserved'
 and j.reserved_at>clock_timestamp()-interval '30 seconds'
 and pitacco_private.food99_prod_own_eligible(p_delivery,p_actor,p_action,p_expected))
$send$;
create or replace function pitacco_private.food99_prod_own_record(p_id uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $record$
begin
 if p_state is null or p_state not in ('acknowledged','uncertain','review')
 or (p_state='acknowledged' and p_errno is distinct from 0)
 or (p_state<>'acknowledged' and p_errno is not null) then return false;end if;
 update pitacco_private.food99_production_own_journal set state=p_state,provider_errno=p_errno,
 acknowledged_at=case when p_state='acknowledged' then clock_timestamp() end
 where id=p_id and state='reserved';
 return found;
end $record$;
-- Invalid PIN is a documented negative provider response plus unchanged
-- official status. No code, hash of code or raw payload is stored.
create or replace function pitacco_private.food99_prod_own_reject_code(p_id uuid,p_status integer,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $reject$
begin
 if p_errno is distinct from 12040 or p_status is null or p_status not in (400,500) then return false;end if;
 update pitacco_private.food99_production_own_journal set state='invalid_code',
 provider_errno=p_errno,provider_status=p_status,resolved_at=clock_timestamp()
 where id=p_id and state='reserved' and action='verify_code' and expected_status in (400,500);
 return found;
end $reject$;
create or replace function pitacco_private.food99_prod_own_commit_track(p_id uuid)
returns boolean language plpgsql security invoker set search_path='' as $track$
begin
 update pitacco_private.food99_production_own_journal set state='committed',resolved_at=clock_timestamp()
 where id=p_id and state='acknowledged' and action='track' and provider_errno=0;
 return found;
end $track$;
-- Dispatch confirmation changes only provider evidence, not physical custody.
-- Reconcile acknowledged POST even if a gate was subsequently turned off.
create or replace function pitacco_private.food99_prod_own_commit_dispatch(p_id uuid,p_delivery uuid,p_actor uuid,p_status integer,p_observed bigint)
returns boolean language plpgsql security invoker set search_path='' as $dispatch$
declare j pitacco_private.food99_production_own_journal%rowtype; o public.orders%rowtype; d public.deliveries%rowtype;
begin
 if p_status is null or p_status not in (400,500) or p_observed is null
 or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=j.order_id and store_id=j.store_id for update;
 if not found then return false;end if;
 select * into d from public.deliveries where id=j.delivery_id and order_id=o.id and store_id=o.store_id for update;
 if not found then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id for update;
 if j.action is distinct from 'dispatch' or j.delivery_id is distinct from p_delivery or j.actor_id is distinct from p_actor then return false;end if;
 if j.state='committed' then return j.provider_status is not distinct from p_status;end if;
 if j.state is distinct from 'acknowledged' or j.provider_errno is distinct from 0 or j.acknowledged_at is null
 or d.courier_id is distinct from j.courier_id or d.status is distinct from 'retirada' or d.collected_at is null
 or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or o.source is distinct from '99food' or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_status' is distinct from '200'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id')
 then return false;end if;
 update public.orders set receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_dispatch_confirmed_at',clock_timestamp()) where id=o.id;
 update pitacco_private.food99_production_own_journal set state='committed',provider_status=p_status,resolved_at=clock_timestamp() where id=j.id;
 return true;
end $dispatch$;
revoke all on function pitacco_private.food99_prod_own_commit_dispatch(uuid,uuid,uuid,integer,bigint) from public,anon,authenticated,service_role;

-- Positive PIN acknowledgement remains reserved until the canonical courier
-- completion transaction is integrated. No direct delivery completion here.
revoke all on function pitacco_private.food99_prod_own_merchant_guard(),
 pitacco_private.food99_prod_own_eligible(uuid,uuid,text,integer),
 pitacco_private.food99_prod_own_reserve(uuid,uuid,text,integer),
 pitacco_private.food99_prod_own_can_send(uuid,uuid,uuid,text,integer),
 pitacco_private.food99_prod_own_record(uuid,text,integer),
 pitacco_private.food99_prod_own_reject_code(uuid,integer,integer),
 pitacco_private.food99_prod_own_commit_track(uuid)
 from public,anon,authenticated,service_role;
commit;
