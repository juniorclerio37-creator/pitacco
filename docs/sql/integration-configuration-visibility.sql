-- Configuration visibility is NOT commercial approval and does not change release flags.
begin;
create table if not exists pitacco_private.integration_configuration_visibility(
 provider text primary key references pitacco_private.integration_provider_release(provider),
 visible boolean not null default false, revision bigint not null default 1,
 updated_at timestamptz not null default now()
);
create table if not exists pitacco_private.integration_configuration_visibility_audit(
 id uuid primary key default gen_random_uuid(), provider text not null references pitacco_private.integration_provider_release(provider),
 actor uuid not null, visible boolean not null, revision bigint not null, created_at timestamptz not null default now()
);
alter table pitacco_private.integration_configuration_visibility enable row level security;
alter table pitacco_private.integration_configuration_visibility_audit enable row level security;
revoke all on pitacco_private.integration_configuration_visibility,pitacco_private.integration_configuration_visibility_audit from public,anon,authenticated,service_role;
insert into pitacco_private.integration_configuration_visibility(provider)
select provider from pitacco_private.integration_provider_release on conflict do nothing;
create or replace function public.pitacco_owner_integration_visibility(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r pitacco_private.integration_configuration_visibility%rowtype;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into r from pitacco_private.integration_configuration_visibility where provider=p_provider;
 if not found then raise exception 'Fornecedor não suportado' using errcode='22023';end if;
 return jsonb_build_object('provider',r.provider,'visible',r.visible,'revision',r.revision);
end $f$;
create or replace function public.pitacco_owner_set_integration_visibility(p_provider text,p_visible boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_configuration_visibility%rowtype;
begin
 perform public.pitacco_owner_integration_visibility(p_provider);
 if p_visible is null or p_revision is null then raise exception 'Parâmetros inválidos' using errcode='22023';end if;
 select * into r from pitacco_private.integration_configuration_visibility where provider=p_provider for update;
 if r.revision is distinct from p_revision then raise exception 'Atualize a situação' using errcode='40001';end if;
 if r.visible is distinct from p_visible then
  update pitacco_private.integration_configuration_visibility set visible=p_visible,revision=revision+1,updated_at=now() where provider=p_provider returning * into r;
  insert into pitacco_private.integration_configuration_visibility_audit(provider,actor,visible,revision) values(r.provider,auth.uid(),r.visible,r.revision);
 end if;
 return jsonb_build_object('provider',r.provider,'visible',r.visible,'revision',r.revision);
end $f$;
create or replace function public.pitacco_merchant_integration_visibility(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(v.provider order by v.provider) from pitacco_private.integration_configuration_visibility v where v.visible),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_integration_visibility(text),public.pitacco_owner_set_integration_visibility(text,boolean,bigint),public.pitacco_merchant_integration_visibility(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_integration_visibility(text),public.pitacco_owner_set_integration_visibility(text,boolean,bigint),public.pitacco_merchant_integration_visibility(uuid) to authenticated;
commit;
