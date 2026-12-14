-- #399 candidate: install only in a rollback/isolated test DB until provider
-- and live allocator contracts are verified. No scheduled job or provider POST.
begin;

create table if not exists pitacco_private.courier_queue_marketplace_gates(
 store_id uuid not null references public.stores(id),
 source text not null check(source='99food'),
 enabled boolean not null default false,
 primary key(store_id,source)
);
alter table pitacco_private.courier_queue_marketplace_gates enable row level security;
revoke all on pitacco_private.courier_queue_marketplace_gates from public,anon,authenticated,service_role;

create table if not exists pitacco_private.courier_queue_returns (
 request_id uuid primary key,
 delivery_id uuid not null references public.deliveries(id) on delete cascade,
 store_id uuid not null references public.stores(id),
 courier_id uuid not null references public.couriers(id),
 actor_id uuid not null,
 retained_ids uuid[] not null,
 returned_at timestamptz not null default clock_timestamp(),
 resolved_at timestamptz
);
alter table pitacco_private.courier_queue_returns add column if not exists resolved_at timestamptz;
create index if not exists courier_queue_returns_delivery_courier
 on pitacco_private.courier_queue_returns(delivery_id,courier_id,returned_at desc);
alter table pitacco_private.courier_queue_returns enable row level security;
revoke all on pitacco_private.courier_queue_returns from public,anon,authenticated,service_role;

-- Exclude the original courier while any retained delivery remains theirs.
-- If there are no other deliveries, allow a later retry after a short window
-- for another courier rather than reassigning synchronously.
create or replace function pitacco_private.courier_queue_return_blocked(p_delivery uuid,p_courier uuid)
returns boolean language sql security invoker set search_path='' as $f$
 select exists(
  select 1 from pitacco_private.courier_queue_returns r
  where r.delivery_id=p_delivery and r.courier_id=p_courier
  and (
   (cardinality(r.retained_ids)=0 and r.returned_at>clock_timestamp()-interval '60 seconds')
   or exists(select 1 from public.deliveries x
    where x.id=any(r.retained_ids) and x.courier_id=r.courier_id
    and x.status not in ('entregue','cancelada'))
  )
 );
$f$;
revoke all on function pitacco_private.courier_queue_return_blocked(uuid,uuid) from public,anon,authenticated,service_role;

-- Final guard covers manual and automatic paths, not just one scheduler.
-- The allocator should also exclude blocked candidates BEFORE sorting/limit.
create or replace function pitacco_private.courier_queue_return_assignment_guard()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if new.courier_id is not null and new.courier_id is distinct from old.courier_id
 and pitacco_private.courier_queue_return_blocked(new.id,new.courier_id) then
  raise exception 'Entregador ainda finaliza as entregas anteriores' using errcode='22023';
 end if;
 if new.courier_id is not null and new.courier_id is distinct from old.courier_id then
  update pitacco_private.courier_queue_returns set resolved_at=clock_timestamp()
  where delivery_id=new.id and resolved_at is null;
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.courier_queue_return_assignment_guard() from public,anon,authenticated,service_role;
drop trigger if exists courier_queue_return_assignment_guard on public.deliveries;
create trigger courier_queue_return_assignment_guard before update of courier_id
 on public.deliveries for each row execute function pitacco_private.courier_queue_return_assignment_guard();

-- Marketplace eligibility must be confirmed from server-owned order metadata
-- and the integration's durable journal. No provider operation is performed.
-- 99Food remains disabled by default until the production contract is confirmed.
create or replace function pitacco_private.courier_queue_channel_eligible(p_delivery uuid)
returns boolean language plpgsql stable security invoker set search_path='' as $f$
declare d public.deliveries%rowtype; o public.orders%rowtype; allowed boolean;
begin
 select * into d from public.deliveries where id=p_delivery;
 if not found or d.logistics_provider is distinct from 'loja' or coalesce(d.external_delivery_status,'')<>'' then return false;end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id;
 if not found or o.source is distinct from d.source or o.status is distinct from 'accepted'
 or o.preparation_status is distinct from 'ready' then return false;end if;
 if o.source='proprio' then return coalesce(o.receipt->>'logistics','')<>'retirada';end if;
 if o.receipt->>'logistics' is distinct from 'loja' then return false;end if;
 if o.source='ifood' then
  if o.receipt->>'ifood_status' is distinct from 'READY_TO_PICKUP'
  or coalesce(o.receipt->>'ifood_manual_cancel','') in ('requested','pending')
  or coalesce(o.receipt->>'ifood_shipping_state','') not in ('','cancelled','canceled')
  or to_regclass('pitacco_private.ifood_courier_dispatch') is null
  or to_regclass('pitacco_private.ifood_order_links') is null
  or to_regclass('pitacco_private.ifood_merchants') is null then return false;end if;
  select exists(select 1 from pitacco_private.ifood_order_links l join pitacco_private.ifood_merchants m
   on m.merchant_id=l.merchant_id and m.store_id=d.store_id and m.enabled where l.order_id=o.id)
   and not exists(select 1 from pitacco_private.ifood_courier_dispatch j where j.delivery_id=d.id)
   into allowed;
  return allowed is true;
 end if;
 -- 99Food provider status 400 can be returned by Ready itself. Do not infer
 -- physical departure or assume a provider-side courier can be changed.
 -- Production enablement is a separate reviewed, per-store operation.
 if o.source='99food' then
  if not exists(select 1 from pitacco_private.courier_queue_marketplace_gates g
   where g.store_id=d.store_id and g.source='99food' and g.enabled) then return false;end if;
  if o.receipt->>'environment' is distinct from 'production' or o.receipt->'is_test' is distinct from 'false'::jsonb
  or o.receipt->'test' is distinct from 'false'::jsonb or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
  or o.receipt->'provider_status' not in ('200'::jsonb,'400'::jsonb)
  or o.receipt->'provider_status' is null
  or o.receipt ? 'provider_dispatch_confirmed_at'
  or to_regclass('pitacco_private.food99_production_admissions') is null
  or to_regclass('pitacco_private.food99_production_actions') is null
  or to_regclass('pitacco_private.food99_production_own_journal') is null then return false;end if;
  select exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id
   and a.store_id=d.store_id and a.provider_order_id=o.receipt->>'external_order_id')
   and exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.store_id=d.store_id
    and j.action='ready' and j.state='committed' and j.provider_errno=0
    and to_jsonb(j.provider_status)=o.receipt->'provider_status')
   and not exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
    and (j.state<>'committed' or j.action='cancel'))
   and not exists(select 1 from pitacco_private.food99_production_own_journal j where j.order_id=o.id)
   into allowed;
  return allowed is true;
 end if;
 return false;
end $f$;
revoke all on function pitacco_private.courier_queue_channel_eligible(uuid) from public,anon,authenticated,service_role;

create or replace function public.pitacco_driver_return_to_queue(p_delivery uuid,p_expected_courier uuid,p_request_id uuid)
returns boolean language plpgsql security definer set search_path='' as $f$
declare d public.deliveries%rowtype; o public.orders%rowtype; s uuid; r pitacco_private.courier_queue_returns%rowtype; retained uuid[]; t timestamptz;
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true or p_request_id is null or p_expected_courier is null then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 select store_id into s from public.deliveries where id=p_delivery;
 if s is null then raise exception 'Entrega indisponível';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text,13));
 if not exists(select 1 from public.couriers c where c.id=p_expected_courier and c.user_id=(select auth.uid()) and c.active and c.fleet_type='propria'
 and (c.store_id=s or public.pitacco_courier_test_access(c.id,s))) then raise exception 'Entrega não autorizada' using errcode='42501';end if;
 select * into r from pitacco_private.courier_queue_returns where request_id=p_request_id;
 if found then
  if r.actor_id is distinct from (select auth.uid()) or r.delivery_id is distinct from p_delivery
  or r.courier_id is distinct from p_expected_courier or r.store_id is distinct from s then
   raise exception 'Solicitação inválida' using errcode='42501';
  end if;
  return true;
 end if;
 select * into d from public.deliveries where id=p_delivery and store_id=s for update;
 if not found or d.courier_id is distinct from p_expected_courier
 or d.logistics_provider is distinct from 'loja' or d.source not in ('proprio','ifood','99food')
 or d.status not in ('atribuida','aceita') or d.collected_at is not null or d.arrived_at is not null
 or d.capacity_released_at is not null or d.delivery_code_verified_at is not null
 or coalesce(d.external_delivery_status,'')<>'' then
  raise exception 'Pedido não pode voltar à fila nesta etapa' using errcode='22023';
 end if;
 select * into o from public.orders where id=d.order_id and store_id=s for update;
 if not found or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or o.source is distinct from d.source or not pitacco_private.courier_queue_channel_eligible(d.id) then raise exception 'Pedido não está elegível para devolução à fila';end if;
 if d.batch_id is not null and not exists(select 1 from public.delivery_batches b
 where b.id=d.batch_id and b.store_id=s and b.courier_id=d.courier_id and b.departed_at is null and b.completed_at is null) then
  raise exception 'Rota já saiu da loja';
 end if;
 if exists(select 1 from pitacco_private.courier_store_arrivals a join public.deliveries x on x.id=a.delivery_id and x.courier_id=a.courier_id
 where x.store_id=s and x.courier_id=d.courier_id and (x.id=d.id or (d.batch_id is not null and x.batch_id=d.batch_id))
 and x.status in ('atribuida','aceita')) or exists(select 1 from public.deliveries x where d.batch_id is not null
 and x.batch_id=d.batch_id and x.store_id=s and x.courier_id=d.courier_id and x.status in ('atribuida','aceita') and x.collected_at is not null) then
  raise exception 'Chegada à loja já registrada' using errcode='22023';
 end if;
 select coalesce(array_agg(x.id order by x.id),'{}'::uuid[]) into retained
 from public.deliveries x where x.courier_id=d.courier_id and x.id<>d.id and x.status not in ('entregue','cancelada');
 t:=clock_timestamp();
 insert into pitacco_private.courier_queue_returns(request_id,delivery_id,store_id,courier_id,actor_id,retained_ids,returned_at)
 values(p_request_id,d.id,s,d.courier_id,(select auth.uid()),retained,t);
 update public.deliveries set courier_id=null,batch_id=null,status='pendente',manual_dispatch_hold=false,updated_at=t where id=d.id;
 if d.batch_id is not null then
  update public.delivery_batches b set completed_at=t where b.id=d.batch_id and b.completed_at is null
  and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada') and x.capacity_released_at is null);
 end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(s,d.order_id,(select auth.uid()),'courier_returned_to_queue',jsonb_build_object('delivery',d.id,'previous_courier',d.courier_id,'previous_route',d.batch_id,'request_id',p_request_id));
 return true;
end $f$;
revoke all on function public.pitacco_driver_return_to_queue(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_return_to_queue(uuid,uuid,uuid) to authenticated;

-- Atomic arrival across an explicit same-store list, not implicit batch expansion.
-- No custody, departure or marketplace acknowledgement is manufactured.
create or replace function public.pitacco_driver_store_arrive_group(p_store uuid,p_courier uuid,p_deliveries uuid[])
returns timestamptz language plpgsql security definer set search_path='' as $f$
declare x public.deliveries%rowtype; t timestamptz; n integer:=0;
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true
 or not exists(select 1 from public.couriers c where c.id=p_courier and c.user_id=(select auth.uid())
 and c.active and c.fleet_type='propria' and (c.store_id=p_store or public.pitacco_courier_test_access(c.id,p_store))) then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 if p_deliveries is null or cardinality(p_deliveries) not between 1 and 100
 or cardinality(p_deliveries)<>(select count(distinct id) from unnest(p_deliveries) as u(id)) then raise exception 'Grupo inválido';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text,13));
 t:=clock_timestamp();
 for x in select d.* from public.deliveries d
 where d.id=any(p_deliveries) and d.store_id=p_store and d.courier_id=p_courier and d.logistics_provider='loja'
 order by d.id for update
 loop
  if x.status not in ('atribuida','aceita') or x.collected_at is not null or x.capacity_released_at is not null
  or coalesce(x.external_delivery_status,'') in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
  or (x.batch_id is not null and not exists(select 1 from public.delivery_batches b where b.id=x.batch_id and b.store_id=p_store
  and b.courier_id=p_courier and b.departed_at is null and b.completed_at is null)) then raise exception 'Um pedido mudou de etapa';end if;
  n:=n+1;
  insert into pitacco_private.courier_store_arrivals(delivery_id,courier_id,arrived_at) values(x.id,p_courier,t) on conflict(delivery_id) do nothing;
  if found then
   insert into public.operation_audit(store_id,order_id,actor,action,details)
   values(p_store,x.order_id,(select auth.uid()),'courier_store_arrived',jsonb_build_object('delivery',x.id,'courier',p_courier,'arrived_at',t,'scope','explicit_group','batch',x.batch_id));
  end if;
 end loop;
 if n<>cardinality(p_deliveries) then raise exception 'Grupo mudou. Atualize a lista antes de confirmar';end if;
 return t;
end $f$;
revoke all on function public.pitacco_driver_store_arrive_group(uuid,uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrive_group(uuid,uuid,uuid[]) to authenticated;

-- Departure must cover exactly the collected open route members. All local
-- departures are atomic; marketplace notifications happen only after commit.
create or replace function public.pitacco_driver_depart_group(p_store uuid,p_courier uuid,p_deliveries uuid[])
returns void language plpgsql security definer set search_path='' as $f$
declare x public.deliveries%rowtype; b uuid; n integer:=0;
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true
 or not exists(select 1 from public.couriers c where c.id=p_courier and c.user_id=(select auth.uid())
 and c.active and c.fleet_type='propria' and (c.store_id=p_store or public.pitacco_courier_test_access(c.id,p_store))) then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 if p_deliveries is null or cardinality(p_deliveries) not between 1 and 100
 or cardinality(p_deliveries)<>(select count(distinct id) from unnest(p_deliveries) as u(id)) then raise exception 'Grupo inválido';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text,13));
 for x in select d.* from public.deliveries d where d.id=any(p_deliveries) and d.store_id=p_store
 and d.courier_id=p_courier and d.logistics_provider='loja' order by d.id for update
 loop
  if x.status not in ('aceita','retirada') or x.collected_at is null or x.capacity_released_at is not null
  or coalesce(x.external_delivery_status,'') in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
  then raise exception 'Confirme a coleta de todos os pedidos antes de sair';end if;
  if x.status='aceita' and x.batch_id is not null and not exists(select 1 from public.delivery_batches a
   where a.id=x.batch_id and a.store_id=p_store and a.courier_id=p_courier and a.departed_at is null and a.completed_at is null) then
   raise exception 'Remessa mudou de situação';end if;
  n:=n+1;
 end loop;
 if n<>cardinality(p_deliveries) then raise exception 'Grupo mudou. Atualize a lista';end if;
 if exists(select 1 from public.deliveries d where d.store_id=p_store and d.courier_id=p_courier
  and d.logistics_provider='loja' and d.status in ('atribuida','aceita') and not(d.id=any(p_deliveries))) then
  raise exception 'Há novos pedidos ou pedidos sem coleta confirmada. Atualize a lista';
 end if;
 for b in select distinct d.batch_id from public.deliveries d where d.id=any(p_deliveries)
  and d.status='aceita' and d.batch_id is not null order by d.batch_id
 loop
  if exists(select 1 from public.deliveries z where z.batch_id=b and z.status not in ('entregue','cancelada')
   and (not(z.id=any(p_deliveries)) or z.store_id is distinct from p_store or z.courier_id is distinct from p_courier
   or z.logistics_provider is distinct from 'loja' or z.collected_at is null)) then raise exception 'Remessa mudou de composição';end if;
  perform public.pitacco_driver_depart(b);
 end loop;
 for x in select d.* from public.deliveries d where d.id=any(p_deliveries)
  and d.status='aceita' and d.batch_id is null order by d.id
 loop
  perform public.pitacco_driver_depart_single(x.id);
 end loop;
 if exists(select 1 from public.deliveries d where d.id=any(p_deliveries) and d.status is distinct from 'retirada') then
  raise exception 'Saída não confirmada para todos os pedidos';
 end if;
end $f$;
revoke all on function public.pitacco_driver_depart_group(uuid,uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_depart_group(uuid,uuid,uuid[]) to authenticated;


-- Keep the existing automatic dispatch criteria and ordering. Filter only
-- the returned order/courier pair before the existing candidate limit.
-- Fail the transaction on an unfamiliar production allocator definition.
do $patch$
declare f text; anchor text:='where d.store_id=s'; guard text:='where d.store_id=s and not pitacco_private.courier_queue_return_blocked(d.id,c.id)';
begin
 select pg_get_functiondef('pitacco_private.group_auto_one(uuid)'::regprocedure) into f;
 if strpos(f,guard)>0 then return;end if;
 if (length(f)-length(replace(f,anchor,'')))/length(anchor)<>1
 or strpos(f,'public.dg_assign_route(q.did,q.cid,true,true)')=0 then
  raise exception 'Unexpected auto allocator definition; verify actual deployed version';
 end if;
 execute replace(f,anchor,guard);
end $patch$;

-- Only actual recorded arrivals; a new assignment to an existing batch
-- does not inherit arrival/custody from earlier stops.
create or replace function public.pitacco_driver_store_arrival_snapshot()
returns table(delivery_id uuid, arrived_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return query select a.delivery_id,a.arrived_at
 from pitacco_private.courier_store_arrivals a
 join public.deliveries d on d.id=a.delivery_id and d.courier_id=a.courier_id
 join public.couriers c on c.id=d.courier_id and c.user_id=(select auth.uid()) and c.active
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 where d.logistics_provider='loja' and d.status in ('atribuida','aceita','retirada');
end $f$;
revoke all on function public.pitacco_driver_store_arrival_snapshot() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_store_arrival_snapshot() to authenticated;

create or replace function public.pitacco_merchant_queue_returns(p_store uuid)
returns table(order_id uuid,delivery_id uuid,request_id uuid,returned_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.is_store_manager(p_store) is not true then
  raise exception 'Sem acesso a esta loja' using errcode='42501';
 end if;
 return query
 select d.order_id,d.id,r.request_id,r.returned_at
 from public.deliveries d
 join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 join lateral (select q.request_id,q.returned_at from pitacco_private.courier_queue_returns q
  where q.delivery_id=d.id and q.store_id=p_store and q.resolved_at is null
  order by q.returned_at desc,q.request_id limit 1) r on true
 where d.store_id=p_store and d.logistics_provider='loja' and d.status='pendente'
 and d.courier_id is null and d.batch_id is null and o.status='accepted' and o.preparation_status='ready'
 -- Assignment closes the pending notice even if unrelated writes touch updated_at.
 order by r.returned_at desc limit 250;
end $f$;
revoke all on function public.pitacco_merchant_queue_returns(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_queue_returns(uuid) to authenticated;


-- Merchant arrival banner uses the same explicit evidence as the courier app.
create or replace function public.pitacco_merchant_courier_store_arrivals(p_store uuid)
returns table(order_id uuid,delivery_id uuid,courier_id uuid,arrived_at timestamptz)
language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.is_store_manager(p_store) is not true then
  raise exception 'Sem acesso a esta loja' using errcode='42501';
 end if;
 return query select o.id,d.id,d.courier_id,a.arrived_at
 from public.orders o join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
 join public.couriers c on c.id=d.courier_id and c.active
 join pitacco_private.courier_store_arrivals a on a.delivery_id=d.id and a.courier_id=d.courier_id
 where o.store_id=p_store and o.status='accepted' and o.preparation_status in ('preparing','ready')
 and d.logistics_provider='loja' and d.status in ('atribuida','aceita')
 and (d.batch_id is null or exists(select 1 from public.delivery_batches b where b.id=d.batch_id
  and b.store_id=d.store_id and b.courier_id=d.courier_id and b.departed_at is null and b.completed_at is null))
 order by a.arrived_at,d.id limit 250;
end $f$;
revoke all on function public.pitacco_merchant_courier_store_arrivals(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_courier_store_arrivals(uuid) to authenticated;


-- The browser only receives IDs eligible to return; it never sees journals or
-- decides eligibility from provider status. The mutation checks again under lock.
create or replace function public.pitacco_driver_queue_return_eligible()
returns table(delivery_id uuid) language plpgsql stable security definer set search_path='' as $f$
begin
 if (select auth.uid()) is null or public.pitacco_courier_session_ready() is not true then
  raise exception 'Sessão do entregador não autorizada' using errcode='42501';
 end if;
 return query select d.id from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.user_id=(select auth.uid()) and c.active and c.fleet_type='propria'
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 where d.status in ('atribuida','aceita') and d.logistics_provider='loja' and d.collected_at is null
 and d.arrived_at is null and d.capacity_released_at is null and d.delivery_code_verified_at is null
 and (d.batch_id is null or exists(select 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=d.store_id
  and b.courier_id=d.courier_id and b.departed_at is null and b.completed_at is null))
 and not exists(select 1 from pitacco_private.courier_store_arrivals a join public.deliveries x on x.id=a.delivery_id and x.courier_id=a.courier_id
  where x.store_id=d.store_id and x.courier_id=d.courier_id and (x.id=d.id or (d.batch_id is not null and x.batch_id=d.batch_id))
  and x.status in ('atribuida','aceita'))
 and not exists(select 1 from public.deliveries x where d.batch_id is not null and x.batch_id=d.batch_id and x.store_id=d.store_id
  and x.courier_id=d.courier_id and x.status in ('atribuida','aceita') and x.collected_at is not null)
 and pitacco_private.courier_queue_channel_eligible(d.id);
end $f$;
revoke all on function public.pitacco_driver_queue_return_eligible() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_queue_return_eligible() to authenticated;

commit;
