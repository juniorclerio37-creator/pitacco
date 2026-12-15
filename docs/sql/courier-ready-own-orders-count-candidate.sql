-- #405: store-scoped aggregate only. No order/customer data exposed.
-- Apply after the existing own-return workflow; validate on isolated schema.
begin;
create or replace function public.pitacco_driver_ready_own_orders_count()
returns bigint language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return (
  select count(distinct o.id)
  from public.orders o
  join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
  where o.status='accepted' and o.preparation_status='ready'
  and coalesce(o.receipt->>'logistics','') not in ('retirada','pickup')
  and coalesce(o.receipt->>'fulfillment','') not in ('retirada','pickup')
  and d.logistics_provider='loja'
  and d.status in ('pendente','atribuida','aceita')
  and d.collected_at is null and d.capacity_released_at is null
  and coalesce(d.external_delivery_status,'') not in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
  and (d.batch_id is null or exists(select 1 from public.delivery_batches b
   where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
   and b.departed_at is null and b.completed_at is null))
  and not exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
  and not exists(select 1 from public.deliveries x where x.order_id=o.id and x.store_id=o.store_id
   and x.id<>d.id and (x.status='entregue' or (x.status<>'cancelada' and x.collected_at is not null)))
  and exists(select 1 from public.couriers c where c.user_id=(select auth.uid()) and c.active
   and c.fleet_type='propria' and (c.store_id=o.store_id or public.pitacco_courier_test_access(c.id,o.store_id)))
 );
end $f$;
revoke all on function public.pitacco_driver_ready_own_orders_count() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_ready_own_orders_count() to authenticated;
notify pgrst,'reload schema';
commit;
