-- Local arrival evidence only. No 99Food API mutation or proof of remote arrival.
begin;
create table pitacco_private.courier_store_arrivals (
 delivery_id uuid primary key references public.deliveries(id) on delete cascade,
 courier_id uuid not null references public.couriers(id),
 arrived_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.courier_store_arrivals enable row level security;
revoke all on pitacco_private.courier_store_arrivals from public,anon,authenticated,service_role;

create function pitacco_private.reset_courier_store_arrival()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if old.courier_id is distinct from new.courier_id
 or old.store_id is distinct from new.store_id
 or old.order_id is distinct from new.order_id then
  delete from pitacco_private.courier_store_arrivals where delivery_id=new.id;
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.reset_courier_store_arrival() from public,anon,authenticated,service_role;
create trigger reset_courier_store_arrival after update of courier_id,store_id,order_id on public.deliveries
for each row execute function pitacco_private.reset_courier_store_arrival();

create function public.pitacco_driver_store_arrive(p_delivery uuid)
returns timestamptz language plpgsql security definer set search_path='' as $f$
declare d public.deliveries%rowtype; t timestamptz;
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 select src.* into d from public.deliveries src
 join public.couriers c on c.id=src.courier_id and c.user_id=(select auth.uid()) and c.active
 and (c.store_id=src.store_id or public.pitacco_courier_test_access(c.id,src.store_id))
 where src.id=p_delivery and src.source='99food' and src.logistics_provider='loja'
 for update of src;
 if not found then raise exception 'Entrega não atribuída a este entregador' using errcode='42501';end if;
 if d.status not in ('atribuida','aceita') or d.collected_at is not null then
  raise exception 'Chegada à loja indisponível nesta etapa' using errcode='22023';
 end if;
 select arrived_at into t from pitacco_private.courier_store_arrivals
 where delivery_id=d.id and courier_id=d.courier_id;
 if found then return t;end if;
 insert into pitacco_private.courier_store_arrivals(delivery_id,courier_id)
 values(d.id,d.courier_id) returning arrived_at into t;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(d.store_id,d.order_id,(select auth.uid()),'courier_store_arrived',
 pg_catalog.jsonb_build_object('delivery',d.id,'courier',d.courier_id,'arrived_at',t,'scope','local'));
 return t;
end $f$;
revoke all on function public.pitacco_driver_store_arrive(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrive(uuid) to authenticated;

create function public.pitacco_driver_store_arrival_snapshot()
returns table(delivery_id uuid, arrived_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return query select a.delivery_id,a.arrived_at from pitacco_private.courier_store_arrivals a
 join public.deliveries d on d.id=a.delivery_id and d.courier_id=a.courier_id
 join public.couriers c on c.id=d.courier_id and c.user_id=(select auth.uid()) and c.active
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 where d.source='99food' and d.logistics_provider='loja'
 and d.status in ('atribuida','aceita','retirada');
end $f$;
revoke all on function public.pitacco_driver_store_arrival_snapshot() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrival_snapshot() to authenticated;
commit;
