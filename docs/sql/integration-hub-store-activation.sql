-- Manager opt-in is separate from connector attestation and global release.
begin;
create table if not exists pitacco_private.integration_store_activation_audit(
 id uuid primary key default gen_random_uuid(),store_id uuid not null references public.stores(id) on delete cascade,
 provider text not null references pitacco_private.integration_provider_release(provider),actor uuid not null,enabled boolean not null,revision bigint not null,created_at timestamptz not null default now(),unique(store_id,provider,revision)
);
alter table pitacco_private.integration_store_activation_audit enable row level security;
revoke all on pitacco_private.integration_store_activation_audit from public,anon,authenticated,service_role;
create or replace function public.pitacco_merchant_integration_activate(p_store uuid,p_provider text,p_enabled boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_store_connection%rowtype;r pitacco_private.integration_provider_release%rowtype;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_enabled is null or p_revision is null then raise exception 'Parâmetros inválidos' using errcode='22023';end if;
 select * into r from pitacco_private.integration_provider_release where provider=p_provider for share;
 if not found then raise exception 'Parceiro indisponível' using errcode='22023';end if;
 select * into c from pitacco_private.integration_store_connection where store_id=p_store and provider=p_provider for update;
 if not found then raise exception 'Conexão não verificada' using errcode='22023';end if;
 if c.revision<>p_revision then raise exception 'Atualize a situação' using errcode='40001';end if;
 if p_enabled and not (r.connector_ready and r.production_approved and r.platform_enabled and c.store_eligible and c.connected and c.credentials_verified and c.capabilities && pitacco_private.integration_supported_capabilities(p_provider)) then raise exception 'Conexão indisponível' using errcode='22023';end if;
 if c.store_enabled is distinct from p_enabled then
 update pitacco_private.integration_store_connection set store_enabled=p_enabled,revision=revision+1,updated_at=now() where store_id=p_store and provider=p_provider returning * into c;
 insert into pitacco_private.integration_store_activation_audit(store_id,provider,actor,enabled,revision) values(p_store,p_provider,auth.uid(),p_enabled,c.revision);
 end if;
 return jsonb_build_object('provider',c.provider,'store_enabled',c.store_enabled,'revision',c.revision);
end $f$;
revoke all on function public.pitacco_merchant_integration_activate(uuid,text,boolean,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_integration_activate(uuid,text,boolean,bigint) to authenticated;
create or replace function public.pitacco_merchant_integration_catalog(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('provider',r.provider,'connector_ready',r.connector_ready,'production_approved',r.production_approved,'platform_enabled',r.platform_enabled,
 'store_eligible',coalesce(c.store_eligible,true),'connected',coalesce(c.connected,false),'credentials_verified',coalesce(c.credentials_verified,false),'store_enabled',coalesce(c.store_enabled,false),'revision',c.revision) order by r.provider)
 from pitacco_private.integration_provider_release r left join pitacco_private.integration_store_connection c on c.provider=r.provider and c.store_id=p_store
 where (r.connector_ready and r.production_approved and r.platform_enabled) or c.connected),'[]'::jsonb);
end $f$;
commit;
