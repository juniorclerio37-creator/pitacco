-- Isolated, explicitly enrolled single-order experiment. No automatic enrollment.
-- Only native Food documented updateCourierInfo/updateCourierTrack, no invented
-- arrival parameter and no local order status changes. GPS experiment is separate.
begin;
create table pitacco_private.food99_arrival_probe_enrollment(
 order_id uuid primary key references public.orders(id),
 store_id uuid not null references public.stores(id),
 pickup_eta timestamptz not null, -- actual operational estimate supplied by operator
 enabled boolean not null default false,
 allow_predeparture_gps boolean not null default false,
 expires_at timestamptz not null
);
create table pitacco_private.food99_arrival_probe_attempts(
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references pitacco_private.food99_arrival_probe_enrollment(order_id),
 delivery_id uuid not null references public.deliveries(id),
 courier_id uuid not null references public.couriers(id),
 phase text not null check(phase in ('allocation','store_arrival','customer_arrival')),
 method text not null check(method in ('info','pretrack')),
 before_status integer not null check(before_status in (200,400,500)),
 after_status integer,
 provider_errno integer,
 state text not null default 'reserved' check(state in ('reserved','observed','uncertain','rejected')),
 created_at timestamptz not null default clock_timestamp(),
 resolved_at timestamptz,
 unique(order_id,delivery_id,courier_id,phase,method)
);
alter table pitacco_private.food99_arrival_probe_enrollment enable row level security;
alter table pitacco_private.food99_arrival_probe_attempts enable row level security;
revoke all on pitacco_private.food99_arrival_probe_enrollment,pitacco_private.food99_arrival_probe_attempts from public,anon,authenticated,service_role;

create function pitacco_private.food99_arrival_probe_candidate(p_store uuid,p_method text,p_delivery uuid default null)
returns jsonb language sql stable security invoker set search_path='' as $candidate$
 select jsonb_build_object(
 'probePhase',stage.phase,'probeAuthorized',true,'courierStoreAuthorized',true,
 'dispatchConfirmed',stage.phase='customer_arrival',
 'infoConfirmed',prior.state='observed' and prior.provider_errno=0,
 'gpsCourierId',pos.courier_id,
 'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object('provider_sandbox',true,'is_test',true,'test',true,'environment','sandbox','logistics','loja','external_order_id',o.receipt->>'external_order_id','provider_status',o.receipt->'provider_status')),
 'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at,'arrived_at',d.arrived_at),
 'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type,'name',c.name,'phone',c.phone),
 'limit_time',jsonb_build_object('pickup_time',floor(extract(epoch from coalesce(d.collected_at,e.pickup_eta)))::bigint,'delivery_time',floor(extract(epoch from d.deliver_by))::bigint),
 'coordinate',case when p_method='pretrack' then jsonb_build_object('latitude',pos.latitude,'longitude',pos.longitude,'timestamp',floor(extract(epoch from pos.observed_at))::bigint) else null end)
 from pitacco_private.food99_arrival_probe_enrollment e
 join public.orders o on o.id=e.order_id and o.store_id=e.store_id
 join pitacco_private.food99_departure_pilots p on p.store_id=e.store_id and p.enabled and o.created_at>=p.cutover_at
 join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
 join public.couriers c on c.id=d.courier_id and c.active and c.fleet_type='propria' and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 join auth.users u on u.id=c.user_id and (u.banned_until is null or u.banned_until<=now())
 cross join lateral (select case
 when d.status='atribuida' and d.collected_at is null then 'allocation'
 when d.status='aceita' and d.collected_at is not null then 'store_arrival'
 when d.status='retirada' and d.arrived_at is not null then 'customer_arrival' end as phase) stage
 left join public.courier_positions pos on p_method='pretrack' and pos.courier_id=c.id
 left join pitacco_private.food99_arrival_probe_attempts prior on prior.order_id=o.id and prior.delivery_id=d.id and prior.courier_id=c.id and prior.phase=stage.phase and prior.method='info'
 where e.store_id=p_store and e.enabled and e.expires_at>clock_timestamp() and (p_delivery is null or d.id=p_delivery)
 and o.source='99food' and o.status='accepted' and o.preparation_status='ready'
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->>'environment'='sandbox' and o.receipt->>'logistics'='loja'
 and d.source='99food' and d.logistics_provider='loja' and d.delivery_code_verified_at is null
 and d.deliver_by is not null and d.deliver_by>=coalesce(d.collected_at,e.pickup_eta)
 and d.deliver_by<=clock_timestamp()+interval '24 hours'
 and ((stage.phase in ('allocation','store_arrival') and pitacco_private.food99_has_local_ready(e.store_id,o.id)
 and not exists(select 1 from pitacco_private.food99_departure_intents i where i.order_id=o.id))
 or (stage.phase='customer_arrival' and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb)
 and exists(select 1 from pitacco_private.food99_departure_intents i join pitacco_private.food99_action_journal j on j.id=i.journal_id and j.order_id=o.id and j.store_id=o.store_id and j.action='dispatch' and j.state='committed' and j.provider_status in (400,500)
 where i.order_id=o.id and i.delivery_id=d.id and i.courier_id=c.id and i.state='confirmed')))
 and (p_method='info' or (p_method='pretrack' and e.allow_predeparture_gps and stage.phase='store_arrival' and prior.state='observed' and prior.provider_errno=0 and prior.after_status=200
 and pos.observed_at>=d.collected_at and pos.observed_at between clock_timestamp()-interval '60 seconds' and clock_timestamp()+interval '5 seconds'
 and pos.accuracy_m between 0 and 100 and pitacco_private.group_geo_valid(pos.latitude,pos.longitude)))
 and not exists(select 1 from pitacco_private.food99_arrival_probe_attempts a where a.order_id=o.id and a.delivery_id=d.id and a.courier_id=c.id and a.phase=stage.phase and a.method=p_method)
 and not exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.action='cancel' and q.state in ('queued','claimed','review'))
 and not exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.state not in ('committed','invalid_code','superseded_cancelled'))
 and pitacco_private.control_store_order_gate(e.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(e.store_id)->>'plan_access'='ready'
 order by e.expires_at,o.id limit 1;
$candidate$;

-- Worker rechecks exact phase/courier and encrypted credential cache before
-- recording a single attempt. No retry of a reserved or ambiguous attempt.
create function pitacco_private.food99_claim_arrival_probe(p_store uuid,p_delivery uuid,p_courier uuid,p_phase text,p_method text,p_before integer,p_fingerprint text,p_expiration bigint,p_sample bigint default null)
returns uuid language plpgsql security invoker set search_path='' as $claim$
declare s jsonb; oid uuid; v uuid;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid or not pg_try_advisory_xact_lock(995600,353) then return null;end if;
 if not exists(select 1 from pitacco_99food_sandbox.token_cache t join pitacco_99food_sandbox.account a using(store_id,revision)
 where t.store_id=p_store and a.enabled and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453' and a.app_shop_id='10001' and a.revision=3
 and md5(t.token_cipher)=p_fingerprint and t.expiration_raw=p_expiration and t.expiration_raw>extract(epoch from clock_timestamp())+30
 and exists(select 1 from pitacco_99food_sandbox.enrollment e where e.store_id=p_store)
 and not exists(select 1 from pitacco_99food_sandbox.token_gate g where g.app_id=a.app_id and g.reserved_until>clock_timestamp()
 and not coalesce(g.operation in ('get','refresh') and g.reserved_until=t.upkeep_confirmed_lease and t.upkeep_confirmed_at is not null and t.updated_at=t.upkeep_confirmed_at,false))) then return null;end if;
 select order_id into oid from public.deliveries where id=p_delivery and store_id=p_store;
 if not found then return null;end if;
 perform 1 from public.orders where id=oid and store_id=p_store for update;
 if not found then return null;end if;
 s:=pitacco_private.food99_arrival_probe_candidate(p_store,p_method,p_delivery);
 if s is null or s->>'probePhase' is distinct from p_phase or s->'courier'->>'id' is distinct from p_courier::text
 or (p_phase in ('allocation','store_arrival') and p_before is distinct from 200)
 or (p_phase='customer_arrival' and (p_before is null or p_before not in (400,500)))
 or (p_method='pretrack' and s->'coordinate'->>'timestamp' is distinct from p_sample::text)
 then return null;end if;
 insert into pitacco_private.food99_arrival_probe_attempts(order_id,delivery_id,courier_id,phase,method,before_status)
 values(oid,p_delivery,p_courier,p_phase,p_method,p_before) on conflict do nothing returning id into v;
 return v;
end $claim$;

create function pitacco_private.food99_record_arrival_probe(p_id uuid,p_state text,p_errno integer,p_after integer)
returns boolean language plpgsql security invoker set search_path='' as $record$
begin
 if p_state not in ('observed','uncertain','rejected') or (p_state='observed' and (p_errno is distinct from 0 or p_after is null)) then return false;end if;
 update pitacco_private.food99_arrival_probe_attempts set state=p_state,provider_errno=p_errno,after_status=p_after,resolved_at=clock_timestamp()
 where id=p_id and state='reserved';
 return found;
end $record$;
revoke all on function pitacco_private.food99_arrival_probe_candidate(uuid,text,uuid),pitacco_private.food99_claim_arrival_probe(uuid,uuid,uuid,text,text,integer,text,bigint,bigint),pitacco_private.food99_record_arrival_probe(uuid,text,integer,integer) from public,anon,authenticated,service_role;

-- During the explicit no-GPS arrival experiment, prioritize the actual
-- button event before any new tracking sample is transmitted for this order.
-- Once the observation is recorded, ordinary tracking can resume.
do $tracking$
declare f text; a text;
begin
 f:=pg_get_functiondef('pitacco_private.food99_tracking_candidate(uuid,uuid)'::regprocedure);
 a:=$a$and not exists(select 1 from pitacco_private.food99_preparation_requests q$a$;
 if length(f)-length(replace(f,a,''))<>length(a) then raise exception '99FOOD_TRACKING_REVISION_MISMATCH';end if;
 execute replace(f,a,$p$and not exists(
  select 1 from pitacco_private.food99_arrival_probe_enrollment e
  where e.order_id=o.id and e.store_id=o.store_id and e.enabled and e.expires_at>clock_timestamp()
  and d.arrived_at is not null and not exists(
   select 1 from pitacco_private.food99_arrival_probe_attempts a
   where a.order_id=o.id and a.delivery_id=d.id and a.courier_id=c.id
   and a.phase='customer_arrival' and a.method='info' and a.state in ('observed','rejected','uncertain')
  )
 )
 $p$||a);
end $tracking$;
commit;
