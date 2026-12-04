-- Staged private projection; no writer or live provider adapter is enabled here.
begin;
create table if not exists pitacco_private.integration_partner_order_card(
 order_id uuid primary key references public.orders(id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 provider text not null check(provider in ('99entrega','uber-direct','ifood-shipping','lalamove')),
 state text not null check(state in ('searching','courier_on_way','courier_arrived','reassigning','checking','in_delivery','delivered','attention','ready_for_requote')),
 vehicle text check(vehicle in ('moto','car','bike','van','utility','truck','walking')),
 assignment_id text check(length(assignment_id) between 1 and 128),
 driver_name text check(length(driver_name)<=100),
 driver_plate text check(length(driver_plate)<=20),
 pickup_eta_ms bigint,
 delivery_eta_ms bigint,
 overdue boolean not null default false,
 verified_at timestamptz not null,
 revision bigint not null default 1
);
alter table pitacco_private.integration_partner_order_card add column if not exists occurrence text check(occurrence in ('delivery_issue','return_checking','return_in_progress','return_reported'));
alter table pitacco_private.integration_partner_order_card enable row level security;
revoke all on pitacco_private.integration_partner_order_card from public,anon,authenticated,service_role;
-- Managers and staff with the canonical orders.view permission may read.
-- Sensitive contact, codes,
-- photos and tracking are excluded until dedicated authorization is available.
create or replace function public.pitacco_merchant_partner_delivery_cards(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not (coalesce(public.is_store_manager(p_store),false) or coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_orders is null or cardinality(p_orders)>100 then raise exception 'Consulta inválida' using errcode='22023';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('order_id',c.order_id,'snapshot',
 jsonb_strip_nulls(jsonb_build_object('verified',true,'provider',c.provider,'state',c.state,'vehicle',c.vehicle,'overdue',c.overdue,
 'occurrence',case when c.state='attention' then c.occurrence end,
 'assignmentId',case when c.state in ('courier_on_way','courier_arrived','in_delivery') then c.assignment_id end,
 'driver',case when c.state in ('courier_on_way','courier_arrived','in_delivery') and c.assignment_id is not null and c.verified_at>=now()-interval '5 minutes' then
 jsonb_strip_nulls(jsonb_build_object('assignmentVerified',true,'assignmentId',c.assignment_id,'name',c.driver_name,'plate',c.driver_plate,'pickupEta',c.pickup_eta_ms,'deliveryEta',c.delivery_eta_ms)) end))))
 from pitacco_private.integration_partner_order_card c join public.orders o on o.id=c.order_id and o.store_id=c.store_id
 where c.store_id=p_store and c.order_id=any(p_orders) and o.status='accepted' and c.verified_at>=now()-interval '5 minutes'),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_merchant_partner_delivery_cards(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_partner_delivery_cards(uuid,uuid[]) to authenticated;
commit;
