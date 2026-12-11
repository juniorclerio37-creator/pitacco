-- Manual selection of an idle own courier does not require synthetic GPS/ETA.
-- Preserve all commercial, store, readiness, custody and sandbox pilot gates.
begin;
create table if not exists pitacco_private.food99_manual_dispatch_permits(
 delivery_id uuid primary key,
 courier_id uuid not null,
 store_id uuid not null,
 transaction_id bigint not null
);
alter table pitacco_private.food99_manual_dispatch_permits enable row level security;
revoke all on pitacco_private.food99_manual_dispatch_permits from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_guard_dispatch()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if new.source is distinct from '99food' or new.logistics_provider is distinct from 'loja' then return new;end if;
 if new.courier_id is null or new.status in ('entregue','cancelada') then return new;end if;
 if tg_op='UPDATE' then
  if old.courier_id is not distinct from new.courier_id and old.status is distinct from 'pendente' then return new;end if;
 end if;
 if (new.latitude is null or new.longitude is null
 or not coalesce(pitacco_private.group_geo_valid(new.latitude,new.longitude),false)
 or new.deliver_by is null or new.deliver_by<=now())
 and not exists(select 1 from pitacco_private.food99_manual_dispatch_permits p
 where p.delivery_id=new.id and p.courier_id=new.courier_id
 and p.store_id=new.store_id and p.transaction_id=pg_catalog.txid_current()) then
  raise exception 'Dados da 99Food insuficientes para alocação automática ou agrupada' using errcode='23514';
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

-- Permit only the exact assignment inside the existing private route RPC.
-- Never expose a browser-callable bypass. A transaction failure rolls back
-- the permit, route and assignment together. Automatic/grouped routes
-- continue to require usable destination coordinates and a future deadline.
do $patch$
declare f text;
 anchor text:=$anchor$update public.deliveries set courier_id=c,batch_id=b,status='atribuida'$anchor$;
 permit text:=$permit$
 if rec.source='99food' and rec.logistics_provider='loja'
 and (not pitacco_private.group_geo_valid(rec.latitude,rec.longitude)
 or rec.deliver_by is null or rec.deliver_by<=now()) then
  if automatic is distinct from false or auth.uid() is null or not public.is_store_manager(s)
  or not cr.available or nullif(btrim(rec.address),'') is null
  or not exists(select 1 from public.orders o where o.id=rec.order_id and o.store_id=s
     and o.source='99food' and o.receipt->>'address'=rec.address)
  or exists(select 1 from public.deliveries x where x.id<>d and x.courier_id=c
      and x.status not in ('entregue','cancelada') and x.capacity_released_at is null)
  then raise exception 'Selecione manualmente um entregador próprio livre; agrupamento exige destino e prazo válidos' using errcode='23514';end if;
  insert into pitacco_private.food99_manual_dispatch_permits(delivery_id,courier_id,store_id,transaction_id)
  values(d,c,s,pg_catalog.txid_current());
 end if;
 $permit$;
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,'food99_manual_dispatch_permits')>0 then return;end if;
 if strpos(f,anchor)=0 or strpos(f,'return b;')=0 or strpos(f,'manual_dispatch_hold')=0
 then raise exception '99FOOD_UNEXPECTED_ROUTE_DEFINITION';end if;
 f:=replace(f,anchor,permit||anchor);
 f:=replace(f,'return b;','delete from pitacco_private.food99_manual_dispatch_permits where delivery_id=d and transaction_id=pg_catalog.txid_current(); return b;');
 execute f;
end $patch$;
commit;
