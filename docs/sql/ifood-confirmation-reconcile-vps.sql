-- Production VPS, after backup and isolated rehearsal. No order data migration.
-- A confirmed iFood PIN may race a signed CONCLUDED webhook. Keep existing
-- authorization and transition guards, and make the result idempotent.
begin;
do $patch$
declare f text;
 anchor text:=$old$ if p_action='verify' and p_success and d.status='retirada' then$old$;
 addition text:=$new$ -- A valid official API response can race the official CONCLUDED webhook.
 if p_action='verify' and p_success and d.status='entregue' and exists(
    select 1 from public.orders o where o.id=d.order_id and o.store_id=d.store_id
      and o.source='ifood' and o.receipt->>'ifood_status'='CONCLUDED'
 ) then
  if d.delivery_code_verified_at is null then
   update public.deliveries set delivery_code_verified_at=pg_catalog.now() where id=d.id;
   insert into public.operation_audit(store_id,order_id,action,details)
    values(d.store_id,d.order_id,'ifood_code_verified',pg_catalog.jsonb_build_object('delivery',d.id,'verified',true,'official_event_first',true));
  end if;
  return true;
 end if;
$new$;
begin
 select pg_get_functiondef('public.pitacco_ifood_driver_result(uuid,uuid,text,boolean,boolean)'::regprocedure) into f;
 if strpos(f,'official_event_first')=0 then
  if strpos(f,anchor)=0 or strpos(f,'for update of src')=0 then raise exception 'Unexpected iFood result function; stop and inspect';end if;
  execute replace(f,anchor,addition||anchor);
 end if;
end $patch$;
-- The completed delivery is hidden by the normal courier RLS. This narrow,
-- authenticated RPC returns only a boolean for the exact assigned delivery.
create or replace function public.pitacco_driver_ifood_completion_status(p_delivery uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or not public.pitacco_courier_session_ready() then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return exists(
  select 1 from public.deliveries d
  join public.couriers c on c.id=d.courier_id and c.active and
   (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
  join public.orders o on o.id=d.order_id and o.store_id=d.store_id and o.source='ifood'
  where d.id=p_delivery and c.user_id=(select auth.uid())
   and d.source='ifood' and d.logistics_provider='loja' and d.status='entregue'
   and d.arrived_at is not null
   and (d.delivery_code_verified_at is not null or o.receipt->>'ifood_status'='CONCLUDED')
 );
end $$;
revoke all on function public.pitacco_driver_ifood_completion_status(uuid) from public,anon;
grant execute on function public.pitacco_driver_ifood_completion_status(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
