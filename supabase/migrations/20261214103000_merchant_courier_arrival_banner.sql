-- Merchant-facing read only. No arrival, collection or departure mutation.
begin;
create or replace function public.pitacco_merchant_courier_store_arrivals(p_store uuid)
returns table(order_id uuid,delivery_id uuid,courier_id uuid,arrived_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.is_store_manager(p_store) is not true then
  raise exception 'Sem acesso a esta loja' using errcode='42501';
 end if;
 return query
 select o.id,d.id,d.courier_id,coalesce(a.arrived_at,shared.t)
 from public.orders o
 join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
 join public.couriers c on c.id=d.courier_id and c.active
 left join public.delivery_batches b on b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
 left join pitacco_private.courier_store_arrivals a on a.delivery_id=d.id and a.courier_id=d.courier_id
 left join lateral (
  select min(sa.arrived_at) as t
  from public.deliveries sibling
  join pitacco_private.courier_store_arrivals sa on sa.delivery_id=sibling.id and sa.courier_id=sibling.courier_id
  where sibling.batch_id=b.id and sibling.store_id=b.store_id and sibling.courier_id=b.courier_id
  and sibling.status in ('atribuida','aceita') and sibling.logistics_provider='loja'
 ) shared on true
 where o.store_id=p_store and o.status='accepted'
 and o.preparation_status in ('preparing','ready') and d.logistics_provider='loja'
 and d.status in ('atribuida','aceita')
 and (d.batch_id is null or (b.id is not null and b.departed_at is null and b.completed_at is null))
 and coalesce(a.arrived_at,shared.t) is not null
 order by coalesce(a.arrived_at,shared.t),d.id limit 250;
end $f$;
revoke all on function public.pitacco_merchant_courier_store_arrivals(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_courier_store_arrivals(uuid) to authenticated;
commit;
