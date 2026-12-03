-- Staging: independent automatic delivery per device and sector.
-- Preserve legacy Windows queues until the Windows client is migrated.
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
create table pitacco_private.device_print_deliveries(
 id uuid primary key default gen_random_uuid(),
 source_job_id uuid not null references public.print_jobs(id) on delete restrict,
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
 if p_platform is null or p_platform not in ('android','windows') or p_sector is null or p_sector not in ('balcao','pitacco_cozinha') or p_width is null or p_width not in (58,80) or p_enabled is null or (p_enabled and p_test_confirmed is distinct from true) then raise exception 'Configure e confirme a impressão de teste' using errcode='22023';end if;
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
-- Fan-out on original automatic job creation only. Explicit manual reprints
-- never fan out. Each destination gets its own durable UUID and permit.
create or replace function pitacco_private.fanout_device_print()
returns trigger language plpgsql security definer set search_path='' as $fanout$
begin
 if new.request_id is not null and new.request_id<>'00000000-0000-0000-0000-000000000000'::uuid then return new;end if;
 if new.copy_no<>1 then return new;end if;
 insert into pitacco_private.device_print_deliveries(source_job_id,store_id,device_id,sector,width)
 select new.id,new.store_id,r.device_id,new.sector,r.width
 from pitacco_private.device_print_routes r
 where r.store_id=new.store_id and r.sector=new.sector and r.enabled and new.created_at>=r.enabled_since
 and not exists(select 1 from public.print_devices p where p.store_id=r.store_id and p.device_id=r.device_id)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled))
 on conflict(source_job_id,device_id) do nothing;
 return new;
end $fanout$;
revoke all on function pitacco_private.fanout_device_print() from public,anon,authenticated,service_role;
create trigger fanout_device_print after insert on public.print_jobs for each row execute function pitacco_private.fanout_device_print();
create or replace function public.pitacco_claim_device_print(p_store uuid,p_device uuid)
returns setof public.print_jobs language plpgsql security definer set search_path='' as $claim$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.stores where id=p_store for update;
 if exists(select 1 from public.print_devices where store_id=p_store and device_id=p_device) then return;end if;
 update pitacco_private.device_print_deliveries d set state='discarded',updated_at=clock_timestamp()
 from public.print_jobs j where d.source_job_id=j.id and d.store_id=p_store and d.device_id=p_device and d.state='pending' and not pitacco_private.print_job_is_current(j);
 with picked as (
 select d.id from pitacco_private.device_print_deliveries d join public.print_jobs j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 where d.store_id=p_store and d.device_id=p_device and d.state='pending' and r.enabled and pitacco_private.print_job_is_current(j)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled))
 order by d.created_at,d.id for update of d skip locked limit 100
 ) update pitacco_private.device_print_deliveries d set state='claimed',updated_at=clock_timestamp() from picked where d.id=picked.id;
 return query select (jsonb_populate_record(j,jsonb_build_object('id',d.id,'device_id',d.device_id,'width',d.width,'state',d.state,'copy_no',1))).*
 from pitacco_private.device_print_deliveries d join public.print_jobs j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 where d.store_id=p_store and d.device_id=p_device and d.state in ('claimed','saved') and r.enabled and pitacco_private.print_job_is_current(j)
 and (r.platform<>'android' or exists(select 1 from pitacco_private.android_print_pilot p where p.store_id=r.store_id and p.enabled))
 order by d.created_at,d.id limit 100;
end $claim$;
create or replace function public.pitacco_device_print_authorized_ids(p_store uuid,p_device uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $ids$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(d.id),'[]'::jsonb) from pitacco_private.device_print_deliveries d join public.print_jobs j on j.id=d.source_job_id
 join pitacco_private.device_print_routes r on r.store_id=d.store_id and r.device_id=d.device_id and r.sector=d.sector
 where d.store_id=p_store and d.device_id=p_device and d.state in ('claimed','saved') and r.enabled and pitacco_private.print_job_is_current(j)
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
