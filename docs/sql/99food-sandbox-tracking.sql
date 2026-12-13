-- Staged GPS forwarding, own deliveries only. No location history or client RPC.
-- Reuse latest authenticated Android/PWA position and confirmed dispatch.
-- Keep only a sample timestamp; do not persist additional coordinate history.
begin;
create table if not exists pitacco_private.food99_tracking_cursor(
 delivery_id uuid primary key references public.deliveries(id),
 observed_epoch bigint not null,
 attempted_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_tracking_cursor enable row level security;
revoke all on pitacco_private.food99_tracking_cursor from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_tracking_candidate(p_store uuid,p_delivery uuid default null)
returns jsonb language sql stable security invoker set search_path='' as $candidate$
 select jsonb_build_object(
 'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'request_id',o.request_id,'source',o.source,'status',o.status,'preparation_status',o.preparation_status,
 'receipt',jsonb_build_object('provider_sandbox',true,'is_test',true,'test',true,'environment','sandbox','logistics','loja','external_order_id',i.external_order_id,'provider_status',o.receipt->'provider_status')),
 'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at),
 'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type),
 'courierStoreAuthorized',true,'departureAuthorized',true,'dispatchConfirmed',true,'gpsCourierId',c.id,
 'limit_time',jsonb_build_object('pickup_time',floor(extract(epoch from d.collected_at))::bigint,'delivery_time',floor(extract(epoch from d.deliver_by))::bigint),
 'arrivalProbe',coalesce(d.arrived_at is not null and pos.observed_at>=d.arrived_at,false),
 'coordinate',jsonb_build_object('latitude',pos.latitude,'longitude',pos.longitude,'timestamp',floor(extract(epoch from pos.observed_at))::bigint))
 from pitacco_private.food99_departure_intents i
 join pitacco_private.food99_departure_pilots p on p.store_id=i.store_id and p.enabled
 join pitacco_private.food99_action_journal j on j.id=i.journal_id and j.order_id=i.order_id and j.store_id=i.store_id
 and j.request_id=i.request_id and j.provider_order_id=i.external_order_id and j.action='dispatch' and j.state='committed' and j.provider_status in (400,500)
 join public.orders o on o.id=i.order_id and o.store_id=i.store_id and o.request_id=i.request_id and o.created_at>=p.cutover_at
 join public.deliveries d on d.id=i.delivery_id and d.order_id=o.id and d.store_id=o.store_id and d.courier_id=i.courier_id
 join public.couriers c on c.id=d.courier_id and c.user_id=i.actor_id and c.active and c.fleet_type='propria'
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 join auth.users u on u.id=c.user_id and (u.banned_until is null or u.banned_until<=now())
 join public.courier_positions pos on pos.courier_id=c.id
 left join pitacco_private.food99_tracking_cursor x on x.delivery_id=d.id
 where i.store_id=p_store and i.state='confirmed' and (p_delivery is null or i.delivery_id=p_delivery)
 and o.source='99food' and o.status='accepted' and o.preparation_status='ready'
 and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb)
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->>'environment'='sandbox' and o.receipt->>'logistics'='loja' and o.receipt->>'external_order_id'=i.external_order_id
 and d.source='99food' and d.logistics_provider='loja' and d.status='retirada' and d.collected_at is not null
 and d.deliver_by>=d.collected_at and d.delivery_code_verified_at is null
 and pos.observed_at between clock_timestamp()-interval '60 seconds' and clock_timestamp()+interval '5 seconds'
 and pos.accuracy_m between 0 and 100 and pitacco_private.group_geo_valid(pos.latitude,pos.longitude)
 and (x.delivery_id is null or (x.observed_epoch<floor(extract(epoch from pos.observed_at)) and x.attempted_at<=clock_timestamp()-interval '15 seconds'))
 and not exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.action='cancel' and q.state in ('queued','claimed','review'))
 and not exists(select 1 from pitacco_private.food99_action_journal z where z.order_id=o.id and z.state not in ('committed','invalid_code','superseded_cancelled'))
 and pitacco_private.control_store_order_gate(i.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(i.store_id)->>'plan_access'='ready'
 order by (d.arrived_at is not null and pos.observed_at>=d.arrived_at and (x.attempted_at is null or x.attempted_at<d.arrived_at)) desc,x.attempted_at nulls first,i.created_at,i.id limit 1;
$candidate$;

-- Revalidate the exact sample just before sending. If a newer GPS point
-- replaces it, let the next cycle use the newer point. Record an attempt
-- before transport so an uncertain response cannot replay stale coordinates.
create or replace function pitacco_private.food99_claim_tracking_sample(p_store uuid,p_delivery uuid,p_epoch bigint)
returns boolean language plpgsql security invoker set search_path='' as $claim$
declare s jsonb; n int; oid uuid;
begin
 select order_id into oid from public.deliveries where id=p_delivery and store_id=p_store;
 if not found then return false;end if;
 perform 1 from public.orders where id=oid and store_id=p_store for update;
 if not found then return false;end if;
 s:=pitacco_private.food99_tracking_candidate(p_store,p_delivery);
 if s is null or s->'coordinate'->>'timestamp' is distinct from p_epoch::text then return false;end if;
 insert into pitacco_private.food99_tracking_cursor as x(delivery_id,observed_epoch)
 values(p_delivery,p_epoch)
 on conflict(delivery_id) do update set observed_epoch=excluded.observed_epoch,attempted_at=clock_timestamp()
 where x.observed_epoch<excluded.observed_epoch and x.attempted_at<=clock_timestamp()-interval '15 seconds';
 get diagnostics n=row_count;
 return n=1;
end $claim$;
revoke all on function pitacco_private.food99_tracking_candidate(uuid,uuid),pitacco_private.food99_claim_tracking_sample(uuid,uuid,bigint)
 from public,anon,authenticated,service_role;
commit;
