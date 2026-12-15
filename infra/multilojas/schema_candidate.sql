-- #409: candidate schema for disposable PostgreSQL rehearsal only.
-- Not an installed migration. No connection activation, credentials, legacy writes
-- or order imports. Promote only after live schema inventory and provider review.
-- Run as part of an explicit transaction on an isolated database.

create table pitacco_private.marketplace_connections_v2 (
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 provider text not null check (provider in ('ifood','99food')),
 environment text not null check (environment in ('production','sandbox')),
 external_shop_id text not null check (length(external_shop_id) between 1 and 200 and external_shop_id=btrim(external_shop_id)),
 slot smallint not null check (slot between 1 and 3),
 state text not null default 'pending' check (state in ('pending','authorized','paused','retired')),
 created_at timestamptz not null default now(),
 unique (provider, environment, external_shop_id),
 unique (id, store_id, provider, environment),
 check (provider<>'ifood' or external_shop_id ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'),
 check (provider<>'99food' or external_shop_id ~ '^[1-9][0-9]{0,18}$')
);
-- A paused or pending account occupies its slot. Retired records keep their
-- identity for historical orders; a new binding may reuse the vacated slot.
create unique index marketplace_connections_v2_slot
 on pitacco_private.marketplace_connections_v2(store_id,provider,environment,slot)
 where state<>'retired';

create table pitacco_private.marketplace_brand_revisions_v2 (
 revision uuid primary key default gen_random_uuid(),
 connection_id uuid not null,
 store_id uuid not null,
 provider text not null,
 environment text not null,
 name text not null check (length(btrim(name)) between 1 and 200 and name=btrim(name)),
 -- A content-addressed immutable object; never use arbitrary external URLs.
 logo_sha256 text check (logo_sha256 ~ '^[a-f0-9]{64}$'),
 created_at timestamptz not null default now(),
 foreign key (connection_id,store_id,provider,environment)
  references pitacco_private.marketplace_connections_v2(id,store_id,provider,environment),
 unique (revision,connection_id,store_id,provider,environment)
);
-- Immutable references for new orders only; populated by a future authorized
-- ingest adapter after verifying the provider's merchant identity.
create table pitacco_private.marketplace_order_identity_v2 (
 order_id uuid primary key references public.orders(id),
 connection_id uuid not null,
 store_id uuid not null,
 provider text not null,
 environment text not null,
 brand_revision uuid not null,
 external_order_id text not null check(length(external_order_id) between 1 and 200),
 created_at timestamptz not null default now(),
 foreign key (brand_revision,connection_id,store_id,provider,environment)
  references pitacco_private.marketplace_brand_revisions_v2(revision,connection_id,store_id,provider,environment),
 unique (connection_id, external_order_id)
);

-- Defense in depth: no API roles can read or write these tables directly.
alter table pitacco_private.marketplace_connections_v2 enable row level security;
alter table pitacco_private.marketplace_brand_revisions_v2 enable row level security;
alter table pitacco_private.marketplace_order_identity_v2 enable row level security;
revoke all on pitacco_private.marketplace_connections_v2,
 pitacco_private.marketplace_brand_revisions_v2,
 pitacco_private.marketplace_order_identity_v2 from public,anon,authenticated,service_role;
-- Future reviewed server-only functions must authorize tenant and provider,
-- lock the store during allocation, verify legacy authorization and order
-- ownership, and prohibit updates to historical brand snapshots. No RPC here.

-- Protect against attaching a verified connection to an unrelated order.
-- This guard also protects privileged internal callers against accidental cross-tenant writes.
create function pitacco_private.marketplace_order_identity_v2_guard()
 returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if tg_op<>'INSERT' then raise exception 'Historical marketplace identity is immutable'; end if;
 if not exists(select 1 from public.orders o where o.id=new.order_id
   and o.store_id=new.store_id and o.source::text=new.provider) then
  raise exception 'Marketplace order scope mismatch';
 end if;
 return new;
end $$;
revoke all on function pitacco_private.marketplace_order_identity_v2_guard() from public,anon,authenticated,service_role;
create trigger marketplace_order_identity_v2_guard
 before insert or update or delete on pitacco_private.marketplace_order_identity_v2
 for each row execute function pitacco_private.marketplace_order_identity_v2_guard();

create function pitacco_private.marketplace_brand_revision_v2_guard()
 returns trigger language plpgsql security invoker set search_path='' as $$
begin
 raise exception 'Historical marketplace brand revision is immutable';
end $$;
revoke all on function pitacco_private.marketplace_brand_revision_v2_guard() from public,anon,authenticated,service_role;
create trigger marketplace_brand_revision_v2_guard
 before update or delete on pitacco_private.marketplace_brand_revisions_v2
 for each row execute function pitacco_private.marketplace_brand_revision_v2_guard();
