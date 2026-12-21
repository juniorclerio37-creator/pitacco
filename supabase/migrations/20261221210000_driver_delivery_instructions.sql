-- Provide instructions for current own deliveries without exposing the order receipt.
begin;
create or replace function public.pitacco_driver_delivery_instructions()
returns table(delivery_id uuid, notes text)
language sql stable security definer set search_path=''
as $$
 select d.id,
   case when nullif(pg_catalog.btrim(d.notes),'') is null then o.receipt->>'notes'
        when nullif(pg_catalog.btrim(o.receipt->>'notes'),'') is null
          or pg_catalog.btrim(d.notes)=pg_catalog.btrim(o.receipt->>'notes') then d.notes
        else d.notes || E'\n' || (o.receipt->>'notes') end
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id
 left join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 where (select auth.uid()) is not null
   and public.pitacco_courier_session_ready()
   and c.user_id=(select auth.uid()) and c.active=true
   and d.logistics_provider='loja'
   and d.status not in ('entregue','cancelada')
$$;
revoke all on function public.pitacco_driver_delivery_instructions() from public, anon;
grant execute on function public.pitacco_driver_delivery_instructions() to authenticated;
commit;
