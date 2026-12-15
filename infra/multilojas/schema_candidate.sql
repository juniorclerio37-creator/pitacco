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

-- Private metadata for a raster object independently validated and written by
-- the future trusted storage adapter. This is NOT an upload endpoint.
create table pitacco_private.marketplace_logo_assets_v2 (
 connection_id uuid not null,
 store_id uuid not null,
 provider text not null,
 environment text not null,
 sha256 text not null check (sha256 ~ '^[a-f0-9]{64}$'),
 mime text not null check (mime in ('image/png','image/jpeg','image/webp')),
 size_bytes integer not null check (size_bytes between 1 and 5242880),
 created_at timestamptz not null default now(),
 primary key (connection_id,sha256),
 foreign key (connection_id,store_id,provider,environment)
 references pitacco_private.marketplace_connections_v2(id,store_id,provider,environment)
);
alter table pitacco_private.marketplace_logo_assets_v2 enable row level security;
revoke all on pitacco_private.marketplace_logo_assets_v2 from public,anon,authenticated,service_role;
create trigger marketplace_logo_asset_v2_guard
 before update or delete on pitacco_private.marketplace_logo_assets_v2
 for each row execute function pitacco_private.marketplace_brand_revision_v2_guard();

create table pitacco_private.marketplace_brand_current_v2 (
 connection_id uuid primary key,
 store_id uuid not null,
 provider text not null,
 environment text not null,
 revision uuid not null,
 foreign key (revision,connection_id,store_id,provider,environment)
 references pitacco_private.marketplace_brand_revisions_v2(revision,connection_id,store_id,provider,environment)
);
alter table pitacco_private.marketplace_brand_current_v2 enable row level security;
revoke all on pitacco_private.marketplace_brand_current_v2 from public,anon,authenticated,service_role;

-- Transactional compare-and-swap for the current revision. No public RPC, no
-- SECURITY DEFINER, and no grants to API roles. The eventual adapter must
-- verify the authenticated manager separately, and bind p_store to that scope.
create function pitacco_private.marketplace_brand_save_v2(
 p_store uuid,p_connection uuid,p_expected uuid,p_name text,p_logo_action text,p_logo_sha text
) returns uuid language plpgsql security invoker set search_path='' as $$
declare
 c pitacco_private.marketplace_connections_v2%rowtype;
 current_revision uuid;
 old_sha text;
 next_sha text;
 next_revision uuid;
begin
 select * into c from pitacco_private.marketplace_connections_v2
  where id=p_connection and store_id=p_store and state in ('authorized','paused')
  for update;
 if not found then raise exception 'Marketplace connection unavailable'; end if;
 if p_name is null or length(btrim(p_name)) not between 1 and 200
  or p_name<>btrim(p_name) or p_name ~ '[[:cntrl:]]' then
  raise exception 'Invalid brand name';
 end if;
 select cur.revision,r.logo_sha256 into current_revision,old_sha
  from pitacco_private.marketplace_brand_current_v2 cur
  join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=cur.revision
  where cur.connection_id=c.id;
 if current_revision is distinct from p_expected then raise exception 'Brand revision conflict'; end if;
 case p_logo_action
 when 'keep' then
  if p_logo_sha is not null then raise exception 'Unexpected logo digest'; end if;
  next_sha:=old_sha;
 when 'remove' then
  if p_logo_sha is not null then raise exception 'Unexpected logo digest'; end if;
  next_sha:=null;
 when 'replace' then
  if p_logo_sha is null or not exists(
   select 1 from pitacco_private.marketplace_logo_assets_v2 a
    where a.connection_id=c.id and a.store_id=c.store_id and a.provider=c.provider
     and a.environment=c.environment and a.sha256=p_logo_sha
  ) then raise exception 'Verified logo unavailable'; end if;
  next_sha:=p_logo_sha;
 else raise exception 'Invalid logo action';
 end case;
 insert into pitacco_private.marketplace_brand_revisions_v2
  (connection_id,store_id,provider,environment,name,logo_sha256)
 values(c.id,c.store_id,c.provider,c.environment,p_name,next_sha)
 returning revision into next_revision;
 insert into pitacco_private.marketplace_brand_current_v2
  (connection_id,store_id,provider,environment,revision)
 values(c.id,c.store_id,c.provider,c.environment,next_revision)
 on conflict(connection_id) do update set revision=excluded.revision;
 return next_revision;
end $$;
revoke all on function pitacco_private.marketplace_brand_save_v2(uuid,uuid,uuid,text,text,text)
 from public,anon,authenticated,service_role;

-- Dedicated private bucket for canonical PNG objects. This remains part of
-- the rollback-only candidate, not a production migration.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
 values('pitacco-marketplace-logos','pitacco-marketplace-logos',false,5242880,array['image/png']::text[]);
-- Restrictive even if an existing permissive media policy matches the path.
-- The backend's service-role Storage client must be separately authorized.
create policy marketplace_logos_no_direct_client_access_v2 on storage.objects
 as restrictive for all to anon,authenticated
 using (bucket_id <> 'pitacco-marketplace-logos')
 with check (bucket_id <> 'pitacco-marketplace-logos');
