-- Staged, disabled by default. No historical backfill or provider call.
-- An authenticated courier departure audit, written in the same transaction
-- as the existing individual/grouped departure RPC, creates one durable intent.
-- Readiness, merchant cancellation and the shared external-action reservation
-- must be integrated before enabling this pilot.
begin;
create table if not exists pitacco_private.food99_departure_pilots(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz,
 check(not enabled or cutover_at is not null)
);
create table if not exists pitacco_private.food99_departure_intents(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 order_id uuid not null unique references public.orders(id),
 delivery_id uuid not null unique references public.deliveries(id),
 courier_id uuid not null references public.couriers(id),
 actor_id uuid not null,
 request_id uuid not null,
 external_order_id text not null check(external_order_id ~ '^[1-9][0-9]{0,18}$'),
 state text not null default 'queued' check(state in ('queued','claimed','review','confirmed','cancelled')),
 created_at timestamptz not null default clock_timestamp(),
 claimed_at timestamptz,
 resolved_at timestamptz,
 unique(store_id,external_order_id)
);
alter table pitacco_private.food99_departure_pilots enable row level security;
alter table pitacco_private.food99_departure_intents enable row level security;
revoke all on pitacco_private.food99_departure_pilots,pitacco_private.food99_departure_intents from public,anon,authenticated,service_role;

-- No browser-callable enqueue endpoint. The audit event must come from the
-- existing authorized courier departure flow, not ready/assign/collect.
create or replace function pitacco_private.food99_capture_departure()
returns trigger language plpgsql security definer set search_path='' as $capture$
begin
 if new.action not in ('courier_departed_single','route_departed') then return new;end if;
 if not exists(select 1 from pitacco_private.food99_departure_pilots p where p.store_id=new.store_id and p.enabled) then return new;end if;
 if auth.uid() is null or new.actor is distinct from auth.uid() or public.pitacco_courier_session_ready() is distinct from true then return new;end if;
 insert into pitacco_private.food99_departure_intents(store_id,order_id,delivery_id,courier_id,actor_id,request_id,external_order_id)
 select o.store_id,o.id,d.id,c.id,new.actor,o.request_id,o.receipt->>'external_order_id'
 from public.deliveries d
 join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 join public.couriers c on c.id=d.courier_id and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id)) and c.active and c.fleet_type='propria' and c.user_id=new.actor
 join pitacco_private.food99_departure_pilots p on p.store_id=o.store_id and p.enabled and o.created_at>=p.cutover_at
 where d.store_id=new.store_id and d.source='99food' and d.logistics_provider='loja' and d.status='retirada' and d.collected_at is not null
 and o.source='99food' and o.status='accepted' and o.preparation_status='ready' and o.request_id is not null
 and o.receipt->'provider_status'='200'::jsonb and o.receipt->'provider_sandbox'='true'::jsonb
 and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->>'environment'='sandbox' and o.receipt->>'logistics'='loja'
 and coalesce(o.receipt->>'external_order_id','') ~ '^[1-9][0-9]{0,18}$'
 and ((new.action='courier_departed_single' and d.batch_id is null and new.order_id=o.id
       and new.details->>'delivery'=d.id::text and new.details->>'courier'=c.id::text)
   or (new.action='route_departed' and exists(select 1 from public.delivery_batches b
       where b.id=d.batch_id and b.id::text=new.details->>'route'
       and b.store_id=d.store_id and b.courier_id=c.id and b.departed_at is not null and b.completed_at is null)))
 on conflict do nothing;
 return new;
end $capture$;
revoke all on function pitacco_private.food99_capture_departure() from public,anon,authenticated,service_role;
drop trigger if exists food99_capture_departure on public.operation_audit;
-- Before enabling, confirm the deployed audit table is not directly writable
-- by clients, and only the departure RPCs can emit these action names.
create trigger food99_capture_departure after insert on public.operation_audit
 for each row execute function pitacco_private.food99_capture_departure();
-- No worker claim function yet: activation is intentionally impossible
-- through any public RPC. Integration must revalidate the active courier,
-- commercial gate, token and shared journal before attempting dispatch.
commit;
