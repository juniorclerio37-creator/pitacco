-- Inert durable refresh reservation foundation. No Data API endpoint or grants.
-- Do not call from a worker until atomic credential publication and historical
-- payment reconciliation are implemented and reviewed.
begin;
create table if not exists pitacco_private.mp_production_refresh_claim(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references pitacco_private.mp_production_oauth_connection(store_id) on delete restrict,
 merchant_user_id text not null check(merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 platform_revision bigint not null check(platform_revision>0),
 credential_revision bigint not null check(credential_revision>0),
 expires_at timestamptz not null,
 claimed_at timestamptz not null default now(),
 unique(store_id,credential_revision)
);
alter table pitacco_private.mp_production_refresh_claim enable row level security;
revoke all on pitacco_private.mp_production_refresh_claim from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_production_refresh_reserve(p_store uuid)
returns uuid language plpgsql security invoker set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype;
declare claim_id uuid;
begin
 -- Same transaction lock used by existing OAuth pilot.
 perform pg_catalog.pg_advisory_xact_lock(51888595,1);
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store for update;
 if not found or c.expires_at>now()+interval '7 days'
 or not exists(select 1 from pitacco_private.mp_production_pilot p where p.singleton and p.enabled and p.store_id=c.store_id and p.expected_merchant_user_id=c.merchant_user_id)
 or not exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id=c.store_id and v.revision=c.credential_revision and v.revoked_at is null)
 or not exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revision=c.platform_revision and v.revoked_at is null)
 then return null;end if;
 -- Never steal an old reservation on timeout. A crashed worker might have
 -- consumed the remote refresh token; recovery requires an explicit procedure.
 insert into pitacco_private.mp_production_refresh_claim(store_id,merchant_user_id,platform_revision,credential_revision,expires_at)
 values(c.store_id,c.merchant_user_id,c.platform_revision,c.credential_revision,c.expires_at)
 on conflict(store_id,credential_revision) do nothing returning id into claim_id;
 return claim_id;
end $f$;
revoke all on function pitacco_private.mp_production_refresh_reserve(uuid) from public,anon,authenticated,service_role;
commit;
