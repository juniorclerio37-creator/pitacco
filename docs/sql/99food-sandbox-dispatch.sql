-- Staged dispatch pilot. The existing own-fleet scheduler/assignment RPC
-- remains authoritative; no provider or courier network calls here.
begin;
create table if not exists pitacco_private.food99_dispatch_pilots(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_dispatch_pilots enable row level security;
revoke all on pitacco_private.food99_dispatch_pilots from public,anon,authenticated,service_role;

-- Create one unassigned delivery only after the authenticated ready action.
-- Do not infer coordinates, deadline, actual collection or arrival from
-- 99Food status 400/500. Merchant may use existing save_delivery_location.
create or replace function pitacco_private.food99_create_ready_delivery()
returns trigger language plpgsql security definer set search_path='' as $delivery$
declare o public.orders%rowtype; existing public.deliveries%rowtype; dest text;
begin
 if new.action<>'ready' or new.state<>'committed' or old.state='committed'
 or new.provider_status not in (400,500) then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_dispatch_pilots g on g.store_id=p.store_id and g.enabled and p.created_at>=g.cutover_at
 where p.id=new.order_id and p.store_id=new.store_id and p.request_id=new.request_id
 and p.source='99food' and p.status='accepted' and p.preparation_status='ready'
 and p.receipt->'provider_status'=to_jsonb(new.provider_status)
 and p.receipt->>'external_order_id'=new.provider_order_id
 and p.receipt->'is_test'='true'::jsonb and p.receipt->'test'='true'::jsonb
 and p.receipt->'provider_sandbox'='true'::jsonb and p.receipt->>'environment'='sandbox'
 and p.receipt->>'logistics'='loja' for update of p;
 if not found then return new;end if;
 dest:=nullif(trim(o.receipt->>'address'),'');
 if dest is null or length(dest)>500 then
  insert into public.operation_audit(store_id,order_id,actor,action,details)
   values(o.store_id,o.id,new.actor_id,'99food_dispatch_address_review','{}'::jsonb);
  return new;
 end if;
 select * into existing from public.deliveries where order_id=o.id limit 1;
 if found then
  if existing.store_id is distinct from o.store_id or existing.source is distinct from '99food'
  or existing.logistics_provider is distinct from 'loja' then
   raise exception '99FOOD_DELIVERY_LINK_CONFLICT';
  end if;
  return new;
 end if;
 insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,requires_delivery_code)
 values(o.store_id,o.id,coalesce(nullif(trim(o.receipt->>'customer'),''),'Cliente'),dest,'99food','loja','pendente',true);
 return new;
end $delivery$;
revoke all on function pitacco_private.food99_create_ready_delivery() from public,anon,authenticated,service_role;
drop trigger if exists food99_create_ready_delivery on pitacco_private.food99_action_journal;
create trigger food99_create_ready_delivery after update of state on pitacco_private.food99_action_journal
 for each row execute function pitacco_private.food99_create_ready_delivery();

-- Existing route assignment, including manual/automatic dispatch, can only
-- assign a pilot order with a verified destination and local ready proof.
-- Existing deliveries belonging to other sources are unaffected.
create or replace function pitacco_private.food99_guard_dispatch()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if new.source is distinct from '99food' or new.logistics_provider is distinct from 'loja' then return new;end if;
 if new.courier_id is null or new.status in ('entregue','cancelada') then return new;end if;
 if tg_op='UPDATE' then
  if old.courier_id is not distinct from new.courier_id and old.status is distinct from 'pendente' then return new;end if;
 end if;
 if new.latitude is null or new.longitude is null
 or not coalesce(pitacco_private.group_geo_valid(new.latitude,new.longitude),false)
 or new.deliver_by is null or new.deliver_by<=now() then
  raise exception 'Confirme as coordenadas e o prazo da entrega 99Food antes de alocar' using errcode='23514';
 end if;
 if not exists(select 1 from public.orders o
 join pitacco_private.food99_dispatch_pilots g on g.store_id=o.store_id and g.enabled and o.created_at>=g.cutover_at
 join pitacco_private.food99_action_journal j on j.order_id=o.id and j.store_id=o.store_id and j.request_id=o.request_id
 and j.action='ready' and j.state='committed' and j.provider_status in (400,500)
 where o.id=new.order_id and o.store_id=new.store_id and o.source='99food' and o.status='accepted'
 and o.preparation_status='ready' and o.receipt->'provider_status'=to_jsonb(j.provider_status)
 and o.receipt->>'external_order_id'=j.provider_order_id
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb
 and o.receipt->'test'='true'::jsonb and o.receipt->>'environment'='sandbox' and o.receipt->>'logistics'='loja')
 then raise exception '99Food exige preparo oficial antes do despacho' using errcode='23514';end if;
 if not exists(select 1 from public.couriers c where c.id=new.courier_id and c.store_id=new.store_id and c.fleet_type='propria' and c.active)
 then raise exception 'Entregador próprio da loja exigido para piloto 99Food' using errcode='23514';end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_guard_dispatch() from public,anon,authenticated,service_role;
drop trigger if exists food99_guard_dispatch on public.deliveries;
create trigger food99_guard_dispatch before insert or update of courier_id,status on public.deliveries
 for each row execute function pitacco_private.food99_guard_dispatch();
commit;
