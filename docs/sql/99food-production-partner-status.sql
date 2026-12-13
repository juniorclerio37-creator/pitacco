-- Staged display-only persistence for native 99Food logistics.
-- Install after production admission/actions. No enabled pilot or API grants.
begin;
alter table pitacco_private.food99_production_pilot
 add column if not exists partner_status_enabled boolean not null default false;

create table if not exists pitacco_private.food99_production_partner_status(
 order_id uuid primary key references pitacco_private.food99_production_admissions(order_id),
 provider_timestamp bigint not null check(provider_timestamp>0),
 provider_delivery_status integer not null check(provider_delivery_status in (120,130,140,150,160,170,180,190)),
 provider_order_status integer not null check(provider_order_status in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)),
 state text not null check(state in ('courier_on_way','courier_arrived','in_delivery','customer_arrived','checking','attention','reassigning','delivered')),
 observed_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_production_partner_status enable row level security;
revoke all on pitacco_private.food99_production_partner_status from public,anon,authenticated,service_role;

-- Only a fresh official terminal read for a newly admitted native order
-- may complete the kitchen order. No local delivery or courier is fabricated.
create or replace function pitacco_private.food99_production_complete_native(
 p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=s and enabled and partner_status_enabled for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;
revoke all on function pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint) from public,anon,authenticated,service_role;

-- Trusted host only: caller verifies event integrity and reads official detail.
-- Order lock serializes snapshots; no orders, deliveries, payments or routes
-- are modified. The order must already have a reviewed production admission.
create or replace function pitacco_private.food99_production_record_partner(
 p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=s and enabled and partner_status_enabled for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=s::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and pitacco_private.food99_native_financial_basis(receipt) is not null) then
  if pitacco_private.food99_production_complete_native(p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;
revoke all on function pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint) from public,anon,authenticated,service_role;

-- Separate identity snapshot: its cursor is the authenticated delivery
-- event timestamp, not the terminal order timestamp. No customer data.
create table if not exists pitacco_private.food99_production_rider(
 order_id uuid primary key references pitacco_private.food99_production_admissions(order_id),
 event_at bigint not null check(event_at>0),
 rider_name text check(char_length(rider_name)<=160),
 rider_phone text check(char_length(rider_phone)<=32)
);
alter table pitacco_private.food99_production_rider enable row level security;
revoke all on pitacco_private.food99_production_rider from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_production_record_rider(
 p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint,p_name text,p_phone text
) returns text language plpgsql security invoker set search_path='' as $rider$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 oid uuid; cutoff timestamptz; previous pitacco_private.food99_production_rider%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18} Only active courier identity is returned to the authorized store manager;
-- no raw webhook, payment data or operational controls are exposed.
create or replace function public.pitacco_99food_partner_statuses(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $read$
begin
 if auth.uid() is null or p_store is null or public.is_store_manager(p_store) is not true then
  raise exception 'Loja indisponível' using errcode='42501';
 end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
  'order_id',x.order_id,'state',x.state,'provider_order_status',x.provider_order_status,
  'provider_delivery_status',x.provider_delivery_status,'observed_at',x.observed_at,
  'rider_name',case when x.provider_order_status in (100,200,400,500) and x.state not in ('reassigning','attention') and r.event_at=x.provider_timestamp and o.preparation_status is distinct from 'completed' and o.status in ('pending','accepted') then r.rider_name end,
  'rider_phone',case when x.provider_order_status in (100,200,400,500) and x.state not in ('reassigning','attention') and r.event_at=x.provider_timestamp and o.preparation_status is distinct from 'completed' and o.status in ('pending','accepted') then r.rider_phone end)
  order by x.order_id)
 from pitacco_private.food99_production_partner_status x
 left join pitacco_private.food99_production_rider r on r.order_id=x.order_id
 join pitacco_private.food99_production_admissions a on a.order_id=x.order_id
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 join pitacco_private.food99_production_pilot p on p.store_id=a.store_id and p.enabled and p.partner_status_enabled
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.created_at>=p.cutover_at and o.receipt->>'external_order_id'=a.provider_order_id
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $read$;
revoke all on function public.pitacco_99food_partner_statuses(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_partner_statuses(uuid,uuid[]) to authenticated;

commit;
 or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot where store_id=s and enabled and partner_status_enabled for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff and o.receipt->>'external_order_id'=p_external
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'provider_app_id'='5764607618813790295' and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=s::text for update of o;
 if not found then return 'not_admitted';end if;
 -- A terminal order never exposes an active contact. Reassignment clears it.
 if p_delivery=180 or p_status not in (100,200,400,500) then p_name:=null;p_phone:=null;end if;
 if p_name is not null and (char_length(p_name)>160 or p_name~'[[:cntrl:]]') then p_name:=null;end if;
 if p_phone is not null and p_phone!~'^\+?[0-9]{8,15} No courier PII,
-- raw webhook, payment data or operational controls are exposed.
create or replace function public.pitacco_99food_partner_statuses(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $read$
begin
 if auth.uid() is null or p_store is null or public.is_store_manager(p_store) is not true then
  raise exception 'Loja indisponível' using errcode='42501';
 end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
  'order_id',x.order_id,'state',x.state,'provider_order_status',x.provider_order_status,
  'provider_delivery_status',x.provider_delivery_status,'observed_at',x.observed_at)
  order by x.order_id)
 from pitacco_private.food99_production_partner_status x
 join pitacco_private.food99_production_admissions a on a.order_id=x.order_id
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 join pitacco_private.food99_production_pilot p on p.store_id=a.store_id and p.enabled and p.partner_status_enabled
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.created_at>=p.cutover_at and o.receipt->>'external_order_id'=a.provider_order_id
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $read$;
revoke all on function public.pitacco_99food_partner_statuses(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_partner_statuses(uuid,uuid[]) to authenticated;

commit;
 then p_phone:=null;end if;
 select * into previous from pitacco_private.food99_production_rider where order_id=oid;
 if found and previous.event_at>p_event then return 'stale';end if;
 if found and previous.event_at=p_event and p_status in (100,200,400,500) then
  if previous.rider_name is not distinct from p_name and previous.rider_phone is not distinct from p_phone then return 'duplicate';end if;
  -- Two different identities at the same timestamp: fail closed.
  p_name:=null;p_phone:=null;
 end if;
 insert into pitacco_private.food99_production_rider(order_id,event_at,rider_name,rider_phone)
 values(oid,p_event,p_name,p_phone)
 on conflict(order_id) do update set event_at=excluded.event_at,rider_name=excluded.rider_name,rider_phone=excluded.rider_phone;
 return 'advance';
end $rider$;
revoke all on function pitacco_private.food99_production_record_rider(text,uuid,bigint,integer,integer,bigint,text,text) from public,anon,authenticated,service_role;

-- Read-only, bounded projection for the merchant panel. No courier PII,
-- raw webhook, payment data or operational controls are exposed.
create or replace function public.pitacco_99food_partner_statuses(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $read$
begin
 if auth.uid() is null or p_store is null or public.is_store_manager(p_store) is not true then
  raise exception 'Loja indisponível' using errcode='42501';
 end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
  'order_id',x.order_id,'state',x.state,'provider_order_status',x.provider_order_status,
  'provider_delivery_status',x.provider_delivery_status,'observed_at',x.observed_at)
  order by x.order_id)
 from pitacco_private.food99_production_partner_status x
 join pitacco_private.food99_production_admissions a on a.order_id=x.order_id
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 join pitacco_private.food99_production_pilot p on p.store_id=a.store_id and p.enabled and p.partner_status_enabled
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.created_at>=p.cutover_at and o.receipt->>'external_order_id'=a.provider_order_id
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $read$;
revoke all on function public.pitacco_99food_partner_statuses(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_partner_statuses(uuid,uuid[]) to authenticated;

commit;
