begin;
-- Central, tenant-scoped preference; existing shops default to disabled.
create table if not exists pitacco_private.store_delivery_print_preferences(
 store_id uuid primary key references public.stores(id) on delete cascade,
 highlight boolean not null default false,
 updated_at timestamptz not null default now()
);
alter table pitacco_private.store_delivery_print_preferences enable row level security;
revoke all on pitacco_private.store_delivery_print_preferences from public,anon,authenticated,service_role;
create or replace function public.pitacco_store_delivery_print_status(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select highlight from pitacco_private.store_delivery_print_preferences where store_id=p_store),false);
end $$;
create or replace function public.pitacco_set_store_delivery_print(p_store uuid,p_enabled boolean)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) or p_enabled is null then raise exception 'Sem permissão ou configuração inválida' using errcode='42501';end if;
 insert into pitacco_private.store_delivery_print_preferences as p(store_id,highlight)
 values(p_store,p_enabled) on conflict(store_id) do update set highlight=excluded.highlight,updated_at=clock_timestamp()
 where p.highlight is distinct from excluded.highlight;
 return p_enabled;
end $$;
revoke all on function public.pitacco_store_delivery_print_status(uuid),public.pitacco_set_store_delivery_print(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_store_delivery_print_status(uuid),public.pitacco_set_store_delivery_print(uuid,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
