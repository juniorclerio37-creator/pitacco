-- iFood terminal event/order receipt race: either update order is safe.
-- Does not trust client PIN or update order/payment status. Only processed,
-- merchant-linked official CONCLUDED events may close courier deliveries.
create or replace function pitacco_private.sync_ifood_courier_from_order_receipt()
returns trigger
language plpgsql
security definer set search_path=''
as $sync$
declare changed integer;
begin
 if new.source is distinct from 'ifood'
  or new.receipt->>'ifood_status' is distinct from 'CONCLUDED'
  or old.receipt->>'ifood_status' is not distinct from 'CONCLUDED'
 then return new; end if;
 if not exists (
  select 1
  from pitacco_private.ifood_order_links l
  join pitacco_private.ifood_merchants merchant
   on merchant.merchant_id=l.merchant_id and merchant.store_id=new.store_id
  join pitacco_private.ifood_events e
   on e.order_id=l.external_id and e.merchant_id=l.merchant_id
  where l.order_id=new.id and e.code='CONCLUDED' and e.done_at is not null
 ) then return new; end if;
 update public.deliveries delivery
 set status='entregue',external_delivery_status='CONCLUDED',updated_at=pg_catalog.now()
 where delivery.order_id=new.id and delivery.store_id=new.store_id
  and delivery.source='ifood' and delivery.logistics_provider='loja'
  and delivery.status not in ('entregue','cancelada');
 get diagnostics changed=row_count;
 if changed>0 then
  insert into public.operation_audit(store_id,order_id,action,details)
  values(new.store_id,new.id,'ifood_courier_terminal_synced',
   pg_catalog.jsonb_build_object(
    'provider_event','CONCLUDED','affected_deliveries',changed,
    'verified_by','official_ifood_event','trigger','order_receipt_update'
   ));
 end if;
 return new;
end $sync$;
revoke all on function pitacco_private.sync_ifood_courier_from_order_receipt()
 from public,anon,authenticated;
drop trigger if exists pitacco_ifood_terminal_order_receipt_sync on public.orders;
create trigger pitacco_ifood_terminal_order_receipt_sync
after update of receipt on public.orders
for each row
when (new.source='ifood')
execute function pitacco_private.sync_ifood_courier_from_order_receipt();

-- Authenticated, exact-assignment-only read-only terminal status for courier app.
-- If the webhook has completed before the PIN HTTP response, this returns true.
create or replace function public.pitacco_driver_ifood_completion_status(p_delivery uuid)
returns boolean language plpgsql stable security definer set search_path=''
as $status$
begin
 if (select auth.uid()) is null or not public.pitacco_courier_session_ready() then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return exists (
  select 1 from public.deliveries d
  join public.couriers courier on courier.id=d.courier_id
    and courier.active and courier.user_id=(select auth.uid())
    and (courier.store_id=d.store_id
         or public.pitacco_courier_test_access(courier.id,d.store_id))
  join public.orders o on o.id=d.order_id and o.store_id=d.store_id and o.source='ifood'
  where d.id=p_delivery and d.source='ifood' and d.logistics_provider='loja'
    and d.status='entregue' and d.arrived_at is not null
    and (d.delivery_code_verified_at is not null
      or (o.receipt->>'ifood_status'='CONCLUDED'
        and exists (
          select 1 from pitacco_private.ifood_order_links l
          join pitacco_private.ifood_events e
            on e.order_id=l.external_id and e.merchant_id=l.merchant_id
          where l.order_id=o.id and e.code='CONCLUDED' and e.done_at is not null
        )))
 );
end $status$;
revoke all on function public.pitacco_driver_ifood_completion_status(uuid)
 from public,anon,authenticated;
grant execute on function public.pitacco_driver_ifood_completion_status(uuid)
 to authenticated;
notify pgrst,'reload schema';
