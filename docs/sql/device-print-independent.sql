-- Staging: independent automatic delivery per device and sector.
-- Windows retains its existing queue unchanged; Android sources are separate.
-- No historical backfill, no print owner transfer, no order mutation.
begin;
create table pitacco_private.device_print_routes(
 store_id uuid not null references public.stores(id) on delete cascade,
 device_id uuid not null,
 platform text not null check(platform in ('windows','android')),
 sector text not null check(sector in ('balcao','pitacco_cozinha')),
 width integer not null check(width in (58,80)),
 enabled boolean not null default false,
 enabled_since timestamptz not null default clock_timestamp(),
 configured_by uuid not null references auth.users(id),
 primary key(store_id,device_id,sector)
);
-- Shared receipt snapshot per order/sector, allocated only with an active route.
create table pitacco_private.device_print_sources(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 order_id uuid not null references public.orders(id) on delete cascade,
 sector text not null check(sector in ('balcao','pitacco_cozinha')),
 receipt jsonb not null,
 created_at timestamptz not null default clock_timestamp(),
 unique(order_id,sector)
);
alter table pitacco_private.device_print_sources enable row level security;
revoke all on pitacco_private.device_print_sources from public,anon,authenticated,service_role;
create table pitacco_private.device_print_deliveries(
 id uuid primary key default gen_random_uuid(),
 source_job_id uuid not null references pitacco_private.device_print_sources(id) on delete cascade,
 store_id uuid not null,
 device_id uuid not null,
 sector text not null,
 width integer not null check(width in (58,80)),
 state text not null default 'pending' check(state in ('pending','claimed','saved','submitted','uncertain','discarded')),
 created_at timestamptz not null default clock_timestamp(),
 permit_at timestamptz,
 updated_at timestamptz not null default clock_timestamp(),
 unique(source_job_id,device_id),
 foreign key(store_id,device_id,sector) references pitacco_private.device_print_routes(store_id,device_id,sector)
);
alter table pitacco_private.device_print_routes enable row level security;
alter table pitacco_private.device_print_deliveries enable row level security;
revoke all on pitacco_private.device_print_routes,pitacco_private.device_print_deliveries from public,anon,authenticated,service_role;
create index device_print_pending on pitacco_private.device_print_deliveries(store_id,device_id,state,created_at);
create or replace function public.pitacco_device_print_config(p_store uuid,p_device uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $config$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) or p_device is null then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('routes',coalesce((select jsonb_agg(jsonb_build_object('sector',sector,'width',width,'enabled',enabled) order by sector) from pitacco_private.device_print_routes where store_id=p_store and device_id=p_device),'[]'::jsonb),
 'other_enabled',exists(select 1 from pitacco_private.device_print_routes where store_id=p_store and device_id<>p_device and enabled) or exists(select 1 from public.print_devices where store_id=p_store and device_id<>p_device),
 'legacy_same_device',exists(select 1 from public.print_devices where store_id=p_store and device_id=p_device));
end $config$;
create or replace function public.pitacco_set_device_print_route(p_store uuid,p_device uuid,p_platform text,p_sector text,p_width integer,p_enabled boolean,p_test_confirmed boolean)
returns void language plpgsql security definer set search_path='' as $set$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) or p_device is null then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_platform is null or p_platform<>'android' or p_sector is null or p_sector not in ('balcao','pitacco_cozinha') or p_width is null or p_width not in (58,80) or p_enabled is null or (p_enabled and p_test_confirmed is distinct from true) then raise exception 'Configure e confirme a impressão de teste' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 if p_platform='android' and not public.pitacco_android_print_enabled(p_store) then raise exception 'Android ainda não autorizado';end if;
 if exists(select 1 from public.print_devices where store_id=p_store and device_id=p_device) then raise exception 'Este aparelho usa a fila legada; migração necessária antes da fila individual';end if;
 if exists(select 1 from pitacco_private.device_print_routes where store_id=p_store and device_id=p_device and platform<>p_platform) then raise exception 'Plataforma divergente';end if;
 -- Disable or change route only when no physical send is unresolved.
 if exists(select 1 from pitacco_private.device_print_deliveries d where d.store_id=p_store and d.device_id=p_device and d.sector=p_sector and d.state in ('claimed','saved','uncertain')) then raise exception 'Confira trabalhos pendentes ou incertos antes de alterar a impressora';end if;
 insert into pitacco_private.device_print_routes(store_id,device_id,platform,sector,width,enabled,configured_by)
 values(p_store,p_device,p_platform,p_sector,p_width,p_enabled,auth.uid())
 on conflict(store_id,device_id,sector) do update set width=excluded.width,enabled=excluded.enabled,
 enabled_since=case when device_print_routes.enabled and excluded.enabled and device_print_routes.width=excluded.width then device_print_routes.enabled_since else clock_timestamp() end,configured_by=excluded.configured_by;
 if not p_enabled then update pitacco_private.device_print_deliveries set state='discarded',updated_at=clock_timestamp() where store_id=p_store and device_id=p_device and sector=p_sector and state='pending';end if;
end $set$;
-- Match existing current-order protections without any dependency on
-- print_sectors, Windows binding, or its global automatic-print preference.
create or replace function pitacco_private.device_print_order_current(p_order uuid,p_store uuid,p_created timestamptz)
returns boolean language sql stable security definer set search_path='' as $current$
 select exists(select 1 from public.orders o where o.id=p_order and o.store_id=p_store
 and o.status='accepted' and o.accepted_at is not null
 and o.accepted_at between now()-interval '2 hours' and now()+interval '1 minute'
 and p_created>=now()-interval '2 hours'
 and (o.created_at>=now()-interval '2 hours' or nullif(to_jsonb(o)->>'scheduled_release_at','') is not null)
 and (o.source<>'ifood' or o.receipt->>'ifood_status' in ('CONFIRMED','READY_TO_PICKUP'))
 and (o.preparation_status in ('preparing','ready') or (
 o.preparation_status='completed' and o.source='proprio'
 and lower(coalesce(o.receipt->>'merchant_sale_mode',o.receipt->>'sale_mode',o.receipt->>'logistics',o.channel,'')) in ('balcao','balcão','counter')
 and o.created_at>=now()-interval '2 minutes' and p_created>=now()-interval '2 minutes'))
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status in ('entregue','cancelada')));
$current$;
revoke all on function pitacco_private.device_print_order_current(uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
create or replace function pitacco_private.fanout_device_print()
returns trigger language plpgsql security definer set search_path='' as $fanout$
declare v_sector text; v_source uuid;
begin
 -- Fast exit on stores with no enabled Android route.
 if new.status<>'accepted' or new.accepted_at is null or not exists(
 select 1 from pitacco_private.device_print_routes r join pitacco_private.android_print_pilot p on p.store_id=r.store_id and p.enabled
 where r.store_id=new.store_id and r.platform='android' and r.enabled and new.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 ) then return new;end if;
 if not pitacco_private.device_print_order_current(new.id,new.store_id,clock_timestamp()) then return new;end if;
 -- Only a first eligible order/sector snapshot creates deliveries. Later
 -- receipt/status changes cannot replay or expand the historical recipients.
 for v_sector in select distinct r.sector from pitacco_private.device_print_routes r where r.store_id=new.store_id and r.platform='android' and r.enabled and new.accepted_at>=r.enabled_since
 and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
 loop
  v_source:=null;
  insert into pitacco_private.device_print_sources(store_id,order_id,sector,receipt)
  values(new.store_id,new.id,v_sector,coalesce(new.receipt,'{}'::jsonb)||jsonb_build_object('source',new.source,'total',coalesce(new.receipt->'total',to_jsonb(new.gross))))
  on conflict(order_id,sector) do nothing returning id into v_source;
  if v_source is not null then
   insert into pitacco_private.device_print_deliveries(source_job_id,store_id,device_id,sector,width)
   select v_source,new.store_id,r.device_id,v_sector,r.width from pitacco_private.device_print_routes r
   where r.store_id=new.store_id and r.platform='android' and r.sector=v_sector and r.enabled and new.accepted_at>=r.enabled_since
   and not exists(select 1 from public.print_devices w where w.store_id=r.store_id and w.device_id=r.device_id)
   on conflict(source_job_id,device_id) do nothing;
  end if;
 end loop;
 return new;
end $fanout$;
revoke all on function pitacco_private.fanout_device_print() from public,anon,authenticated,service_role;
create trigger zz_fanout_device_print after insert or update of status,receipt,accepted_at,preparation_status on public.orders for each row execute function pitacco_private.fanout_device_print();
create or replace function public.pitacco_claim_device_print(p_store uuid,p_device uuid)
returns setof public.print_jobs language plpgsql security definer set search_path='' as $claim$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.stores where id=p_store for update;
 if exists(select 1 from public.print_devices where store_id=p_store and device_id=p_device) then return;end if;
 update pitacco_private.device_print_deliveries d set state='discarded',updated_at=clock_timestamp()
 from pitacco_private.device_print_sources j where d.source_job_id=j.id and d.store_id=p_store and d.device_id=p_device and d.state='pending' and not pitacco_private.device_print_order_current(j.order_id,j.store_id,j.created_at);
 with picked as (
 select d.id from pitacco_private.device_print_deliveries d join pitacco_private.device_print_sources j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 where d.store_id=p_store and d.device_id=p_device and d.state='pending' and r.enabled and pitacco_private.device_print_order_current(j.order_id,j.store_id,j.created_at)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled))
 order by d.created_at,d.id for update of d skip locked limit 100
 ) update pitacco_private.device_print_deliveries d set state='claimed',updated_at=clock_timestamp() from picked where d.id=picked.id;
 return query select (jsonb_populate_record(null::public.print_jobs,jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',j.order_id,'device_id',d.device_id,'sector',d.sector,'printer','Android','width',d.width,'state',d.state,'copy_no',1,'created_at',j.created_at,'updated_at',d.updated_at,'request_id','00000000-0000-0000-0000-000000000000','receipt',j.receipt||coalesce(c.contact,'{}'::jsonb),'receipt_text',''))).*
 from pitacco_private.device_print_deliveries d join pitacco_private.device_print_sources j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 left join lateral (
 select jsonb_strip_nulls(jsonb_build_object('phone',ct.phone_number,'localizer',ct.phone_localizer,'phone_localizer_expiration',ct.phone_expires_at)) as contact
 from public.orders o join public.deliveries dv on dv.order_id=o.id and dv.store_id=o.store_id
 join public.pitacco_delivery_customer_contacts ct on ct.delivery_id=dv.id and ct.store_id=dv.store_id
 where j.sector='balcao' and o.id=j.order_id and o.store_id=j.store_id and o.source='ifood'
 and o.status='accepted' and o.preparation_status<>'completed' and dv.source='ifood' and dv.logistics_provider='loja'
 and dv.status not in ('cancelada','entregue') and (ct.phone_expires_at is null or ct.phone_expires_at>now())
 order by ct.updated_at desc limit 1
 ) c on true
 where d.store_id=p_store and d.device_id=p_device and d.state in ('claimed','saved') and r.enabled and pitacco_private.device_print_order_current(j.order_id,j.store_id,j.created_at)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled))
 order by d.created_at,d.id limit 100;
end $claim$;
create or replace function public.pitacco_device_print_authorized_ids(p_store uuid,p_device uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $ids$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(d.id),'[]'::jsonb) from pitacco_private.device_print_deliveries d join pitacco_private.device_print_sources j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 where d.store_id=p_store and d.device_id=p_device and d.state in ('claimed','saved') and r.enabled and pitacco_private.device_print_order_current(j.order_id,j.store_id,j.created_at)
 and not exists(select 1 from public.print_devices p where p.store_id=d.store_id and p.device_id=d.device_id)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled)));
end $ids$;
create or replace function public.pitacco_begin_device_print(p_store uuid,p_device uuid,p_job uuid)
returns boolean language plpgsql security definer set search_path='' as $permit$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.stores where id=p_store for update;
 if not (public.pitacco_device_print_authorized_ids(p_store,p_device) ? p_job::text) then return false;end if;
 update pitacco_private.device_print_deliveries set permit_at=clock_timestamp(),updated_at=clock_timestamp()
 where id=p_job and store_id=p_store and device_id=p_device and state='saved' and permit_at is null;
 return found;
end $permit$;
create or replace function public.pitacco_ack_device_print(p_store uuid,p_device uuid,p_job uuid,p_state text)
returns void language plpgsql security definer set search_path='' as $ack$
declare d pitacco_private.device_print_deliveries%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_state is null or p_state not in ('saved','submitted','uncertain') then raise exception 'Estado inválido' using errcode='22023';end if;
 select * into d from pitacco_private.device_print_deliveries where id=p_job and store_id=p_store and device_id=p_device for update;
 if not found then raise exception 'Trabalho indisponível' using errcode='42501';end if;
 if d.state=p_state then return;end if;
 if not ((d.state='claimed' and p_state='saved') or (d.state='saved' and p_state='submitted' and d.permit_at is not null) or (d.state in ('claimed','saved') and p_state='uncertain')) then raise exception 'Transição inválida' using errcode='22023';end if;
 update pitacco_private.device_print_deliveries set state=p_state,updated_at=clock_timestamp() where id=d.id;
end $ack$;
revoke all on function public.pitacco_device_print_config(uuid,uuid),public.pitacco_set_device_print_route(uuid,uuid,text,text,integer,boolean,boolean),public.pitacco_claim_device_print(uuid,uuid),public.pitacco_device_print_authorized_ids(uuid,uuid),public.pitacco_begin_device_print(uuid,uuid,uuid),public.pitacco_ack_device_print(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_device_print_config(uuid,uuid),public.pitacco_set_device_print_route(uuid,uuid,text,text,integer,boolean,boolean),public.pitacco_claim_device_print(uuid,uuid),public.pitacco_device_print_authorized_ids(uuid,uuid),public.pitacco_begin_device_print(uuid,uuid,uuid),public.pitacco_ack_device_print(uuid,uuid,uuid,text) to authenticated;
notify pgrst,'reload schema';
commit;
