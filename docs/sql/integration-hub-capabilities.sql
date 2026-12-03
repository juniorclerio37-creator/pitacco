-- Staged: shared store capabilities. No existing integration or payment settings are rewritten.
begin;
create table if not exists pitacco_private.integration_store_connection(
 store_id uuid not null references public.stores(id) on delete cascade,
 provider text not null references pitacco_private.integration_provider_release(provider),
 store_eligible boolean not null default false,
 connected boolean not null default false,
 credentials_verified boolean not null default false,
 store_enabled boolean not null default false,
 capabilities text[] not null default '{}',
 revision bigint not null default 1,
 updated_at timestamptz not null default now(),
 primary key(store_id,provider),
 check(not credentials_verified or connected),
 check(not store_enabled or (connected and credentials_verified and store_eligible))
);
alter table pitacco_private.integration_store_connection enable row level security;
revoke all on pitacco_private.integration_store_connection from public,anon,authenticated,service_role;
-- Only the trusted connector implementation may attest verified capabilities.
-- This overlay deliberately exposes no credential or attestation write endpoint.
create or replace function pitacco_private.integration_supported_capabilities(p_provider text)
returns text[] language sql immutable set search_path='' as $f$
 select case
 when p_provider in ('pagbank','mercado-pago','infinitepay') then array['payment.pix_online','payment.card_online']::text[]
 when p_provider in ('99entrega','ifood-shipping','uber-direct','lalamove') then array['delivery.quote','delivery.dispatch','delivery.track','delivery.cancel']::text[]
 when p_provider in ('99food','keeta') then array['marketplace.orders']::text[]
 when p_provider='whatsapp' then array['communication.messages']::text[]
 else '{}'::text[] end
$f$;
revoke all on function pitacco_private.integration_supported_capabilities(text) from public,anon,authenticated,service_role;

create or replace function pitacco_private.integration_effective_capabilities(p_store uuid)
returns table(provider text,capability text) language sql stable set search_path='' as $f$
 select distinct r.provider, cap.value
 from pitacco_private.integration_provider_release r
 join pitacco_private.integration_store_connection c on c.provider=r.provider and c.store_id=p_store
 cross join lateral unnest(c.capabilities) cap(value)
 where r.connector_ready and r.production_approved and r.platform_enabled
 and c.store_eligible and c.connected and c.credentials_verified and c.store_enabled
 and cap.value=any(pitacco_private.integration_supported_capabilities(r.provider))
$f$;
revoke all on function pitacco_private.integration_effective_capabilities(uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_merchant_integration_capabilities(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('provider',c.provider,'capability',c.capability) order by c.provider,c.capability) from pitacco_private.integration_effective_capabilities(p_store) c),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_merchant_integration_capabilities(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_merchant_integration_capabilities(uuid) to authenticated;

-- Existing legacy connections stay independent until migrated and verified.
create or replace function public.pitacco_merchant_integration_catalog(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('provider',r.provider,'connector_ready',r.connector_ready,'production_approved',r.production_approved,'platform_enabled',r.platform_enabled,
 'store_eligible',coalesce(c.store_eligible,true),'connected',coalesce(c.connected,false),'credentials_verified',coalesce(c.credentials_verified,false),'store_enabled',coalesce(c.store_enabled,false)) order by r.provider)
 from pitacco_private.integration_provider_release r left join pitacco_private.integration_store_connection c on c.provider=r.provider and c.store_id=p_store
 where (r.connector_ready and r.production_approved and r.platform_enabled) or c.connected),'[]'::jsonb);
end $f$;
commit;
