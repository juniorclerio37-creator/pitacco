-- Staged vault storage. No raw credential, key material, or public read/write RPC.
begin;
create table if not exists pitacco_private.integration_credential_vault(
 id uuid primary key default gen_random_uuid(),
 provider text not null check(provider in ('99food','99entrega','uber-direct','lalamove','pagbank','mercado-pago','asaas','ifood','ifood-shipping','firebase','sendpulse','whatsapp','google-maps','geoapify','infinitepay','keeta','sms')),
 environment text not null check(environment in ('sandbox','production')),
 store_id uuid references public.stores(id) on delete cascade,
 revision bigint not null check(revision between 1 and 9007199254740991),
 key_id text not null check(key_id ~ '^[a-zA-Z0-9_-]{1,64}$'),
 iv text not null check(iv ~ '^[A-Za-z0-9+/]{16}$'),
 ciphertext text not null check(length(ciphertext) between 24 and 43712 and ciphertext ~ '^[A-Za-z0-9+/]+={0,2}$'),
 created_at timestamptz not null default now(),
 revoked_at timestamptz
);
create unique index if not exists integration_vault_global_revision on pitacco_private.integration_credential_vault(provider,environment,revision) where store_id is null;
create unique index if not exists integration_vault_store_revision on pitacco_private.integration_credential_vault(store_id,provider,environment,revision) where store_id is not null;
alter table pitacco_private.integration_credential_vault enable row level security;
revoke all on pitacco_private.integration_credential_vault from public,anon,authenticated,service_role;
-- The future trusted server writer must validate caller, connector, scope and revision,
-- encrypt before insertion and publish verified capabilities atomically.
-- No grants to the browser or generic service-role RPC until that path is reviewed.
commit;
