-- Integration Hub staged overlay. No changes to legacy connections or billing.
begin;
create table if not exists pitacco_private.integration_provider_release(
 provider text primary key check(provider in ('99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp')),
 connector_ready boolean not null default false,
 production_approved boolean not null default false,
 platform_enabled boolean not null default false,
 revision bigint not null default 1,
 updated_at timestamptz not null default now(),
 check(not platform_enabled or (connector_ready and production_approved))
);
alter table pitacco_private.integration_provider_release enable row level security;
revoke all on pitacco_private.integration_provider_release from public,anon,authenticated;
insert into pitacco_private.integration_provider_release(provider)
select unnest(array['99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp'])
on conflict(provider) do nothing;
create table if not exists pitacco_private.integration_release_audit(
 id uuid primary key default gen_random_uuid(),provider text not null references pitacco_private.integration_provider_release(provider),
 actor_id uuid not null, enabled boolean not null, revision bigint not null, created_at timestamptz not null default now()
);
alter table pitacco_private.integration_release_audit enable row level security;
revoke all on pitacco_private.integration_release_audit from public,anon,authenticated;

create or replace function public.pitacco_owner_integration_catalog()
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce((public.pitacco_control_access()->>'owner')::boolean,false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('provider',r.provider,'connector_ready',r.connector_ready,'production_approved',r.production_approved,'platform_enabled',r.platform_enabled,'revision',r.revision) order by r.provider) from pitacco_private.integration_provider_release r),'[]'::jsonb);
end $f$;

create or replace function public.pitacco_owner_integration_release(p_provider text,p_enabled boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_provider_release%rowtype; actor uuid:=auth.uid();
begin
 if actor is null or not coalesce((public.pitacco_control_access()->>'owner')::boolean,false) or auth.jwt()->>'aal' is distinct from 'aal2'
 or not exists(select 1 from auth.sessions s join auth.users u on u.id=s.user_id where s.user_id=actor and s.id::text=auth.jwt()->>'session_id' and (u.banned_until is null or u.banned_until<=now())) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_enabled is null or p_revision is null then raise exception 'Parâmetros inválidos' using errcode='22023';end if;
 select * into r from pitacco_private.integration_provider_release where provider=p_provider for update;
 if not found then raise exception 'Fornecedor não suportado' using errcode='22023';end if;
 if r.revision<>p_revision then raise exception 'Atualize a situação' using errcode='40001';end if;
 if p_enabled and not(r.connector_ready and r.production_approved) then raise exception 'Conector ou homologação pendente' using errcode='22023';end if;
 if r.platform_enabled is distinct from p_enabled then
  update pitacco_private.integration_provider_release set platform_enabled=p_enabled,revision=revision+1,updated_at=now() where provider=p_provider returning * into r;
  insert into pitacco_private.integration_release_audit(provider,actor_id,enabled,revision) values(r.provider,actor,p_enabled,r.revision);
 end if;
 return jsonb_build_object('provider',r.provider,'connector_ready',r.connector_ready,'production_approved',r.production_approved,'platform_enabled',r.platform_enabled,'revision',r.revision);
end $f$;

-- Only new, approved connectors are exposed. Store connections will be added by each
-- real connector; no false connection or automatic opt-in is generated here.
create or replace function public.pitacco_merchant_integration_catalog(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('provider',r.provider,'connector_ready',r.connector_ready,'production_approved',r.production_approved,'platform_enabled',r.platform_enabled,'store_eligible',true,'connected',false,'credentials_verified',false,'store_enabled',false) order by r.provider)
 from pitacco_private.integration_provider_release r where r.connector_ready and r.production_approved and r.platform_enabled),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_integration_catalog(),public.pitacco_owner_integration_release(text,boolean,bigint),public.pitacco_merchant_integration_catalog(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_owner_integration_catalog(),public.pitacco_owner_integration_release(text,boolean,bigint),public.pitacco_merchant_integration_catalog(uuid) to authenticated;
commit;
