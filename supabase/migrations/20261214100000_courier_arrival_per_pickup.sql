-- One store arrival per open pickup batch; never treat arrival as custody/departure.
begin;
create or replace function public.pitacco_driver_store_arrive(p_delivery uuid)
returns timestamptz language plpgsql security definer set search_path='' as $f$
declare d public.deliveries%rowtype; t timestamptz; s uuid; x public.deliveries%rowtype;
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 select store_id into s from public.deliveries where id=p_delivery;
 if s is null then raise exception 'Entrega inexistente'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text,13));
 select src.* into d from public.deliveries src
 join public.couriers c on c.id=src.courier_id and c.user_id=(select auth.uid()) and c.active
 and (c.store_id=src.store_id or public.pitacco_courier_test_access(c.id,src.store_id))
 where src.id=p_delivery and src.store_id=s and src.logistics_provider='loja'
 for update of src;
 if not found then raise exception 'Entrega não atribuída a este entregador' using errcode='42501';end if;
 if d.status not in ('atribuida','aceita') or d.collected_at is not null then
  raise exception 'Chegada à loja indisponível nesta etapa' using errcode='22023';
 end if;
 if d.batch_id is not null and not exists(select 1 from public.delivery_batches b
   where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
   and b.departed_at is null and b.completed_at is null) then
  raise exception 'Remessa já saiu da loja' using errcode='22023';
 end if;
 t:=pg_catalog.clock_timestamp();
 -- One explicit store arrival covers all uncollected orders in this pickup.
 -- No update of orders, deliveries, collected_at, departed_at or provider state.
 for x in select v.* from public.deliveries v
  where v.store_id=d.store_id and v.courier_id=d.courier_id and v.logistics_provider='loja'
  and (v.id=d.id or (d.batch_id is not null and v.batch_id=d.batch_id))
  and v.status in ('atribuida','aceita') and v.collected_at is null
  order by v.id for update
 loop
  insert into pitacco_private.courier_store_arrivals(delivery_id,courier_id,arrived_at)
  values(x.id,x.courier_id,t) on conflict(delivery_id) do nothing;
  if found then
   insert into public.operation_audit(store_id,order_id,actor,action,details)
   values(x.store_id,x.order_id,(select auth.uid()),'courier_store_arrived',
    pg_catalog.jsonb_build_object('delivery',x.id,'courier',x.courier_id,'arrived_at',t,'scope','local','batch',x.batch_id));
  end if;
 end loop;
 select arrived_at into t from pitacco_private.courier_store_arrivals
 where delivery_id=d.id and courier_id=d.courier_id;
 return t;end if;
 insert into pitacco_private.courier_store_arrivals(delivery_id,courier_id)
 values(d.id,d.courier_id) returning arrived_at into t;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(d.store_id,d.order_id,(select auth.uid()),'courier_store_arrived',
 pg_catalog.jsonb_build_object('delivery',d.id,'courier',d.courier_id,'arrived_at',t,'scope','local'));
 return t;
end $f$;
revoke all on function public.pitacco_driver_store_arrive(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrive(uuid) to authenticated;

create or replace function public.pitacco_driver_store_arrival_snapshot()
returns table(delivery_id uuid, arrived_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 -- Newly assigned stops in the same open batch inherit physical store arrival,
 -- never another courier/store or departed batch.
 return query
 select d.id,coalesce(a.arrived_at,shared.t)
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.user_id=(select auth.uid()) and c.active
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 left join pitacco_private.courier_store_arrivals a on a.delivery_id=d.id and a.courier_id=d.courier_id
 left join lateral (
  select min(sa.arrived_at) as t
  from public.delivery_batches b
  join public.deliveries sibling on sibling.batch_id=b.id and sibling.courier_id=b.courier_id and sibling.store_id=b.store_id
  join pitacco_private.courier_store_arrivals sa on sa.delivery_id=sibling.id and sa.courier_id=sibling.courier_id
  where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
  and b.departed_at is null and b.completed_at is null
  and sibling.status in ('atribuida','aceita') and sibling.logistics_provider='loja'
 ) shared on true
 where d.logistics_provider='loja' and d.status in ('atribuida','aceita','retirada')
 and coalesce(a.arrived_at,shared.t) is not null;
end $f$;
revoke all on function public.pitacco_driver_store_arrival_snapshot() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrival_snapshot() to authenticated;
create or replace function pitacco_private.reset_courier_store_arrival()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if old.courier_id is distinct from new.courier_id
 or old.store_id is distinct from new.store_id
 or old.order_id is distinct from new.order_id
 or old.batch_id is distinct from new.batch_id then
  delete from pitacco_private.courier_store_arrivals where delivery_id=new.id;
 end if;
 return new;
end $f$;
drop trigger if exists reset_courier_store_arrival on public.deliveries;
create trigger reset_courier_store_arrival after update of courier_id,store_id,order_id,batch_id on public.deliveries
for each row execute function pitacco_private.reset_courier_store_arrival();
revoke all on function pitacco_private.reset_courier_store_arrival() from public,anon,authenticated,service_role;
commit;
