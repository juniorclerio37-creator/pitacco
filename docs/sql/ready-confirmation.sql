-- Optional kitchen confirmation per store. Existing stores remain disabled.
begin;
create table if not exists public.pitacco_ready_confirmation_settings (
 store_id uuid primary key references public.stores(id) on delete cascade,
 enabled boolean not null default false
);
alter table public.pitacco_ready_confirmation_settings enable row level security;
revoke all on public.pitacco_ready_confirmation_settings from public,anon,authenticated;
create or replace function public.pitacco_store_ready_confirmation(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or not public.is_store_manager(p_store) then
  raise exception 'Sem autorização para consultar esta loja' using errcode='42501';
 end if;
 return coalesce((select enabled from public.pitacco_ready_confirmation_settings where store_id=p_store),false);
end $$;
create or replace function public.pitacco_save_store_ready_confirmation(p_store uuid,p_enabled boolean)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or not public.is_store_manager(p_store) then
  raise exception 'Sem autorização para configurar esta loja' using errcode='42501';
 end if;
 if p_enabled is null then raise exception 'Informe a configuração' using errcode='22023'; end if;
 insert into public.pitacco_ready_confirmation_settings(store_id,enabled) values(p_store,p_enabled)
 on conflict(store_id) do update set enabled=excluded.enabled;
 insert into public.operation_audit(store_id,actor,action,details)
 values(p_store,(select auth.uid()),'store_ready_confirmation_changed',pg_catalog.jsonb_build_object('enabled',p_enabled));
 return p_enabled;
end $$;
revoke all on function public.pitacco_store_ready_confirmation(uuid) from public,anon;
revoke all on function public.pitacco_save_store_ready_confirmation(uuid,boolean) from public,anon;
grant execute on function public.pitacco_store_ready_confirmation(uuid) to authenticated;
grant execute on function public.pitacco_save_store_ready_confirmation(uuid,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
