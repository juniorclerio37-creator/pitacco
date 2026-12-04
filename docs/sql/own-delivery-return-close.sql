-- Staged after own-delivery-return-workflow.sql. Close the physical attempt,
-- not the sale. Existing cancellation remuneration policy is preserved.
begin;
create index if not exists own_return_open_by_courier on pitacco_private.own_delivery_returns(courier_id) where state<>'received';
create or replace function pitacco_private.own_return_courier_busy(p_courier uuid)
returns boolean language sql stable security definer set search_path='' as $f$
 select exists(select 1 from pitacco_private.own_delivery_returns r where r.courier_id=p_courier and r.state<>'received')
$f$;
revoke all on function pitacco_private.own_return_courier_busy(uuid) from public,anon,authenticated,service_role;
-- Authoritative assignment entry point shared by manual, grouped and auto.
-- Preserve all current route, priority, geographic and permissions checks.
do $patch$
declare f text;anchor text:='if rec.courier_id=c and rec.batch_id is not null then return rec.batch_id;end if;';
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,'pitacco_private.own_return_courier_busy(c)')>0 then return;end if;
 if strpos(f,anchor)=0 then raise exception 'Unexpected assignment function; review before rollout';end if;
 execute replace(f,anchor,anchor||$gate$
 if pitacco_private.own_return_courier_busy(c) then raise exception 'Entregador aguardando conferência de devolução' using errcode='55000';end if;
 $gate$);
end $patch$;
-- Defense in depth for direct writes and alternative assignment paths.
-- Ordinary updates to the current route and terminal synchronization are
-- deliberately unaffected. Serialize new assignment with existing courier lock.
create or replace function pitacco_private.own_return_assignment_guard()
returns trigger language plpgsql security definer set search_path='' as $f$
declare new_assignment boolean;
begin
 if new.courier_id is null or new.logistics_provider is distinct from 'loja' or new.status in ('entregue','cancelada') then return new;end if;
 if tg_op='INSERT' then new_assignment:=true;
 else new_assignment:=new.courier_id is distinct from old.courier_id or new.batch_id is distinct from old.batch_id or (old.status='pendente' and new.status='atribuida');end if;
 if not new_assignment then return new;end if;
 perform 1 from public.couriers where id=new.courier_id for update;
 if pitacco_private.own_return_courier_busy(new.courier_id) then raise exception 'Entregador aguardando conferência de devolução' using errcode='55000';end if;
 return new;
end $f$;
revoke all on function pitacco_private.own_return_assignment_guard() from public,anon,authenticated,service_role;
drop trigger if exists own_return_assignment_guard on public.deliveries;
create trigger own_return_assignment_guard before insert or update of courier_id,batch_id,status on public.deliveries for each row execute function pitacco_private.own_return_assignment_guard();
-- Do not close an entire grouped route while a package is physically out.
create or replace function pitacco_private.own_return_batch_guard()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if old.completed_at is null and new.completed_at is not null and exists(
 select 1 from pitacco_private.own_delivery_returns r join public.deliveries d on d.id=r.delivery_id and d.store_id=r.store_id
 where d.batch_id=new.id and r.state<>'received') then
 new.completed_at:=null;
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.own_return_batch_guard() from public,anon,authenticated,service_role;
drop trigger if exists own_return_batch_guard on public.delivery_batches;
create trigger own_return_batch_guard before update of completed_at on public.delivery_batches for each row execute function pitacco_private.own_return_batch_guard();
-- Exactly one physical close, atomic with the manager's item inspection.
-- Keep the original delivery/courier/batch IDs, never mark as delivered or
-- cancel/refund the sale here. An accepted sale stays under separate review.
create or replace function pitacco_private.own_return_close_attempt()
returns trigger language plpgsql security definer set search_path='' as $f$
declare d public.deliveries%rowtype;
begin
 if new.state<>'received' or old.state='received' then return new;end if;
 select * into d from public.deliveries where id=new.delivery_id and store_id=new.store_id and order_id=new.order_id and courier_id=new.courier_id for update;
 if not found or d.status='entregue' or d.delivery_code_verified_at is not null or d.collected_at is null or d.logistics_provider is distinct from 'loja' then raise exception 'Tentativa mudou de situação; conferência não encerrada' using errcode='55000';end if;
 update public.deliveries set status='cancelada',capacity_released_at=coalesce(capacity_released_at,clock_timestamp()),manual_dispatch_hold=true,updated_at=clock_timestamp()
 where id=d.id;
 if d.batch_id is not null then
  update public.delivery_batches b set completed_at=clock_timestamp()
  where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id and b.completed_at is null
   and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada'))
   and not exists(select 1 from pitacco_private.own_delivery_returns r join public.deliveries x on x.id=r.delivery_id where x.batch_id=b.id and r.state<>'received');
 end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(new.store_id,new.order_id,new.received_by,'own_return_attempt_closed',jsonb_build_object('delivery',new.delivery_id,'batch',d.batch_id,'sale_changed',false,'delivery_completed',false));
 return new;
end $f$;
revoke all on function pitacco_private.own_return_close_attempt() from public,anon,authenticated,service_role;
drop trigger if exists own_return_close_attempt on pitacco_private.own_delivery_returns;
create trigger own_return_close_attempt after update of state on pitacco_private.own_delivery_returns for each row execute function pitacco_private.own_return_close_attempt();
commit;
