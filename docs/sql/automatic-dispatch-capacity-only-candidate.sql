-- Candidate for #384. Review against installed route definition and rehearse
-- on a rollback fixture before VPS installation. Never rewrite departed batches. Automatic allocation fills only a not-yet-departed batch; wait until all stops in the departed batch are terminal. Explicit manual assignment can prepare a separate pending pickup without modifying the departed batch; both count toward the configured capacity.
begin;
do $patch$
declare f text;
 gps_old text:=$old$if automatic and (not cr.available or not exists(select 1 from public.courier_positions where courier_id=c and observed_at>now()-interval '90 seconds')) then raise exception 'Entregador offline ou GPS desatualizado';end if;$old$;
 gps_idle text:=$old$if automatic and (not cr.available or (exists(select 1 from public.deliveries x where x.courier_id=c and x.id<>d and x.status not in ('entregue','cancelada') and x.capacity_released_at is null) and not exists(select 1 from public.courier_positions where courier_id=c and observed_at between now()-interval '90 seconds' and now()+interval '5 seconds'))) then raise exception 'Entregador offline ou GPS desatualizado para agrupamento';end if;$old$;
 cap_guard text:=$new$if (automatic and (not cr.available or exists(select 1 from public.deliveries x join public.delivery_batches rb on rb.id=x.batch_id where x.courier_id=c and x.status not in ('entregue','cancelada') and rb.departed_at is not null))) or (cr.fleet_type='propria' and (cap is null or cap<1 or (select count(*) from public.deliveries x where x.courier_id=c and x.id<>d and x.status not in ('entregue','cancelada') and x.capacity_released_at is null)>=cap)) then raise exception 'Entregador indisponível ou limite simultâneo atingido';end if;$new$;
 route_guard text:=$old$and (x.batch_id is null or r.departed_at is not null or r.store_id<>s)) then raise exception 'Entregador ocupado: rota já saiu ou viagem anterior aberta';end if;$old$;
 route_new text:=$new$and (x.store_id<>s or x.batch_id is null or r.id is null or r.store_id<>s or (r.departed_at is not null and (automatic or cr.fleet_type<>'propria' or not confirmed)))) then raise exception 'Entregador ocupado: rota já saiu ou viagem anterior aberta';end if;$new$;
 urgency text:=$old$  if automatic and (pitacco_private.delivery_urgency(rec.delivery_service,rec.deliver_by,now())<=2 or exists(select 1 from public.deliveries x where x.batch_id=b and x.status not in ('entregue','cancelada') and x.capacity_released_at is null and pitacco_private.delivery_urgency(x.delivery_service,x.deliver_by,now())<=2)) then raise exception 'Pedido prioritário ou atrasado precisa de viagem exclusiva';end if;$old$;
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,cap_guard)=0 then
  if strpos(f,gps_idle)>0 then f:=replace(f,gps_idle,cap_guard);
  elsif strpos(f,gps_old)>0 then f:=replace(f,gps_old,cap_guard);
  else raise exception 'Unexpected route GPS guard; no changes';end if;
 end if;
 if strpos(f,route_new)=0 then
  if strpos(f,route_guard)=0 then raise exception 'Unexpected active-route guard; no changes';end if;
  f:=replace(f,route_guard,route_new);
 end if;
 if strpos(f,urgency)>0 then f:=replace(f,urgency,'');
 elsif strpos(f,'Pedido prioritário ou atrasado precisa de viagem exclusiva')>0 then raise exception 'Unexpected urgency guard';end if;
 -- Keep canonical per-courier lock, store authorization, manual hold,
 -- partner reservation, collected/departed status and order-stage checks.
 if strpos(f,'for update')=0 or strpos(f,'manual_dispatch_hold')=0 or strpos(f,'SHIPPING_REQUESTING')=0 or strpos(f,'r.departed_at is null')=0 then
  raise exception 'Unexpected route invariant';
 end if;
 execute f;
end $patch$;

create or replace function pitacco_private.group_auto_one(s uuid)
returns uuid language plpgsql security definer set search_path='' as $f$
declare st public.stores%rowtype; q record; result uuid;
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text,13));
 select * into st from public.stores where id=s;
 if not found or st.dispatch_mode not in ('automatico','misto') or st.delivery_mode not in ('propria','ambas') then return null;end if;
 for q in
  select d.id did,c.id cid,count(a.id) load
  from public.deliveries d
  join public.orders o on o.id=d.order_id and o.store_id=d.store_id
  join public.couriers c on c.store_id=s and c.active and c.available and c.fleet_type='propria'
  left join public.deliveries a on a.courier_id=c.id and a.status not in ('entregue','cancelada') and a.capacity_released_at is null
  where d.store_id=s and d.status='pendente' and d.courier_id is null and d.batch_id is null
    and d.logistics_provider='loja' and d.capacity_released_at is null and not d.manual_dispatch_hold
    and coalesce(d.external_delivery_status,'') not in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
    and o.status='accepted' and o.preparation_status='ready'
    and not exists(select 1 from public.deliveries x join public.delivery_batches rb on rb.id=x.batch_id where x.courier_id=c.id and x.status not in ('entregue','cancelada') and rb.departed_at is not null)
  group by d.id,c.id
  having count(a.id)<st.max_orders_per_trip
  order by d.deliver_by asc nulls last,d.created_at,d.id,count(a.id) desc,c.id
  limit 100
 loop
  begin
   result:=public.dg_assign_route(q.did,q.cid,true,true);
   if result is not null then return result;end if;
  exception when others then
   -- Do not bypass any remaining provider, custody or commercial guard.
   continue;
  end;
 end loop;
 return null;
end $f$;
revoke all on function pitacco_private.group_auto_one(uuid) from public,anon,authenticated;

-- Existing scheduler remains the only scheduler. Fill available capacity
-- on each tick, bounded per store. Do not mutate manual-mode stores.
create or replace function pitacco_private.group_auto_tick()
returns integer language plpgsql security definer set search_path='' as $f$
declare s uuid; r uuid; n integer:=0;
begin
 for s in select id from public.stores where dispatch_mode in ('automatico','misto')
 and exists(select 1 from public.deliveries d join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 where d.store_id=stores.id and d.logistics_provider='loja' and d.status='pendente' and d.courier_id is null
 and o.status='accepted' and o.preparation_status='ready') order by id limit 100
 loop
  for i in 1..15 loop
   r:=pitacco_private.group_auto_one(s);
   exit when r is null;
   n:=n+1;
  end loop;
 end loop;
 return n;
end $f$;
revoke all on function pitacco_private.group_auto_tick() from public,anon,authenticated;
commit;
