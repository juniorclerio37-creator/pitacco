-- Internal fallback only. Preserve an existing or trusted receipt deadline.
begin;
create or replace function pitacco_private.food99_own_delivery_deadline()
returns trigger language plpgsql security definer set search_path='' as $deadline$
declare o public.orders%rowtype; due timestamptz;
begin
 if new.deliver_by is not null or new.source is distinct from '99food' or new.logistics_provider is distinct from 'loja' then return new;end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id and a.provider_order_id=p.receipt->>'external_order_id'
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food' and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='loja' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb;
 if not found then return new;end if;
 if nullif(o.receipt#>>'{delivery_eta,latest_at}','') is not null then
  begin due:=(o.receipt#>>'{delivery_eta,latest_at}')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then due:=null;end;
 end if;
 new.deliver_by:=coalesce(due,o.created_at+interval '35 minutes');
 return new;
end $deadline$;
revoke all on function pitacco_private.food99_own_delivery_deadline() from public,anon,authenticated,service_role;
drop trigger if exists zz_food99_own_delivery_deadline on public.deliveries;
create trigger zz_food99_own_delivery_deadline before insert or update of deliver_by on public.deliveries
 for each row execute function pitacco_private.food99_own_delivery_deadline();
-- Manual manager confirmation can include an admitted production order in
-- the existing own route before departure, within configured capacity.
-- Automatic grouping keeps the existing GPS, deadline and geography checks.
do $patch$
declare f text;
 old_guard text:=$old$or exists(select 1 from public.deliveries x where x.id<>d and x.courier_id=c
      and x.status not in ('entregue','cancelada') and x.capacity_released_at is null)$old$;
 new_guard text:=$new$or (exists(select 1 from public.deliveries x where x.id<>d and x.courier_id=c
      and x.status not in ('entregue','cancelada') and x.capacity_released_at is null)
      and not coalesce((automatic is false and confirmed is true and ((auth.uid() is not null and public.is_store_manager(s)) or (session_user='postgres' and current_setting('role',true) in ('none','postgres') and auth.uid() is null and auth.jwt()->>'role'='service_role'))
      and cr.fleet_type='propria' and cr.store_id=s and b is not null
      and pitacco_private.group_geo_valid(rec.latitude,rec.longitude)
      and exists(select 1 from public.orders o join pitacco_private.food99_production_admissions a
        on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id'
        where o.id=rec.order_id and o.store_id=s and o.source='99food' and o.receipt->>'environment'='production' and o.receipt->>'logistics'='loja')
      and exists(select 1 from public.delivery_batches r where r.id=b and r.store_id=s and r.courier_id=c and r.departed_at is null and r.completed_at is null)
      and not exists(select 1 from public.deliveries x where x.courier_id=c and x.status not in ('entregue','cancelada') and x.capacity_released_at is null
        and (x.batch_id is distinct from b or x.store_id is distinct from s or x.status not in ('atribuida','aceita') or x.collected_at is not null))
      and (select count(*) from public.deliveries x where x.courier_id=c and x.status not in ('entregue','cancelada') and x.capacity_released_at is null)<cap),false))$new$;
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,new_guard)>0 then return;end if;
 if strpos(f,old_guard)=0 or strpos(f,'food99_manual_dispatch_permits')=0 then raise exception '99FOOD_MANUAL_GROUP_UNEXPECTED';end if;
 f:=replace(f,old_guard,new_guard);
 -- The database operator may make a confirmed production assignment only,
 -- not impersonate a store manager. The later production trigger still
 -- verifies the official ready action, pilot, tenant and commercial gates.
 if strpos(f,$auth$(automatic is false and auth.uid() is not null and public.is_store_manager(s))$auth$)=0 then
  raise exception '99FOOD_IDLE_AUTO_PATCH_REQUIRED';end if;
 f:=replace(f,$auth$(automatic is false and auth.uid() is not null and public.is_store_manager(s))$auth$,
 $auth$(automatic is false and ((auth.uid() is not null and public.is_store_manager(s)) or ((session_user='postgres' and current_setting('role',true) in ('none','postgres') and auth.uid() is null and auth.jwt()->>'role'='service_role') and confirmed is true and cr.fleet_type='propria' and cr.store_id=s
 and exists(select 1 from public.orders o join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id' where o.id=rec.order_id and o.store_id=s and o.source='99food' and o.receipt->>'environment'='production' and o.receipt->>'logistics'='loja'))))$auth$);
 execute f;
end $patch$;
-- A LEFT JOIN produces one null row for an idle courier. bool_and on
-- that row is false (b.id IS NOT NULL), so explicitly handle zero load.
do $idle$
declare f text;
 old_guard text:=$old$coalesce(bool_and(a.store_id=s and b.id is not null and b.departed_at is null and b.completed_at is null and a.status in ('atribuida','aceita')),true)$old$;
 new_guard text:=$new$(count(a.id)=0 or coalesce(bool_and(a.store_id=s and b.id is not null and b.departed_at is null and b.completed_at is null and a.status in ('atribuida','aceita')),false))$new$;
begin
 select pg_get_functiondef('pitacco_private.group_auto_one(uuid)'::regprocedure) into f;
 if strpos(f,new_guard)>0 then return;end if;
 if strpos(f,old_guard)=0 then raise exception '99FOOD_IDLE_CANDIDATE_UNEXPECTED';end if;
 execute replace(f,old_guard,new_guard);
end $idle$;
-- Only open, uncollected own deliveries without a deadline; no resets of ETA.
update public.deliveries d set deliver_by=null
from public.orders o
where o.id=d.order_id and o.store_id=d.store_id and o.status='accepted' and o.preparation_status='ready'
 and o.source='99food' and o.receipt->>'environment'='production'
 and d.source='99food' and d.logistics_provider='loja' and d.deliver_by is null
 and d.status in ('pendente','atribuida','aceita') and d.collected_at is null;
commit;
