-- Future cancellations only: reconcile either order/delivery transition order.
-- No historical orders are updated by installation. Preserve finance/list ACLs.
begin;
create or replace function pitacco_private.own_return_on_order_cancel()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if new.status='cancelled' and old.status is distinct from new.status then
  insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,state,approved_at,items)
  select d.id,d.store_id,d.order_id,d.courier_id,'customer_cancelled','returning',clock_timestamp(),pitacco_private.own_return_items(new.receipt)
  from public.deliveries d join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'
  where d.order_id=new.id and d.store_id=new.store_id and d.status='cancelada' and d.logistics_provider='loja' and d.collected_at is not null and d.delivery_code_verified_at is null
  on conflict(delivery_id) do update set state='returning',reason='customer_cancelled',approved_at=clock_timestamp()
  where own_delivery_returns.state='requested';
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.own_return_on_order_cancel() from public,anon,authenticated,service_role;
drop trigger if exists own_return_on_order_cancel on public.orders;
create trigger own_return_on_order_cancel after update of status on public.orders for each row execute function pitacco_private.own_return_on_order_cancel();
do $patch$
declare f text; anchor text:=$a$'delivery_id',r.delivery_id,'order_id',r.order_id$a$;
begin
 select pg_get_functiondef('public.pitacco_own_return_list(uuid)'::regprocedure) into f;
 if strpos(f,'''return_event_id''')=0 then
  if strpos(f,anchor)=0 or strpos(f,'pitacco_courier_session_ready()')=0 then raise exception 'Unexpected return list definition';end if;
  execute replace(f,anchor,anchor||$a$,'return_event_id',case when p_store is null then (select q.event_id from pitacco_private.own_return_push_outbox q where q.delivery_id=r.delivery_id) end$a$);
 end if;
 -- If the courier had already requested return, classify a later store
 -- cancellation as cancellation instead of silently keeping the old reason.
 select pg_get_functiondef('pitacco_private.own_return_on_cancel()'::regprocedure) into f;
 if strpos(f,'reason=''customer_cancelled'',approved_at')=0 then
  if strpos(f,'set state=''returning'',approved_at=clock_timestamp()')=0 then raise exception 'Unexpected cancellation trigger definition';end if;
  execute replace(f,'set state=''returning'',approved_at=clock_timestamp()','set state=''returning'',reason=''customer_cancelled'',approved_at=clock_timestamp()');
 end if;
end $patch$;
commit;
