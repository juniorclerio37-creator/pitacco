begin;
-- A store must be explicitly authorized in staging/production by the operator.
-- No default enablement and no authenticated client write privilege.
create table if not exists pitacco_private.android_print_pilot(
 store_id uuid primary key references public.stores(id) on delete cascade,
 enabled boolean not null default false
);
alter table pitacco_private.android_print_pilot enable row level security;
revoke all on pitacco_private.android_print_pilot from public,anon,authenticated;
create or replace function public.pitacco_android_print_enabled(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $enabled$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissao' using errcode='42501';end if;
 return exists(select 1 from pitacco_private.android_print_pilot where store_id=p_store and enabled);
end $enabled$;
revoke all on function public.pitacco_android_print_enabled(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_android_print_enabled(uuid) to authenticated;
create or replace function public.claim_print_jobs(p_store uuid,p_device uuid)
returns setof public.print_jobs language plpgsql security definer set search_path=''
as $function$
declare v_platform text;v_bound_at timestamptz;
begin
 if (select auth.uid()) is null or not public.is_store_manager(p_store) then raise exception 'Dispositivo nao autorizado' using errcode='42501';end if;
 -- Same per-store row lock as pitacco_switch_print_device/unbind.
 perform 1 from public.stores where id=p_store for update;
 select platform,bound_at into v_platform,v_bound_at from public.print_devices where store_id=p_store and device_id=p_device;
 if not found then raise exception 'Dispositivo nao autorizado';end if;
 if v_platform='android' and not public.pitacco_android_print_enabled(p_store) then raise exception 'Impressao Android indisponivel';end if;
 with picked as (
  select j.id from public.print_jobs j where j.store_id=p_store and j.state='pending' and j.device_id is null
   and pitacco_private.print_job_is_current(j)
   and (v_platform<>'android' or j.created_at>=v_bound_at)
  order by j.created_at,j.id for update skip locked limit 100
 ) update public.print_jobs j set device_id=p_device,state='claimed',updated_at=now()
 from picked where j.id=picked.id;
 return query
 select (pg_catalog.jsonb_populate_record(j,pg_catalog.jsonb_build_object('receipt',
   case when c.phone_number is not null or c.phone_localizer is not null then
     j.receipt || pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
       'phone',c.phone_number,'localizer',c.phone_localizer,'phone_localizer_expiration',c.phone_expires_at))
   else j.receipt end))).*
 from public.print_jobs j
 left join lateral (
   select ct.phone_number,ct.phone_localizer,ct.phone_expires_at
   from public.orders o
   join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
   join public.pitacco_delivery_customer_contacts ct on ct.delivery_id=d.id and ct.store_id=d.store_id
   where o.id=j.order_id and o.store_id=j.store_id and o.source='ifood' and o.status='accepted'
     and o.preparation_status<>'completed' and d.source='ifood' and d.logistics_provider='loja'
     and d.status not in ('cancelada','entregue')
     and (ct.phone_expires_at is null or ct.phone_expires_at>now())
   order by ct.updated_at desc limit 1
 ) c on true
 where j.store_id=p_store and j.device_id=p_device and j.state<>'submitted' and pitacco_private.print_job_is_current(j)
 and (v_platform<>'android' or j.created_at>=v_bound_at)
 order by (j.state in ('claimed','saved')) desc,j.created_at,j.id limit 100;
end
$function$;
revoke all on function public.claim_print_jobs(uuid,uuid) from public,anon;
grant execute on function public.claim_print_jobs(uuid,uuid) to authenticated;



-- Existing bound devices are Windows; the mobile client must never replace one
-- implicitly. A separate native device UUID is generated on the Android device.
alter table public.print_devices add column if not exists platform text not null default 'windows';
alter table public.print_devices drop constraint if exists print_devices_platform_check;
alter table public.print_devices add constraint print_devices_platform_check check(platform in ('windows','android'));

create or replace function public.pitacco_bind_android_print_device(p_store uuid,p_device uuid)
returns text language plpgsql security definer set search_path='' as $bind$
declare binding public.print_devices%rowtype;
begin
 if auth.uid() is null or p_device is null or not public.is_store_manager(p_store) then
  raise exception 'Dispositivo nao autorizado' using errcode='42501';
 end if;
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja nao encontrada';end if;
 if not public.pitacco_android_print_enabled(p_store) then raise exception 'Impressao Android indisponivel';end if;
 select * into binding from public.print_devices where store_id=p_store;
 if found then
  if binding.device_id=p_device and binding.platform='android' then return 'already_bound';end if;
  raise exception 'Desvincule explicitamente o dispositivo responsavel antes de vincular o Android';
 end if;
 if exists(select 1 from public.pitacco_windows_presence where store_id=p_store
  and last_seen_at>=clock_timestamp()-interval '90 seconds') then
  raise exception 'Windows conectado; mantenha a impressao no computador';
 end if;
 if exists(select 1 from public.print_jobs where store_id=p_store
  and state in ('claimed','saved','printing','uncertain')) then
  raise exception 'Resolva os trabalhos pendentes ou incertos antes de vincular';
 end if;
 insert into public.print_devices(store_id,device_id,bound_by,bound_at,platform)
 values(p_store,p_device,auth.uid(),now(),'android');
 return 'bound';
end $bind$;
revoke all on function public.pitacco_bind_android_print_device(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_android_print_device(uuid,uuid) to authenticated;

-- Preserve existing Windows explicit transfer behavior, including its lock.
create or replace function public.pitacco_switch_print_device(p_store uuid,p_device uuid)
returns text language plpgsql security definer set search_path='' as $switch$
declare v_old uuid;v_platform text;v_pending integer;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) or p_device is null then raise exception 'Sem permissao' using errcode='42501'; end if;
 perform 1 from public.stores where id=p_store for update;
 select device_id,platform into v_old,v_platform from public.print_devices where store_id=p_store;
 if v_old=p_device and v_platform='windows' then return 'already_bound'; end if;
 if v_old is not null then
  select count(*) into v_pending from public.print_jobs where store_id=p_store and device_id=v_old and state in ('claimed','saved','printing','uncertain');
  if v_pending>0 then raise exception 'Existem % trabalhos pendentes ou incertos no dispositivo anterior. Resolva antes de transferir.',v_pending;end if;
 end if;
 insert into public.print_devices(store_id,device_id,bound_by,bound_at,platform)
 values(p_store,p_device,auth.uid(),now(),'windows')
 on conflict(store_id) do update set device_id=excluded.device_id,bound_by=excluded.bound_by,bound_at=excluded.bound_at,platform='windows';
 return case when v_old is null then 'bound' else 'switched' end;
end $switch$;
revoke all on function public.pitacco_switch_print_device(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_switch_print_device(uuid,uuid) to authenticated;


-- Install the previously separate desktop unbind contract in the same migration,
-- so the fixture and a fresh deployment exercise the same device lifecycle.
create or replace function public.pitacco_unbind_print_device(p_store uuid,p_device uuid)
returns void language plpgsql security definer set search_path='' as $unbind$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) or p_device is null then
  raise exception 'Sem permissao' using errcode='42501';end if;
 perform 1 from public.stores where id=p_store for update;
 if exists(select 1 from public.print_jobs where store_id=p_store and device_id=p_device and state in ('claimed','saved','printing','uncertain')) then
  raise exception 'Ha impressoes pendentes; resolva antes de desvincular';end if;
 delete from public.print_devices where store_id=p_store and device_id=p_device;
end $unbind$;
revoke all on function public.pitacco_unbind_print_device(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_unbind_print_device(uuid,uuid) to authenticated;

-- A one-use permit survives a lost response, WebView reload, app restart and
-- failed ACK. Never expose a second permit for an uncertain send.
create table if not exists pitacco_private.android_print_send_permits(
 job_id uuid primary key references public.print_jobs(id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 device_id uuid not null,
 issued_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.android_print_send_permits enable row level security;
revoke all on pitacco_private.android_print_send_permits from public,anon,authenticated;
create or replace function public.pitacco_android_begin_print(p_store uuid,p_device uuid,p_job uuid)
returns boolean language plpgsql security definer set search_path='' as $permit$
declare j public.print_jobs%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then
  raise exception 'Dispositivo nao autorizado' using errcode='42501';
 end if;
 perform 1 from public.stores where id=p_store for update;
 if not public.pitacco_android_print_enabled(p_store) then raise exception 'Impressao Android indisponivel';end if;
 if not exists(select 1 from public.print_devices where store_id=p_store and device_id=p_device and platform='android') then
  raise exception 'Dispositivo nao autorizado' using errcode='42501';
 end if;
 select * into j from public.print_jobs where id=p_job and store_id=p_store and device_id=p_device for update;
 if not found or j.state<>'saved' or not pitacco_private.print_job_is_current(j) or j.created_at<(select bound_at from public.print_devices where store_id=p_store) then return false;end if;
 insert into pitacco_private.android_print_send_permits(job_id,store_id,device_id)
 values(p_job,p_store,p_device) on conflict(job_id) do nothing;
 return found;
end $permit$;
revoke all on function public.pitacco_android_begin_print(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_android_begin_print(uuid,uuid,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
