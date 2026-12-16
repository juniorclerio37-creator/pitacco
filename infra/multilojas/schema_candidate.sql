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

-- Staged ingestion helper. Caller must verify the official event and persist
-- the order in the same transaction before calling. No client grants.
create function pitacco_private.marketplace_bind_order_v2(
 p_order uuid,p_store uuid,p_provider text,p_environment text,
 p_external_shop text,p_external_order text
) returns jsonb language plpgsql security invoker set search_path='' as $bind_marketplace$
declare
 c pitacco_private.marketplace_connections_v2%rowtype;
 o public.orders%rowtype;
 old_identity pitacco_private.marketplace_order_identity_v2%rowtype;
 chosen uuid;
 result jsonb;
begin
 if p_provider is null or p_provider not in ('ifood','99food')
  or p_environment is distinct from 'production'
  or p_external_order is null or length(p_external_order) not between 1 and 200
  or p_external_shop is null then
  raise exception 'Invalid marketplace scope';
 end if;
 -- Brand saves and identity assignment use the same connection row lock.
 select * into c from pitacco_private.marketplace_connections_v2
 where store_id=p_store and provider=p_provider and environment=p_environment
  and external_shop_id=p_external_shop for update;
 if not found then raise exception 'Marketplace connection unavailable'; end if;
 select * into o from public.orders where id=p_order and store_id=p_store
  and source::text=p_provider for update;
 if not found then raise exception 'Marketplace order scope mismatch'; end if;
 if (o.receipt->>'external_order_id') is distinct from p_external_order
  or (p_provider='ifood' and (
    (o.receipt ? 'merchant_id' and o.receipt->>'merchant_id' is distinct from p_external_shop)
    or (not (o.receipt ? 'merchant_id') and not exists(
      select 1 from pitacco_private.ifood_order_links l
      where l.order_id=p_order and l.external_id::text=p_external_order
       and l.merchant_id::text=p_external_shop))
    or coalesce(o.receipt->>'ifood_test','false') not in ('false','0')))
  or (p_provider='99food' and o.receipt->>'provider_shop_id' is distinct from p_external_shop)
  or (p_provider='99food' and (o.receipt->>'environment') is distinct from p_environment)
  or (p_provider='ifood' and coalesce(o.receipt->>'environment','production')<>'production')
  or coalesce(o.receipt->>'is_test','false') not in ('false','0')
  or coalesce(o.receipt->>'test','false') not in ('false','0')
  or coalesce(o.receipt->>'test_only','false') not in ('false','0')
  or coalesce(o.receipt->>'provider_sandbox','false') not in ('false','0') then
  raise exception 'Marketplace receipt scope mismatch';
 end if;
 select * into old_identity from pitacco_private.marketplace_order_identity_v2 where order_id=p_order;
 if found then
  if old_identity.connection_id<>c.id or old_identity.external_order_id<>p_external_order then
   raise exception 'Marketplace historical identity conflict';
  end if;
  chosen:=old_identity.brand_revision;
 else
  if c.state<>'authorized' then raise exception 'Marketplace connection not active'; end if;
  select revision into chosen from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id;
  if chosen is null then raise exception 'Marketplace brand unavailable'; end if;
  insert into pitacco_private.marketplace_order_identity_v2
   (order_id,connection_id,store_id,provider,environment,brand_revision,external_order_id)
  values(p_order,c.id,c.store_id,c.provider,c.environment,chosen,p_external_order);
 end if;
 select jsonb_build_object('marketplace_connection_id',c.id,'marketplace_identity',
   jsonb_build_object('connection_id',c.id,'provider',c.provider,'name',r.name,
    'logo_revision',case when r.logo_sha256 is not null then r.revision else null end))
 into result from pitacco_private.marketplace_brand_revisions_v2 r
 where r.revision=chosen and r.connection_id=c.id;
 return result;
end $bind_marketplace$;
revoke all on function pitacco_private.marketplace_bind_order_v2(uuid,uuid,text,text,text,text)
 from public,anon,authenticated,service_role;

-- Staged iFood adapter. Disabled by default, including for stores with legacy
-- production connections. Do not enable until the event/print pipeline audit.
create table pitacco_private.marketplace_intake_rollout_v2 (
 store_id uuid not null references public.stores(id),
 provider text not null check(provider in ('ifood','99food')),
 enabled boolean not null default false,
 primary key(store_id,provider)
);
alter table pitacco_private.marketplace_intake_rollout_v2 enable row level security;
revoke all on pitacco_private.marketplace_intake_rollout_v2 from public,anon,authenticated,service_role;

-- Called only by the trusted iFood completion transaction, AFTER the existing
-- event lease and merchant authorization checks. Never a browser endpoint.
-- Returns the receipt projection; does not enqueue printing or alter finances.
create function pitacco_private.marketplace_ifood_intake_v2(
 p_order uuid,p_store uuid,p_merchant uuid,p_external_order uuid
) returns jsonb language plpgsql security invoker set search_path='' as $ifood_intake$
declare
 result jsonb;
begin
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
    where store_id=p_store and provider='ifood' and enabled) then
  return null;
 end if;
 if not exists(select 1 from pitacco_private.ifood_merchants m
    where m.store_id=p_store and m.merchant_id=p_merchant
     and m.enabled and not m.test_only) then
  raise exception 'iFood merchant authorization unavailable';
 end if;
 result:=pitacco_private.marketplace_bind_order_v2(p_order,p_store,'ifood','production',
  p_merchant::text,p_external_order::text);
 return result;
end $ifood_intake$;
revoke all on function pitacco_private.marketplace_ifood_intake_v2(uuid,uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Exact 99Food production authorization scope. No credentials are stored here.
-- Populate only from an officially verified provider binding, never from an event.
create table pitacco_private.marketplace_99food_scope_v2 (
 connection_id uuid primary key,
 store_id uuid not null,
 provider text not null default '99food' check(provider='99food'),
 environment text not null default 'production' check(environment='production'),
 app_id text not null check(app_id ~ '^[1-9][0-9]{0,18}$'),
 app_shop_id text not null check(length(app_shop_id) between 1 and 200 and app_shop_id=btrim(app_shop_id)),
 enabled boolean not null default false,
 foreign key(connection_id,store_id,provider,environment)
  references pitacco_private.marketplace_connections_v2(id,store_id,provider,environment),
 unique(app_id,app_shop_id)
);
alter table pitacco_private.marketplace_99food_scope_v2 enable row level security;
revoke all on pitacco_private.marketplace_99food_scope_v2 from public,anon,authenticated,service_role;

-- Staged bridge; not a replacement for signed webhook verification,
-- official detail retrieval, financial admission, or delivery rules.
-- Only the trusted admission transaction may invoke this after its checks.
create function pitacco_private.marketplace_99food_intake_v2(
 p_order uuid,p_store uuid,p_app text,p_app_shop text,p_shop text,p_external_order text
) returns jsonb language plpgsql security invoker set search_path='' as $food99_intake$
declare
 c uuid;
 receipt jsonb;
begin
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
    where store_id=p_store and provider='99food' and enabled) then
  return null;
 end if;
 if p_external_order is null or p_external_order !~ '^[1-9][0-9]{0,18}$'
  or p_external_order::numeric>9223372036854775807 then
  raise exception '99Food invalid order identity';
 end if;
 select s.connection_id into c
 from pitacco_private.marketplace_99food_scope_v2 s
 join pitacco_private.marketplace_connections_v2 m on m.id=s.connection_id
 where s.store_id=p_store and s.app_id=p_app and s.app_shop_id=p_app_shop
  and m.external_shop_id=p_shop and m.state='authorized' and s.enabled
 for share of s;
 if not found then raise exception '99Food merchant authorization unavailable'; end if;
 select o.receipt into receipt from public.orders o where o.id=p_order
  and o.store_id=p_store and o.source='99food';
 if not found or receipt->>'provider_app_id' is distinct from p_app
  or receipt->>'provider_app_shop_id' is distinct from p_app_shop
  or receipt->'is_test' is distinct from 'false'::jsonb
  or receipt->'test' is distinct from 'false'::jsonb
  or receipt->'provider_sandbox' is distinct from 'false'::jsonb then
  raise exception '99Food receipt authorization scope mismatch';
 end if;
 return pitacco_private.marketplace_bind_order_v2(p_order,p_store,'99food','production',p_shop,p_external_order);
end $food99_intake$;
revoke all on function pitacco_private.marketplace_99food_intake_v2(uuid,uuid,text,text,text,text)
 from public,anon,authenticated,service_role;

-- Trusted completion adapter: call after the existing iFood completion RPC
-- in the same transaction and before publishing a new print job. Do not use
-- this as a backfill: the caller must prove the order was newly admitted.
create function pitacco_private.marketplace_ifood_project_new_order_v2(
 p_event uuid,p_order uuid,p_store uuid,p_merchant uuid,p_external_order uuid
) returns boolean language plpgsql security invoker set search_path='' as $ifood_project$
declare
 projection jsonb;
begin
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
   where store_id=p_store and provider='ifood' and enabled) then return false; end if;
 if not exists(select 1 from pitacco_private.ifood_events e
  join pitacco_private.ifood_order_links l on l.external_id=e.order_id and l.merchant_id=e.merchant_id
  join pitacco_private.ifood_merchants m on m.merchant_id=l.merchant_id
  where e.id=p_event and e.done_at is not null and l.order_id=p_order
   and e.order_id=p_external_order and e.merchant_id=p_merchant
   and m.store_id=p_store and m.enabled and not m.test_only) then
  raise exception 'iFood durable order link unavailable';
 end if;
 projection:=pitacco_private.marketplace_ifood_intake_v2(p_order,p_store,p_merchant,p_external_order);
 if projection is null then raise exception 'iFood identity projection unavailable'; end if;
 update public.orders set receipt=receipt||projection
 where id=p_order and store_id=p_store and source='ifood'
  and coalesce(receipt->>'ifood_test','false')='false';
 if not found then raise exception 'iFood order projection scope mismatch'; end if;
 return true;
end $ifood_project$;
revoke all on function pitacco_private.marketplace_ifood_project_new_order_v2(uuid,uuid,uuid,uuid,uuid)
 from public,anon,authenticated,service_role;

-- Staged bridge after a new 99Food admission. The caller must have validated
-- the event signature and the official order detail in the existing pipeline.
-- The admission record and immutable identity must commit together.
create function pitacco_private.marketplace_99food_project_new_order_v2(
 p_order uuid,p_store uuid,p_app text,p_app_shop text,p_shop text,
 p_external_order text,p_request uuid,p_digest text
) returns boolean language plpgsql security invoker set search_path='' as $food99_project$
declare
 projection jsonb;
begin
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
   where store_id=p_store and provider='99food' and enabled) then return false; end if;
 if not exists(select 1 from pitacco_private.food99_production_admissions a
  where a.store_id=p_store and a.order_id=p_order and a.provider_order_id=p_external_order
   and a.request_id=p_request and a.event_digest=p_digest) then
  raise exception '99Food durable admission unavailable';
 end if;
 projection:=pitacco_private.marketplace_99food_intake_v2(
  p_order,p_store,p_app,p_app_shop,p_shop,p_external_order);
 if projection is null then raise exception '99Food identity projection unavailable'; end if;
 update public.orders set receipt=receipt||projection
 where id=p_order and store_id=p_store and source='99food'
  and receipt->>'environment'='production';
 if not found then raise exception '99Food order projection scope mismatch'; end if;
 return true;
end $food99_project$;
revoke all on function pitacco_private.marketplace_99food_project_new_order_v2(uuid,uuid,text,text,text,text,uuid,text)
 from public,anon,authenticated,service_role;

-- Harden the existing authorized iFood request RPC, preserving its permission
-- checks, merchant advisory lock and store row lock. Rehearsal only.
-- The union counts linked (including paused) and pending merchants once.
-- The candidate merchant itself is excluded to permit retries without
-- consuming a second slot. Existing approvals retain their own hard cap.
do $ifood_capacity_patch$
declare
 definition text;
 old_guard constant text:=' if (select count(*) from pitacco_private.ifood_central_requests where store_id=p_store and state in (''pending'',''awaiting'') and merchant_id<>p_merchant)>=3 then raise exception ''Limite de solicitações pendentes atingido''; end if;';
 new_guard constant text:=' if (select count(*) from (
  select merchant_id from pitacco_private.ifood_merchants where store_id=p_store and not test_only and merchant_id<>p_merchant
  union
  select merchant_id from pitacco_private.ifood_central_requests where store_id=p_store and state in (''pending'',''awaiting'') and merchant_id<>p_merchant
 ) occupied)>=3 then raise exception ''Limite de contas iFood atingido''; end if;';
begin
 select pg_get_functiondef('public.pitacco_ifood_central_request(uuid,uuid)'::regprocedure) into definition;
 if strpos(definition,old_guard)=0 or strpos(definition,'perform 1 from public.stores where id=p_store for update;')=0 then
  raise exception 'IFOOD_CAPACITY_BASELINE_CHANGED';
 end if;
 execute replace(definition,old_guard,new_guard);
end $ifood_capacity_patch$;

-- Stage existing production iFood connections without copying credentials or
-- changing the old integration. Explicit ordering is required for multiple
-- existing merchants, so the primary brand is never guessed.
create function pitacco_private.marketplace_import_ifood_v2(
 p_store uuid,p_ordered_merchants uuid[] default null
) returns uuid[] language plpgsql security invoker set search_path='' as $import_ifood$
declare
 known uuid[]; chosen uuid[]; merchant uuid; i integer;
 c pitacco_private.marketplace_connections_v2%rowtype;
 m pitacco_private.ifood_merchants%rowtype;
 ids uuid[]:=array[]::uuid[]; brand text; store_name text;
begin
 select name into store_name from public.stores where id=p_store for update;
 if not found then raise exception 'Marketplace store unavailable'; end if;
 perform 1 from pitacco_private.ifood_merchants where store_id=p_store for share;
 select coalesce(array_agg(merchant_id order by merchant_id),array[]::uuid[]) into known
 from pitacco_private.ifood_merchants where store_id=p_store and not test_only;
 if cardinality(known)>3 then raise exception 'Legacy iFood capacity conflict'; end if;
 if p_ordered_merchants is null then
  if cardinality(known)>1 then raise exception 'Explicit iFood slot assignment required'; end if;
  chosen:=known;
 else
  chosen:=p_ordered_merchants;
  if coalesce(array_ndims(chosen),1)<>1 or cardinality(chosen)<>cardinality(known)
   or exists(select 1 from unnest(chosen) x where x is null)
   or (select count(distinct x) from unnest(chosen) x)<>cardinality(chosen)
   or not (known @> chosen and chosen @> known) then
    raise exception 'Legacy iFood slot assignment mismatch';
  end if;
 end if;
 if exists(select 1 from pitacco_private.marketplace_connections_v2 x
   where x.store_id=p_store and x.provider='ifood' and x.environment='production'
    and x.state<>'retired' and not exists(select 1 from unnest(chosen) y where y::text=x.external_shop_id)) then
  raise exception 'Existing iFood mapping conflict';
 end if;
 i:=0;
 foreach merchant in array chosen loop
  i:=i+1;
  select * into strict m from pitacco_private.ifood_merchants
   where store_id=p_store and merchant_id=merchant and not test_only;
  select * into c from pitacco_private.marketplace_connections_v2
   where provider='ifood' and environment='production' and external_shop_id=merchant::text;
  if found then
   if c.store_id<>p_store or c.slot<>i or c.state not in ('authorized','paused') then
    raise exception 'Existing iFood mapping conflict';
   end if;
  else
   insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
   values(p_store,'ifood','production',merchant::text,i,case when m.enabled then 'authorized' else 'paused' end)
   returning * into c;
  end if;
  if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
   select nullif(btrim(regexp_replace(provider_name,'[[:cntrl:]]',' ','g')),'') into brand
    from pitacco_private.ifood_central_requests
    where store_id=p_store and merchant_id=merchant and state='active';
   if brand is null and i=1 then brand:=nullif(btrim(regexp_replace(store_name,'[[:cntrl:]]',' ','g')),''); end if;
   brand:=left(coalesce(brand,'iFood - '||merchant::text),200);
   perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,brand,'keep',null);
  end if;
  ids:=array_append(ids,c.id);
 end loop;
 return ids;
end $import_ifood$;
revoke all on function pitacco_private.marketplace_import_ifood_v2(uuid,uuid[])
 from public,anon,authenticated,service_role;

-- Preserve the sole existing 99Food production pilot as slot 1. This is a
-- metadata-only import, not a new provider authorization. The caller must
-- attest that the exact legacy credential binding was independently verified.
-- Never copy secrets, enable the rollout, or change the current pilot.
create function pitacco_private.marketplace_import_99food_v2(
 p_store uuid,p_app text,p_app_shop text,p_shop text
) returns uuid language plpgsql security invoker set search_path='' as $import_food99$
declare
 c pitacco_private.marketplace_connections_v2%rowtype;
 legacy_enabled boolean; brand text;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
  or p_app is distinct from '5764607618813790295'
  or p_app_shop is distinct from p_store::text
  or p_shop is distinct from '5764608224175853542' then
  raise exception 'Legacy 99Food scope mismatch';
 end if;
 select name into brand from public.stores where id=p_store for update;
 if not found then raise exception 'Marketplace store unavailable'; end if;
 select enabled into legacy_enabled from pitacco_private.food99_production_pilot
 where store_id=p_store for share;
 if not found then raise exception 'Legacy 99Food pilot unavailable'; end if;
 select * into c from pitacco_private.marketplace_connections_v2
 where provider='99food' and environment='production' and external_shop_id=p_shop;
 if found then
  if c.store_id<>p_store or c.slot<>1 or c.state not in ('authorized','paused') then
   raise exception 'Existing 99Food mapping conflict';
  end if;
 else
  if exists(select 1 from pitacco_private.marketplace_connections_v2
   where store_id=p_store and provider='99food' and environment='production'
    and slot=1 and state<>'retired') then
   raise exception 'Existing 99Food primary slot conflict';
  end if;
  insert into pitacco_private.marketplace_connections_v2
   (store_id,provider,environment,external_shop_id,slot,state)
  values(p_store,'99food','production',p_shop,1,
   case when legacy_enabled then 'authorized' else 'paused' end)
  returning * into c;
 end if;
 insert into pitacco_private.marketplace_99food_scope_v2
  (connection_id,store_id,app_id,app_shop_id,enabled)
 values(c.id,p_store,p_app,p_app_shop,false) on conflict(connection_id) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_99food_scope_v2
  where connection_id=c.id and store_id=p_store and app_id=p_app and app_shop_id=p_app_shop) then
  raise exception 'Existing 99Food authorization mapping conflict';
 end if;
 if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
  brand:=left(coalesce(nullif(btrim(regexp_replace(brand,'[[:cntrl:]]',' ','g')),''),'99Food'),200);
  perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,brand,'keep',null);
 end if;
 return c.id;
end $import_food99$;
revoke all on function pitacco_private.marketplace_import_99food_v2(uuid,text,text,text)
 from public,anon,authenticated,service_role;

-- Integrate with the existing iFood completion transaction in rehearsal.
-- The original function retains every provider/lease/payment/logistics check.
-- Acquire the same advisory lock before checking whether the link is new.
alter function public.pitacco_ifood_complete(uuid,uuid,jsonb,boolean) set schema pitacco_private;
alter function pitacco_private.pitacco_ifood_complete(uuid,uuid,jsonb,boolean) rename to pitacco_ifood_complete_legacy_v2;
revoke all on function pitacco_private.pitacco_ifood_complete_legacy_v2(uuid,uuid,jsonb,boolean)
 from public,anon,authenticated,service_role;
create function public.pitacco_ifood_complete(p_event uuid,p_lease uuid,p_order jsonb,p_test boolean)
 returns void language plpgsql security definer set search_path='' as $ifood_complete_multilojas$
declare
 e pitacco_private.ifood_events%rowtype;
 s uuid; o uuid; new_link boolean:=false; r jsonb;
begin
 if p_test is false and p_order is not null then
  select * into e from pitacco_private.ifood_events where id=p_event and lease=p_lease and done_at is null for update;
  if found then
   select m.store_id into s from pitacco_private.ifood_merchants m
    where m.merchant_id=e.merchant_id and m.enabled and not m.test_only;
   if exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
    where store_id=s and provider='ifood' and enabled) then
    perform pg_advisory_xact_lock(hashtextextended('ifood-order:'||e.order_id::text,0));
    new_link:=not exists(select 1 from pitacco_private.ifood_order_links where external_id=e.order_id);
   end if;
  end if;
 end if;
 perform pitacco_private.pitacco_ifood_complete_legacy_v2(p_event,p_lease,p_order,p_test);
 if new_link then
  select l.order_id into o from pitacco_private.ifood_order_links l
   where l.external_id=e.order_id and l.merchant_id=e.merchant_id;
  if o is not null then
   if not pitacco_private.marketplace_ifood_project_new_order_v2(p_event,o,s,e.merchant_id,e.order_id) then
    raise exception 'iFood new order projection unavailable';
   end if;
   select receipt into r from public.orders where id=o and store_id=s;
   -- These jobs belong only to the newly inserted order and are not visible
   -- to a spooler until the transaction commits. Preserve sector/copy/payment.
   update public.print_jobs j set receipt=coalesce(j.receipt,'{}'::jsonb)||
    jsonb_build_object('marketplace_connection_id',r->'marketplace_connection_id','marketplace_identity',r->'marketplace_identity'),
    receipt_text=(r->'marketplace_identity'->>'name')||chr(10)||coalesce(j.receipt_text,'')
    where j.order_id=o and j.store_id=s;
  end if;
 end if;
end $ifood_complete_multilojas$;
revoke all on function public.pitacco_ifood_complete(uuid,uuid,jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_complete(uuid,uuid,jsonb,boolean) to service_role;

-- Preserve the legacy 99Food pilot admission function and all its checks.
-- This wrapper adds identity only for a newly admitted order in a rollout
-- explicitly enabled for that store. It does NOT extend the pilot's scope.
alter function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) rename to food99_production_admit_legacy_v2;
revoke all on function pitacco_private.food99_production_admit_legacy_v2(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
create function pitacco_private.food99_production_admit(p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb)
 returns jsonb language plpgsql security invoker set search_path='' as $food99_admit_multilojas$
declare result jsonb;
begin
 result:=pitacco_private.food99_production_admit_legacy_v2(p_store,p_request,p_event_digest,p_event_time,p_receipt);
 if result->>'status'='admitted' and exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
  where store_id=p_store and provider='99food' and enabled) then
  if not pitacco_private.marketplace_99food_project_new_order_v2(
   (result->>'order_id')::uuid,p_store,p_receipt->>'provider_app_id',p_receipt->>'provider_app_shop_id',
   p_receipt->>'provider_shop_id',p_receipt->>'external_order_id',p_request,p_event_digest) then
   raise exception '99Food new order projection unavailable';
  end if;
 end if;
 return result;
end $food99_admit_multilojas$;
revoke all on function pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;

-- Read-only manager-facing inventory. Return null before provisioning,
-- so installed legacy clients and stores are not treated as activated.
create function public.pitacco_marketplace_accounts_v2(p_store uuid,p_provider text)
 returns jsonb language plpgsql stable security definer set search_path='' as $accounts_read$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_provider not in ('ifood','99food') or p_provider is null then raise exception 'Canal inválido'; end if;
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
  where store_id=p_store and provider=p_provider) then return null; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'store_id',c.store_id,
  'provider',c.provider,'slot',c.slot,'state',c.state,'external_shop_id',c.external_shop_id,
  'revision',r.revision,'name',r.name,'has_logo',r.logo_sha256 is not null) order by c.slot)
 from pitacco_private.marketplace_connections_v2 c
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=c.id
 left join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=cur.revision
 where c.store_id=p_store and c.provider=p_provider and c.environment='production' and c.state<>'retired'),'[]'::jsonb);
end $accounts_read$;
revoke all on function public.pitacco_marketplace_accounts_v2(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_accounts_v2(uuid,text) to authenticated;

-- Name/removal endpoint. No arbitrary logo hash or URL may be supplied by
-- the manager. Physical upload remains a separate verified server workflow.
create function public.pitacco_marketplace_brand_edit_v2(
 p_store uuid,p_connection uuid,p_expected uuid,p_name text,p_logo_action text
) returns uuid language plpgsql security definer set search_path='' as $brand_edit$
declare c pitacco_private.marketplace_connections_v2%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and environment='production' and state in ('authorized','paused') for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
   where store_id=p_store and provider=c.provider) then raise exception 'Conta indisponível'; end if;
 if p_logo_action is null or p_logo_action not in ('keep','remove') then raise exception 'Envio de logotipo indisponível'; end if;
 if p_expected is null then raise exception 'Revisão obrigatória'; end if;
 return pitacco_private.marketplace_brand_save_v2(p_store,p_connection,p_expected,p_name,p_logo_action,null);
end $brand_edit$;
revoke all on function public.pitacco_marketplace_brand_edit_v2(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_brand_edit_v2(uuid,uuid,uuid,text,text) to authenticated;

-- Supplementary account breakdown. Use the same registered gross/fees/status
-- as the period report; do not add a cash receipt, commission, or payout.
-- Unmapped historical orders stay explicitly unassigned, never guessed.
create function public.pitacco_marketplace_account_report_v2(p_store uuid,p_start date,p_end date)
returns jsonb language plpgsql stable security definer set search_path='' as $account_report$
declare from_at timestamptz; until_at timestamptz;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_start is null or p_end is null or p_end<p_start or p_end-p_start>365 then raise exception 'Informe um período de até 366 dias'; end if;
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store) then return null; end if;
 from_at:=p_start::timestamp at time zone 'America/Sao_Paulo';
 until_at:=(p_end+1)::timestamp at time zone 'America/Sao_Paulo';
 return coalesce((select jsonb_agg(to_jsonb(t) order by t.provider,t.name,t.connection_id) from (
 select o.source::text as provider,x.connection_id,
  coalesce(max(cur_brand.name),max(hist_brand.name),'Histórico sem conta identificada') as name,
  count(*) filter(where o.status in ('accepted','historical')) as sales_count,
  coalesce(sum(o.gross) filter(where o.status in ('accepted','historical')),0) as sales,
  coalesce(sum(o.fees) filter(where o.status in ('accepted','historical')),0) as fees,
  count(*) filter(where o.status='pending') as pending_count,
  coalesce(sum(o.gross) filter(where o.status='pending'),0) as pending
 from public.orders o
 left join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id and x.provider=o.source::text
 left join pitacco_private.marketplace_brand_revisions_v2 hist_brand on hist_brand.revision=x.brand_revision
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=x.connection_id
 left join pitacco_private.marketplace_brand_revisions_v2 cur_brand on cur_brand.revision=cur.revision
 where o.store_id=p_store and o.source in ('ifood','99food')
  and o.status in ('accepted','historical','pending') and o.created_at>=from_at and o.created_at<until_at
 group by o.source,x.connection_id
 ) t),'[]'::jsonb);
end $account_report$;
revoke all on function public.pitacco_marketplace_account_report_v2(uuid,date,date) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_account_report_v2(uuid,date,date) to authenticated;

-- JPEG is used by the actual bounded server-side codec, already available
-- in the self-hosted Edge runtime. Preserve existing PNG assets.
update storage.buckets set allowed_mime_types=array['image/png','image/jpeg']::text[]
 where id='pitacco-marketplace-logos';
-- Backend-only commit. The edge function authenticates the actor, decodes the
-- pixels and verifies persisted bytes before invoking this narrow RPC.
create function public.pitacco_marketplace_logo_commit_v2(
 p_actor uuid,p_store uuid,p_connection uuid,p_expected uuid,p_name text,p_sha text,p_size integer
) returns uuid language plpgsql security definer set search_path='' as $logo_commit$
declare c pitacco_private.marketplace_connections_v2%rowtype;
begin
 if p_actor is null or not (
   exists(select 1 from public.store_members m where m.store_id=p_store and m.user_id=p_actor and m.role='gestor')
   or exists(select 1 from pitacco_private.platform_owner po where po.user_id=p_actor)
 ) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_expected is null or p_sha is null or p_sha !~ '^[a-f0-9]{64}$' or p_size is null or p_size not between 4 and 1048576 then
  raise exception 'Imagem inválida'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and environment='production' and state in ('authorized','paused') for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
  where store_id=p_store and provider=c.provider) then raise exception 'Conta indisponível'; end if;
 if not exists(select 1 from storage.objects where bucket_id='pitacco-marketplace-logos'
  and name='marketplace-logos/'||p_store::text||'/'||p_connection::text||'/'||p_sha) then
  raise exception 'Imagem não armazenada'; end if;
 insert into pitacco_private.marketplace_logo_assets_v2(connection_id,store_id,provider,environment,sha256,mime,size_bytes)
 values(c.id,c.store_id,c.provider,c.environment,p_sha,'image/jpeg',p_size)
 on conflict(connection_id,sha256) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_logo_assets_v2 where connection_id=c.id and sha256=p_sha
  and mime='image/jpeg' and size_bytes=p_size) then raise exception 'Imagem conflitante'; end if;
 return pitacco_private.marketplace_brand_save_v2(p_store,c.id,p_expected,p_name,'replace',p_sha);
end $logo_commit$;
revoke all on function public.pitacco_marketplace_logo_commit_v2(uuid,uuid,uuid,uuid,text,text,integer)
 from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_logo_commit_v2(uuid,uuid,uuid,uuid,text,text,integer) to service_role;

-- Read the immutable logo only for a print job belonging to the authenticated
-- store manager; do not accept a storage path or digest from the browser.
create function public.pitacco_marketplace_print_logo_v2(p_store uuid,p_job uuid,p_connection uuid,p_revision uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $logo_read$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 return (select jsonb_build_object('sha256',r.logo_sha256,'mime',a.mime,'size_bytes',a.size_bytes)
  from public.print_jobs j
  join pitacco_private.marketplace_order_identity_v2 x on x.order_id=j.order_id and x.store_id=j.store_id
  join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
  join pitacco_private.marketplace_logo_assets_v2 a on a.connection_id=x.connection_id and a.sha256=r.logo_sha256
  where j.id=p_job and j.store_id=p_store and x.connection_id=p_connection and x.brand_revision=p_revision
   and j.receipt->>'marketplace_connection_id'=p_connection::text
   and j.receipt->'marketplace_identity'->>'logo_revision'=p_revision::text);
end $logo_read$;
revoke all on function public.pitacco_marketplace_print_logo_v2(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_print_logo_v2(uuid,uuid,uuid,uuid) to authenticated;

-- Attach a newly verified iFood approval to a stable slot. The old approval
-- has already verified the official authorization, owner and store manager.
-- Do not silently invent missing legacy slot assignments.
create function pitacco_private.marketplace_register_ifood_v2(p_store uuid,p_merchant uuid,p_name text)
returns uuid language plpgsql security invoker set search_path='' as $ifood_register$
declare c pitacco_private.marketplace_connections_v2%rowtype; next_slot smallint; name text;
begin
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja indisponível'; end if;
 if not exists(select 1 from pitacco_private.ifood_merchants where store_id=p_store and merchant_id=p_merchant
  and enabled and not test_only and credential is null) then raise exception 'Vínculo iFood indisponível'; end if;
 if exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and not m.test_only
  and m.merchant_id<>p_merchant and not exists(select 1 from pitacco_private.marketplace_connections_v2 x
   where x.store_id=p_store and x.provider='ifood' and x.environment='production'
    and x.external_shop_id=m.merchant_id::text and x.state in ('authorized','paused'))) then
  raise exception 'Migração das contas iFood existentes necessária';
 end if;
 select * into c from pitacco_private.marketplace_connections_v2 where provider='ifood'
  and environment='production' and external_shop_id=p_merchant::text;
 if found then
  if c.store_id<>p_store or c.state='retired' then raise exception 'Identidade iFood conflitante'; end if;
  update pitacco_private.marketplace_connections_v2 set state='authorized' where id=c.id;
 else
  select min(n)::smallint into next_slot from generate_series(1,3) n where not exists(
   select 1 from pitacco_private.marketplace_connections_v2 x where x.store_id=p_store and x.provider='ifood'
    and x.environment='production' and x.state<>'retired' and x.slot=n);
  if next_slot is null then raise exception 'Limite de contas iFood atingido'; end if;
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
   values(p_store,'ifood','production',p_merchant::text,next_slot,'authorized') returning * into c;
 end if;
 if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
  name:=left(coalesce(nullif(btrim(regexp_replace(p_name,'[[:cntrl:]]',' ','g')),''),'iFood - '||p_merchant::text),200);
  perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,name,'keep',null);
 end if;
 return c.id;
end $ifood_register$;
revoke all on function pitacco_private.marketplace_register_ifood_v2(uuid,uuid,text) from public,anon,authenticated,service_role;

alter function public.pitacco_ifood_central_approve(uuid,uuid,uuid,text) set schema pitacco_private;
alter function pitacco_private.pitacco_ifood_central_approve(uuid,uuid,uuid,text) rename to pitacco_ifood_central_approve_legacy_v2;
revoke all on function pitacco_private.pitacco_ifood_central_approve_legacy_v2(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
create function public.pitacco_ifood_central_approve(p_request uuid,p_actor uuid,p_merchant uuid,p_provider_name text)
returns boolean language plpgsql security definer set search_path='' as $ifood_approve$
declare approved boolean; s uuid;
begin
 approved:=pitacco_private.pitacco_ifood_central_approve_legacy_v2(p_request,p_actor,p_merchant,p_provider_name);
 if approved is true then
  select store_id into s from pitacco_private.ifood_central_requests where id=p_request and merchant_id=p_merchant and state='active';
  if exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=s and provider='ifood') then
   perform pitacco_private.marketplace_register_ifood_v2(s,p_merchant,p_provider_name);
  end if;
 end if;
 return approved;
end $ifood_approve$;
revoke all on function public.pitacco_ifood_central_approve(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_central_approve(uuid,uuid,uuid,text) to service_role;

-- Manager request reserves one of three 99Food slots. It is NOT a provider
-- authorization, never stores credentials, and never enables an event receiver.
create function public.pitacco_marketplace_99food_request_v2(p_store uuid,p_shop text)
returns uuid language plpgsql security definer set search_path='' as $food99_request$
declare c pitacco_private.marketplace_connections_v2%rowtype; next_slot smallint;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_shop is null or p_shop !~ '^[1-9][0-9]{0,18}$' then raise exception 'Identificador da 99Food inválido'; end if;
 if p_shop::numeric>9223372036854775807 then raise exception 'Identificador da 99Food inválido'; end if;
 perform 1 from public.stores where id=p_store for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider='99food') then
  raise exception 'Cadastro 99Food indisponível'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where provider='99food' and environment='production' and external_shop_id=p_shop;
 if found then
  if c.store_id<>p_store or c.state='retired' then raise exception 'Identificador indisponível'; end if;
  return c.id;
 end if;
 select min(n)::smallint into next_slot from generate_series(1,3) n where not exists(
  select 1 from pitacco_private.marketplace_connections_v2 x where x.store_id=p_store and x.provider='99food'
   and x.environment='production' and x.state<>'retired' and x.slot=n);
 if next_slot is null then raise exception 'Limite de contas 99Food atingido'; end if;
 insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
 values(p_store,'99food','production',p_shop,next_slot,'pending') returning * into c;
 return c.id;
exception when unique_violation then raise exception 'Identificador ou vaga indisponível';
end $food99_request$;
revoke all on function public.pitacco_marketplace_99food_request_v2(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_marketplace_99food_request_v2(uuid,text) to authenticated;

-- Host-only metadata staging after independently verifying authorization with
-- the provider. New scopes deliberately stay disabled until all workers,
-- cancellations, renewals, logistics and finance support the exact binding.
create function pitacco_private.marketplace_99food_stage_verified_v2(
 p_store uuid,p_connection uuid,p_app text,p_app_shop text,p_shop text,p_name text
) returns uuid language plpgsql security invoker set search_path='' as $food99_stage$
declare c pitacco_private.marketplace_connections_v2%rowtype; rev uuid; name text;
begin
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and provider='99food' and environment='production' and external_shop_id=p_shop and state in ('pending','authorized','paused') for update;
 if not found then raise exception 'Conta 99Food indisponível'; end if;
 if p_app is null or p_app !~ '^[1-9][0-9]{0,18}$' or p_app_shop is null or length(p_app_shop) not between 1 and 200
  or p_app_shop<>btrim(p_app_shop) then raise exception 'Autorização 99Food inválida'; end if;
 if p_app::numeric>9223372036854775807 then raise exception 'Autorização 99Food inválida'; end if;
 insert into pitacco_private.marketplace_99food_scope_v2(connection_id,store_id,app_id,app_shop_id,enabled)
 values(c.id,p_store,p_app,p_app_shop,false) on conflict(connection_id) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_99food_scope_v2 where connection_id=c.id and store_id=p_store
  and app_id=p_app and app_shop_id=p_app_shop) then raise exception 'Autorização 99Food conflitante'; end if;
 if c.state='pending' then update pitacco_private.marketplace_connections_v2 set state='authorized' where id=c.id; end if;
 select revision into rev from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id;
 if rev is null then
  name:=left(coalesce(nullif(btrim(regexp_replace(p_name,'[[:cntrl:]]',' ','g')),''),'99Food - '||p_shop),200);
  rev:=pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,name,'keep',null);
 end if;
 return rev;
end $food99_stage$;
revoke all on function pitacco_private.marketplace_99food_stage_verified_v2(uuid,uuid,text,text,text,text) from public,anon,authenticated,service_role;

-- Return only the immutable commercial name of orders currently assigned
-- to this authenticated courier. No credentials, logo digest, customer or
-- other courier data. Assignment, grouping, GPS, PIN and collection rules
-- remain in the existing shared store-level pipeline.
create function public.pitacco_driver_marketplace_brands_v2()
returns table(delivery_id uuid,provider text,brand_name text)
language plpgsql stable security definer set search_path='' as $courier_brands$
begin
 if auth.uid() is null or not public.pitacco_courier_session_ready() then
  return;
 end if;
 return query
 select d.id,x.provider,r.name
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.user_id=auth.uid() and c.active and c.store_id=d.store_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id and x.store_id=d.store_id
  and x.provider=d.source::text and x.environment='production'
 join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
 where d.status not in ('entregue','cancelada') and d.logistics_provider='loja';
end $courier_brands$;
revoke all on function public.pitacco_driver_marketplace_brands_v2() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_driver_marketplace_brands_v2() to authenticated;

-- Trusted host lookup, not a client API or activation switch. Resolve from
-- the immutable admitted order, never from caller-supplied marketplace IDs.
-- The legacy pilot continues using its original functions until cutover.
create function pitacco_private.marketplace_99food_resolve_order_v2(p_order uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $scope_order$
 select jsonb_build_object('store_id',x.store_id,'connection_id',x.connection_id,
  'app_id',s.app_id,'app_shop_id',s.app_shop_id,'shop_id',c.external_shop_id)
 from pitacco_private.marketplace_order_identity_v2 x
 join public.orders o on o.id=x.order_id and o.store_id=x.store_id and o.source='99food'
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
  and a.request_id=o.request_id and a.provider_order_id=x.external_order_id
 join pitacco_private.marketplace_connections_v2 c on c.id=x.connection_id and c.store_id=x.store_id
  and c.provider=x.provider and c.environment=x.environment
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_intake_rollout_v2 r on r.store_id=c.store_id and r.provider=c.provider
 where x.order_id=p_order and x.store_id=p_store and x.provider='99food' and x.environment='production'
  and r.enabled and s.enabled and c.state='authorized'
  and o.receipt->>'marketplace_connection_id'=c.id::text
  and o.receipt->>'external_order_id'=x.external_order_id
  and o.receipt->>'provider_app_id'=s.app_id
  and o.receipt->>'provider_app_shop_id'=s.app_shop_id
  and o.receipt->>'provider_shop_id'=c.external_shop_id
  and o.receipt->>'environment'='production'
  and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
  and o.receipt->'provider_sandbox'='false'::jsonb;
$scope_order$;
revoke all on function pitacco_private.marketplace_99food_resolve_order_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Host lookup after authenticated courier session verification. It does not
-- authorize a POST; existing custody/PIN/reservation/commercial gates remain
-- mandatory in the eventual scoped database mutation implementation.
create function pitacco_private.marketplace_99food_resolve_delivery_v2(p_delivery uuid,p_actor uuid)
returns jsonb language sql stable security invoker set search_path='' as $scope_delivery$
 select pitacco_private.marketplace_99food_resolve_order_v2(d.order_id,d.store_id)
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id
 join auth.users u on u.id=c.user_id
 where d.id=p_delivery and c.user_id=p_actor and c.active and c.fleet_type='propria'
  and (u.banned_until is null or u.banned_until<=now())
  and d.source='99food' and d.logistics_provider='loja';
$scope_delivery$;
revoke all on function pitacco_private.marketplace_99food_resolve_delivery_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Rehearsal of the actual scoped admission transaction. Every new runtime
-- binding is disabled; no host service is switched to this API by this file.
-- Keep the legacy store/order uniqueness until every downstream SQL lookup
-- is audited. Conflicting provider order IDs are rejected, not merged.
create table pitacco_private.marketplace_99food_runtime_v2 (
 connection_id uuid primary key references pitacco_private.marketplace_99food_scope_v2(connection_id),
 admission_enabled boolean not null default false,
 native_enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.marketplace_99food_runtime_v2 enable row level security;
revoke all on pitacco_private.marketplace_99food_runtime_v2 from public,anon,authenticated,service_role;

-- The money formula is unchanged. Historical scoped receipts use the exact
-- registered tuple even if an account is later paused. The admission gate
-- independently verifies active authorization and the store's plan.
create or replace function pitacco_private.food99_native_financial_basis(p_receipt jsonb)
returns bigint language plpgsql stable set search_path='' as $native$
declare subtotal numeric; discounts numeric; freight_discount numeric; freight numeric; basis numeric;
begin
 if p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->>'logistics' is distinct from 'marketplace'

 or not coalesce((
  (not (p_receipt?'marketplace_connection_id')
   and p_receipt->>'provider_app_id'='5764607618813790295'
   and p_receipt->>'provider_shop_id'='5764608224175853542'
   and p_receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9')
  or exists(select 1 from pitacco_private.marketplace_99food_scope_v2 s
   join pitacco_private.marketplace_connections_v2 c on c.id=s.connection_id
   where c.id::text=p_receipt->>'marketplace_connection_id' and c.provider='99food' and c.environment='production'
    and s.app_id=p_receipt->>'provider_app_id' and s.app_shop_id=p_receipt->>'provider_app_shop_id'
    and c.external_shop_id=p_receipt->>'provider_shop_id')
 ),false)
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_merchant_rule_basis_kind' is distinct from 'products_minus_item_and_delivery_discounts_minus_store_freight'
 or pitacco_private.commission_product_base(p_receipt) is null
 or coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_store_charged_delivery','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_merchant_rule_basis','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then return null;end if;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 discounts:=(p_receipt->>'discount')::numeric;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 freight:=(p_receipt->>'provider_store_charged_delivery')::numeric;
 basis:=greatest(0,subtotal-discounts-freight_discount-freight);
 if (p_receipt->>'provider_merchant_rule_basis')::numeric<>basis then return null;end if;
 return round(basis*100)::bigint;
end $native$;
revoke all on function pitacco_private.food99_native_financial_basis(jsonb) from public,anon,authenticated,service_role;
-- The source dispatcher now calls a STABLE registry lookup rather than a
-- purely IMMUTABLE function. Review expression-index dependencies at cutover.
-- Preserve the production commission guard and iFood discount semantics.
-- Source: operator-verified production function (no operational data).
create or replace function pitacco_private.commission_product_base_by_source(p_source text,p_receipt jsonb)
returns bigint language plpgsql stable security invoker set search_path='' as $commission$
declare product_discount numeric; freight_discount numeric; total_discount numeric;
begin
 if p_source='99food' and p_receipt->>'environment'='production' and p_receipt->>'provider_finance_state'='unreconciled' then
  return null;
 end if;
 if p_source='99food' and p_receipt->>'environment'='production' and p_receipt->>'logistics'='marketplace' and p_receipt?'provider_merchant_rule_basis_kind' then return pitacco_private.food99_native_financial_basis(p_receipt);end if;
 if p_source is distinct from 'ifood' then return pitacco_private.commission_product_base(p_receipt);end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}(\.[0-9]{1,2})?$' then return null;end if;
 total_discount:=(p_receipt->>'discount')::numeric;
 if not (p_receipt?'delivery_fee_discount') then
  if total_discount=0 then return pitacco_private.commission_product_base(p_receipt);end if;
  return null;
 end if;
 if coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 if freight_discount>total_discount then return null;end if;
 if freight_discount>0 then
  if coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
  if freight_discount>coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee')::numeric then return null;end if;
 end if;
 product_discount:=total_discount-freight_discount;
 return pitacco_private.commission_product_base(jsonb_set(p_receipt,'{discount}',to_jsonb(product_discount),false));
end $commission$;
revoke all on function pitacco_private.commission_product_base_by_source(text,jsonb) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_admit_v2(
 p_connection uuid,p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 scope_app text; scope_app_shop text; scope_shop text; native_enabled boolean; projection jsonb;
 paid_own boolean; verified_own boolean; recovered boolean; product_discount numeric;
begin

 select s.app_id,s.app_shop_id,c.external_shop_id,rt.cutover_at,rt.native_enabled
 into scope_app,scope_app_shop,scope_shop,cutoff,native_enabled
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
  and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled
 for update of c for share of s,rt,ro;
 if not found then raise exception '99FOOD_SCOPED_ADMISSION_DISABLED';end if;
 -- Reject caller-chosen brand snapshots; the private binding creates them.
 if p_receipt?'marketplace_identity' or p_receipt?'marketplace_connection_id' then
  raise exception '99FOOD_SCOPED_IDENTITY_INPUT';
 end if;
 -- Existing unreconciled-finance records are protected by a separate
 -- deployed ledger. Do not permit caller assertions or invented values.
 if p_receipt->>'provider_finance_state'='unreconciled'
 or p_receipt->'provider_operational_payment_verified'='true'::jsonb
 or p_receipt->'provider_operational_verified'='true'::jsonb then
  raise exception '99FOOD_SCOPED_UNRECONCILED_NOT_ENABLED';
 end if;
 paid_own:=coalesce(p_receipt->'provider_paid_own_verified'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 verified_own:=paid_own or coalesce(p_receipt->'provider_verified_own'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 recovered:=(verified_own or coalesce(p_receipt->'provider_verified_platform'='true'::jsonb and p_receipt->>'logistics'='marketplace',false)) and coalesce(p_receipt->'provider_status'='200'::jsonb,false);
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-(case when recovered then 86400 else 250 end)
 or (recovered and (coalesce(p_receipt->>'provider_recovery_observed_epoch','')!~'^[0-9]{10}$' or
  (p_receipt->>'provider_recovery_observed_epoch')::numeric not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5))
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb

 or p_receipt->>'provider_app_id' is distinct from scope_app
 or p_receipt->>'provider_shop_id' is distinct from scope_shop
 or p_receipt->>'provider_app_shop_id' is distinct from scope_app_shop
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace')
 or (p_receipt->'provider_status' is distinct from '100'::jsonb and not recovered)
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if native_enabled is not true then
   raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
  basis:=pitacco_private.food99_native_financial_basis(p_receipt);
  if basis is null or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from basis then
   raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
  total:=basis::numeric/100;
  if not coalesce((((p_receipt->>'payment' in ('PIX','ONLINE')
   and p_receipt->>'payment_status'='paid' and p_receipt->'payment_online'='true'::jsonb)
   or (p_receipt->'provider_verified_platform'='true'::jsonb
   and p_receipt->'provider_platform_payment_on_delivery'='true'::jsonb
   and p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->>'payment_status'='pending' and p_receipt->'payment_online'='false'::jsonb
   and coalesce(p_receipt->>'provider_platform_store_collection','') ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'))
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and p_receipt->'amount_to_collect'='0'::jsonb
   and p_receipt->'provider_customer_total_unknown'=to_jsonb(p_receipt->>'provider_customer_total' is null)
   and p_receipt->'total' is not distinct from p_receipt->'provider_customer_total'
   and (p_receipt->>'provider_customer_total' is null or p_receipt->>'provider_customer_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$')
   and not (p_receipt?'provider_dispatch')),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 else
 if (not verified_own and p_receipt->'discount' is distinct from '0'::jsonb) or nullif(btrim(p_receipt->>'address'),'') is null then
  raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);

 product_discount:=0;
 if verified_own then
  if coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then
   raise exception '99FOOD_OWN_DISCOUNT_REVIEW';end if;
  product_discount:=(p_receipt->>'discount')::numeric;
  if not paid_own and not coalesce((
   p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->'payment_online'='false'::jsonb
   and p_receipt->>'payment_status'='pending'
   and coalesce(p_receipt->>'provider_original_payment_time','0')='0'
  ),false) then raise exception '99FOOD_OFFLINE_OWN_REVIEW';end if;
 end if;
 if paid_own then
  if coalesce(p_receipt->>'provider_original_payment_time','') !~ '^[0-9]{10}$'
   or coalesce(p_receipt->>'provider_pay_channel','') !~ '^[1-9][0-9]{0,11}$'
   or p_receipt->>'payment' not in ('PIX','ONLINE')
   or p_receipt->'payment_online' is distinct from 'true'::jsonb
   or p_receipt->>'payment_status' is distinct from 'paid'
   or p_receipt->'collect_on_delivery' is distinct from 'false'::jsonb
   or p_receipt->'payment_on_delivery' is distinct from 'false'::jsonb
   or collect<>0 then raise exception '99FOOD_PAID_OWN_REVIEW';end if;
 end if;
 if subtotal<=0 or product_discount<0 or product_discount>=subtotal or total<>subtotal-product_discount+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from ((subtotal-product_discount)*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then

  if prev.request_id is distinct from p_request or not exists(
   select 1 from pitacco_private.marketplace_order_identity_v2 x
   where x.order_id=prev.order_id and x.store_id=p_store and x.connection_id=p_connection and x.external_order_id=oid
  ) then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);

 if not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,
  scope_shop,oid,p_request,p_event_digest) then raise exception '99Food new order projection unavailable';end if;
 if recovered then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_accept_confirmed_at',clock_timestamp(),'provider_recovered_accepted',true)
  where id=new_order;
  insert into public.operation_audit(store_id,order_id,action,details)
  values(p_store,new_order,'99food_production_recovered_accepted',jsonb_build_object('provider_status',200,'official_observed_epoch',p_receipt->'provider_recovery_observed_epoch'));
  if not exists(select 1 from public.orders where id=new_order and status='accepted' and preparation_status='preparing') then
   raise exception '99FOOD_RECOVERY_STATE';end if;
 end if;
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.marketplace_99food_admit_v2(uuid,uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_admission_ready_v2(p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $ready_admit$
 select exists(
  select 1 from pitacco_private.marketplace_connections_v2 c
  join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
  join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
  join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
  where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
   and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled
 );
$ready_admit$;
revoke all on function pitacco_private.marketplace_99food_admission_ready_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Separate operational switches per account, default OFF. Existing pilot
-- flags still apply to unscoped historical orders only.
alter table pitacco_private.marketplace_99food_runtime_v2
 add column actions_enabled boolean not null default false,
 add column print_enabled boolean not null default false,
 add column delivery_enabled boolean not null default false,
 add column partner_enabled boolean not null default false,
 add column own_logistics_enabled boolean not null default false;

create function pitacco_private.marketplace_99food_action_gate_v2(p_order uuid)
returns table(cutover_at timestamptz,print_enabled boolean,delivery_enabled boolean)
language sql stable security invoker set search_path='' as $action_gate$
 select rt.cutover_at,rt.print_enabled,rt.delivery_enabled
 from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 where o.id=p_order and rt.admission_enabled and rt.actions_enabled
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=x.connection_id::text
 union all
 select p.cutover_at,p.print_enabled,p.delivery_enabled
 from public.orders o
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled
 where o.id=p_order and o.source='99food' and o.receipt->>'environment'='production'
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 and not (o.receipt?'marketplace_connection_id')
 and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id);
$action_gate$;
revoke all on function pitacco_private.marketplace_99food_action_gate_v2(uuid) from public,anon,authenticated,service_role;

-- Automatic acceptance remains one shared store preference; eligibility
-- still requires the separate gate for the particular order.
create or replace function pitacco_private.food99_production_auto_policy(p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $auto_policy_v2$
 select exists(select 1 from public.acceptance_settings a where a.store_id=p_store
  and a.source='99food' and a.enabled and a.mode='automatic')
 and (
  exists(select 1 from pitacco_private.food99_production_pilot p where p.store_id=p_store and p.enabled and p.actions_enabled)
  or exists(select 1 from pitacco_private.marketplace_connections_v2 c
    join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
    where c.store_id=p_store and rt.actions_enabled
    and pitacco_private.marketplace_99food_admission_ready_v2(c.id,c.store_id))
 );
$auto_policy_v2$;
revoke all on function pitacco_private.food99_production_auto_policy(uuid) from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_production_enqueue(
 p_order uuid,p_actor uuid,p_action text,p_reason_id integer default null,p_reason text default null
) returns jsonb language plpgsql security invoker set search_path='' as $enqueue$
declare o public.orders%rowtype; q pitacco_private.food99_production_actions%rowtype;
begin
 if p_action is null or p_action not in ('confirm','ready','cancel') then raise exception '99FOOD_ACTION_INVALID';end if;
 select * into o from public.orders where id=p_order for update;
 if not found
 or o.source is distinct from '99food'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'is_test' is distinct from 'false'::jsonb
 or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a
 where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from pitacco_private.marketplace_99food_action_gate_v2(o.id) p
 where o.created_at>=p.cutover_at)
 then raise exception '99FOOD_PRODUCTION_ACTION_DISABLED' using errcode='42501';end if;
 if p_actor is null and (p_action<>'confirm' or not pitacco_private.food99_production_auto_policy(o.store_id)
 or o.created_at<clock_timestamp()-interval '120 seconds' or o.scheduled_for is not null)
 then raise exception '99FOOD_AUTO_NOT_ALLOWED' using errcode='42501';end if;
 if pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_COMMERCIAL_GATE';end if;
 if p_action='cancel' then
  if p_actor is null or p_reason_id is null or p_reason_id not in (1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080)
  or (p_reason_id in (1060,1071,1072) and o.receipt->>'logistics' is distinct from 'loja')
  or (p_reason_id=1080 and nullif(btrim(p_reason),'') is null)
  or length(p_reason)>200 then raise exception '99FOOD_INVALID_REASON';end if;
 elsif p_reason_id is not null or p_reason is not null then raise exception '99FOOD_INVALID_REASON';end if;
 select * into q from pitacco_private.food99_production_actions where order_id=o.id and action=p_action;
 if found then
  if q.reason_id is distinct from p_reason_id or q.reason is distinct from p_reason then
   raise exception '99FOOD_ACTION_CONFLICT';end if;
  if p_actor is not null and q.actor_id is null and q.state='queued'
  and not pitacco_private.food99_production_auto_policy(o.store_id) then
   update pitacco_private.food99_production_actions set actor_id=p_actor where id=q.id and state='queued' returning * into q;
  end if;
  return jsonb_build_object('status',q.state);
 end if;
 if not coalesce((
 (p_action='confirm' and o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb)
 or (p_action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (p_action='cancel' and o.status in ('pending','accepted') and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
 ),false) then raise exception '99FOOD_ACTION_STATE';end if;
 if exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.state<>'committed'
  and not (a.action='ready' and a.state='review' and a.reserved_at is null and a.acknowledged_at is null and o.receipt->'provider_external_ready_reconciled'='true'::jsonb)
  and not (a.action='confirm' and a.state='review' and a.reserved_at is null and a.acknowledged_at is null and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))
 then raise exception '99FOOD_ACTION_PENDING';end if;
 insert into pitacco_private.food99_production_actions(store_id,order_id,action,actor_id,reason_id,reason)
 values(o.store_id,o.id,p_action,p_actor,p_reason_id,p_reason) returning * into q;
 return jsonb_build_object('status',q.state);
end $enqueue$;

create or replace function pitacco_private.food99_production_reserve(p_id uuid)
returns boolean language plpgsql security invoker set search_path='' as $reserve$
declare q pitacco_private.food99_production_actions%rowtype; o public.orders%rowtype;
begin
 select * into q from pitacco_private.food99_production_actions where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=q.order_id and store_id=q.store_id for update;
 if not found then return false;end if;
 select * into q from pitacco_private.food99_production_actions where id=p_id for update;
 if q.state<>'queued'
 or not exists(select 1 from pitacco_private.marketplace_99food_action_gate_v2(o.id) p where o.created_at>=p.cutover_at)
 or (q.actor_id is null and (not pitacco_private.food99_production_auto_policy(q.store_id)
 or q.created_at<clock_timestamp()-interval '120 seconds'))
 or (q.actor_id is not null and not exists(select 1 from public.store_members m
 where m.store_id=q.store_id and m.user_id=q.actor_id and m.role='gestor'))
 or pitacco_private.control_store_order_gate(q.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(q.store_id)->>'plan_access' is distinct from 'ready'
 or not coalesce(((q.action='confirm' and o.status='pending' and o.receipt->'provider_status'='100'::jsonb)
 or (q.action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (q.action='cancel' and o.status in ('pending','accepted') and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))),false)
 then return false;end if;
 update pitacco_private.food99_production_actions set state='reserved',reserved_at=clock_timestamp() where id=q.id;
 return true;
end $reserve$;

create or replace function public.pitacco_99food_production_capabilities(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $caps$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then
  raise exception 'Loja indisponível' using errcode='42501';end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(a.order_id) from pitacco_private.food99_production_admissions a
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(o.id) p
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.status in ('pending','accepted') and o.receipt->>'environment'='production'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $caps$;

create or replace function pitacco_private.food99_production_enqueue_auto()
returns jsonb language plpgsql security invoker set search_path='' as $auto$
declare o uuid; s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
begin
 if not pitacco_private.food99_production_auto_policy(s)
 or pitacco_private.control_store_order_gate(s)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(s)->>'plan_access' is distinct from 'ready'
 then return null;end if;
 select p.id into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id and g.enabled and g.actions_enabled
 where p.store_id=s and p.source='99food' and p.status='pending'
 and not (p.receipt?'marketplace_connection_id') and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=p.id)
 and p.preparation_status='preparing' and p.receipt->'provider_status'='100'::jsonb
 and p.created_at>=g.cutover_at and p.created_at>=clock_timestamp()-interval '120 seconds'
 and a.created_at>=clock_timestamp()-interval '120 seconds' and p.scheduled_for is null
 and not exists(select 1 from pitacco_private.food99_production_actions q where q.order_id=p.id)
 order by p.created_at,p.id limit 1 for update of p skip locked;
 if not found then return null;end if;
 return pitacco_private.food99_production_enqueue(o,null,'confirm');
end $auto$;

create or replace function pitacco_private.food99_production_can_send(p_id uuid,p_reserved boolean)
returns boolean language sql stable security invoker set search_path='' as $send$
 select exists(
 select 1 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(o.id) p
 where q.id=p_id and q.state=case when p_reserved then 'reserved' else 'queued' end
 and q.action in ('confirm','ready','cancel')
 and o.created_at>=p.cutover_at and o.source='99food'
 and o.receipt->>'environment'='production'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and a.provider_order_id=o.receipt->>'external_order_id'
 and ((q.actor_id is null and q.action='confirm' and pitacco_private.food99_production_auto_policy(q.store_id)
 and q.created_at>=clock_timestamp()-interval '120 seconds' and o.created_at>=clock_timestamp()-interval '120 seconds')
 or (q.actor_id is not null and exists(select 1 from public.store_members m
 where m.store_id=q.store_id and m.user_id=q.actor_id and m.role='gestor')))
 and pitacco_private.control_store_order_gate(q.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(q.store_id)->>'plan_access'='ready'
 and ((q.action='confirm' and o.status='pending' and o.preparation_status='preparing'
 and o.receipt->'provider_status'='100'::jsonb and a.created_at>=clock_timestamp()-interval '250 seconds')
 or (q.action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (q.action='cancel' and q.actor_id is not null and o.status in ('pending','accepted')
 and o.preparation_status<>'completed' and (o.receipt->>'logistics'='loja' or (o.receipt->>'logistics'='marketplace' and pitacco_private.food99_native_financial_basis(o.receipt) is not null))
 and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))))
$send$;

create or replace function pitacco_private.food99_production_action_effects()
returns trigger language plpgsql security definer set search_path='' as $effects$
declare o public.orders%rowtype; g record;
 d public.deliveries%rowtype; dest text; lat numeric; lng numeric;
begin
 if new.state<>'committed' or old.state='committed' then return new;end if;
 select * into g from pitacco_private.marketplace_99food_action_gate_v2(new.order_id);
 if not found then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 and a.provider_order_id=p.receipt->>'external_order_id'
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food'
 and p.created_at>=g.cutover_at and p.status='accepted'
 and p.receipt->>'environment'='production'
 and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and p.receipt->'provider_status'=to_jsonb(new.provider_status);
 if not found then return new;end if;
 if new.action='confirm' and g.print_enabled and new.provider_status=200
 and o.preparation_status='preparing' and o.accepted_at>=g.cutover_at
 and o.accepted_at between now()-interval '5 minutes' and now()+interval '1 minute' then
  insert into public.print_jobs(store_id,order_id,sector,printer,width,copy_no,receipt,receipt_text,request_id)
  select o.store_id,o.id,s.sector,s.printer,s.width,n,
   o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'),
   coalesce((o.receipt->'marketplace_identity'->>'name')||chr(10),'')||
   public.dg_receipt_text(o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'))
     ||'Setor: '||public.dg_clean_text(s.sector)||' Via: '||n::text||chr(10),
   '00000000-0000-0000-0000-000000000000'::uuid
  from public.print_sectors s cross join lateral generate_series(1,s.copies) n
  where s.store_id=o.store_id and s.enabled and (cardinality(s.sources)=0 or '99food'=any(s.sources))
  and not exists(select 1 from public.print_jobs j where j.order_id=o.id and j.sector=s.sector and j.copy_no=n)
  on conflict do nothing;
 elsif new.action='ready' and g.delivery_enabled and new.provider_status in (200,400,500)
 and o.preparation_status='ready' and o.receipt->>'logistics'='loja' then
  dest:=nullif(btrim(o.receipt->>'address'),'');
  if dest is null or length(dest)>500
   or jsonb_typeof(o.receipt#>'{provider_dispatch,latitude}') is distinct from 'number'
   or jsonb_typeof(o.receipt#>'{provider_dispatch,longitude}') is distinct from 'number'
  then raise exception '99FOOD_PRODUCTION_DESTINATION_REVIEW';end if;
  lat:=(o.receipt#>>'{provider_dispatch,latitude}')::numeric;
  lng:=(o.receipt#>>'{provider_dispatch,longitude}')::numeric;
  if lat not between -34 and 6 or lng not between -74 and -28 then
   raise exception '99FOOD_PRODUCTION_DESTINATION_REVIEW';end if;
  select * into d from public.deliveries where order_id=o.id limit 1;
  if found then
   if d.store_id is distinct from o.store_id or d.source is distinct from '99food'
   or d.logistics_provider is distinct from 'loja' then raise exception '99FOOD_PRODUCTION_DELIVERY_CONFLICT';end if;
  else
   insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,requires_delivery_code,latitude,longitude)
   values(o.store_id,o.id,coalesce(nullif(btrim(o.receipt->>'customer'),''),'Cliente'),dest,'99food','loja','pendente',true,lat,lng);
  end if;
 end if;
 return new;
end $effects$;


-- Existing queue keys are Pitacco order UUIDs. Bind the trusted worker to
-- that UUID's immutable connection; never infer an account from order number.
create function pitacco_private.marketplace_99food_action_bound_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $action_bound$
 select exists(select 1 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id and o.source='99food'
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
  and a.request_id=o.request_id and a.provider_order_id=x.external_order_id
 where q.id=p_id and q.store_id=p_store and x.connection_id=p_connection
  and x.provider='99food' and x.environment='production'
  and o.receipt->>'marketplace_connection_id'=p_connection::text
  and o.receipt->>'external_order_id'=x.external_order_id);
$action_bound$;
revoke all on function pitacco_private.marketplace_99food_action_bound_v2(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_enqueue_auto_v2(p_connection uuid,p_store uuid)
returns jsonb language plpgsql security invoker set search_path='' as $scoped_auto$
declare o uuid;
begin
 if not pitacco_private.food99_production_auto_policy(p_store)
 or not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 or pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready' then return null;end if;
 select p.id into o from public.orders p
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id and x.store_id=p.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(p.id) g
 where p.store_id=p_store and x.connection_id=p_connection and p.source='99food' and p.status='pending'
 and p.preparation_status='preparing' and p.receipt->'provider_status'='100'::jsonb
 and p.created_at>=g.cutover_at and p.created_at>=clock_timestamp()-interval '120 seconds'
 and a.created_at>=clock_timestamp()-interval '120 seconds' and p.scheduled_for is null
 and not exists(select 1 from pitacco_private.food99_production_actions q where q.order_id=p.id)
 order by p.created_at,p.id limit 1 for update of p skip locked;
 if not found then return null;end if;
 return pitacco_private.food99_production_enqueue(o,null,'confirm');
end $scoped_auto$;
revoke all on function pitacco_private.marketplace_99food_enqueue_auto_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_action_can_send_v2(p_id uuid,p_connection uuid,p_store uuid,p_reserved boolean)
returns boolean language sql stable security invoker set search_path='' as $scoped_send$
 select pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store)
  and pitacco_private.food99_production_can_send(p_id,p_reserved);
$scoped_send$;
revoke all on function pitacco_private.marketplace_99food_action_can_send_v2(uuid,uuid,uuid,boolean) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_reserve_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language plpgsql security invoker set search_path='' as $scoped_reserve$
begin
 if not pitacco_private.marketplace_99food_action_can_send_v2(p_id,p_connection,p_store,false) then return false;end if;
 return pitacco_private.food99_production_reserve(p_id);
end $scoped_reserve$;
revoke all on function pitacco_private.marketplace_99food_action_reserve_v2(uuid,uuid,uuid) from public,anon,authenticated,service_role;
-- Durable evidence from an already issued operation may be recorded even
-- if a manager pauses the connection after the POST. No second POST.
create function pitacco_private.marketplace_99food_action_record_v2(p_id uuid,p_connection uuid,p_store uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $scoped_record$
begin
 if not pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_production_record(p_id,p_state,p_errno);
end $scoped_record$;
revoke all on function pitacco_private.marketplace_99food_action_record_v2(uuid,uuid,uuid,text,integer) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_commit_v2(p_id uuid,p_connection uuid,p_store uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $scoped_commit$
begin
 if not pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_production_commit_preparation(p_id,p_status);
end $scoped_commit$;
revoke all on function pitacco_private.marketplace_99food_action_commit_v2(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;


create function pitacco_private.marketplace_99food_reconcile_cancel_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; s uuid:=p_store; collected_ids uuid[];
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$'
 or p_request is null or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,s)
 then return jsonb_build_object('status','review');end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'environment'='production' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text for update of p;
 if not found then return jsonb_build_object('status','not_admitted');end if;
 if o.status='cancelled' and o.receipt->'provider_status'=to_jsonb(p_status)
 and o.receipt ? 'provider_cancel_confirmed_at' then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or not (o.receipt->>'logistics'='loja' or (o.receipt->>'logistics'='marketplace' and pitacco_private.food99_native_financial_basis(o.receipt) is not null))
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and j.state in ('reserved','acknowledged') and j.action<>'cancel'
 and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id order by d.id for update;
 -- Native marketplace cancellation never changes a Pitacco courier's custody.
 if o.receipt->>'logistics'='marketplace' and exists(select 1 from public.deliveries d where d.order_id=o.id) then
  return jsonb_build_object('status','review');end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids from public.deliveries d
 where d.order_id=o.id and d.collected_at is not null;
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=s and status not in ('entregue','cancelada');
 -- Only collected deliveries depend on the separately installed return workflow.
 if cardinality(collected_ids)>0 then
  if to_regclass('pitacco_private.own_delivery_returns') is null then
   raise exception '99FOOD_PRODUCTION_RETURN_WORKFLOW_MISSING';end if;
  if exists(select 1 from unnest(collected_ids) x(id) where not exists(
   select 1 from pitacco_private.own_delivery_returns q where q.delivery_id=x.id and q.order_id=o.id
   and q.store_id=s and q.reason='customer_cancelled' and q.state in ('returning','at_store','received')))
  then raise exception '99FOOD_PRODUCTION_RETURN_NOT_PRESERVED';end if;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and store_id=s and state<>'committed' and action<>'cancel';
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where order_id=o.id and store_id=s and action='cancel' and state='acknowledged' and provider_errno=0;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_cancel_confirmed',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;


revoke all on function pitacco_private.marketplace_99food_reconcile_cancel_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;


-- Host read-only action selection. Explicit connection and store are bound in
-- every private operation, not inferred from the public order number.
create function pitacco_private.marketplace_99food_next_action_v2(p_connection uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $next_scoped_action$
 select jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id is null,
  'reason_id',q.reason_id,'reason',q.reason,
  'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,
  'status',o.status,'preparation_status',o.preparation_status,'receipt',
  jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment',
   'provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id',
   'provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test',
   'provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics',
   'provider_status',o.receipt->'provider_status','marketplace_connection_id',o.receipt->'marketplace_connection_id')))
 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 where q.store_id=p_store and x.connection_id=p_connection and q.state='queued'
  and pitacco_private.marketplace_99food_action_can_send_v2(q.id,p_connection,p_store,false)
 order by case when q.action='confirm' then 0 else 1 end,q.created_at,q.id limit 1;
$next_scoped_action$;
revoke all on function pitacco_private.marketplace_99food_next_action_v2(uuid,uuid) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_preflight_v2(p_connection uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $preflight_action$
 select jsonb_build_object('enabled',pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
  and exists(select 1 from pitacco_private.marketplace_99food_runtime_v2 rt where rt.connection_id=p_connection and rt.actions_enabled),
  'orders_blocked',pitacco_private.control_store_order_gate(p_store)->>'orders_blocked',
  'plan_access',pitacco_private.control_store_order_gate(p_store)->>'plan_access');
$preflight_action$;
revoke all on function pitacco_private.marketplace_99food_action_preflight_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Historical identity proof is independent of enabled status. A disabled
-- connection cannot send new operations, but a durable positive ACK must
-- still be recoverable without redirecting to a different marketplace.
create function pitacco_private.marketplace_99food_persisted_scope_v2(p_order uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $persisted_scope$
 select exists(
 select 1 from public.orders o
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
   and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id'
 left join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 left join pitacco_private.marketplace_connections_v2 c on c.id=x.connection_id and c.store_id=x.store_id
  and c.provider=x.provider and c.environment=x.environment
 left join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 where o.id=p_order and o.store_id=p_store and o.source='99food'
 and o.receipt->>'environment'='production' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and ((x.order_id is null and not (o.receipt?'marketplace_connection_id')
   and o.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
   and o.receipt->>'provider_app_id'='5764607618813790295'
   and o.receipt->>'provider_shop_id'='5764608224175853542'
   and o.receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9')
  or (x.provider='99food' and x.environment='production'
   and x.external_order_id=a.provider_order_id and x.connection_id::text=o.receipt->>'marketplace_connection_id'
   and s.app_id=o.receipt->>'provider_app_id' and s.app_shop_id=o.receipt->>'provider_app_shop_id'
   and c.external_shop_id=o.receipt->>'provider_shop_id')));
$persisted_scope$;
revoke all on function pitacco_private.marketplace_99food_persisted_scope_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_partner_gate_v2(p_order uuid)
returns table(cutover_at timestamptz)
language sql stable security invoker set search_path='' as $partner_gate$
 select rt.cutover_at from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 where o.id=p_order and rt.partner_enabled and rt.native_enabled and rt.admission_enabled
  and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=x.connection_id::text
 union all
 select p.cutover_at from public.orders o join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.partner_status_enabled
 where o.id=p_order and not (o.receipt?'marketplace_connection_id')
  and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)
  and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id);
$partner_gate$;
revoke all on function pitacco_private.marketplace_99food_partner_gate_v2(uuid) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_own_gate_v2(p_order uuid)
returns table(cutover_at timestamptz)
language sql stable security invoker set search_path='' as $own_gate$
 select rt.cutover_at from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(o.id) a
 where o.id=p_order and rt.own_logistics_enabled and a.delivery_enabled
 union all
 select p.cutover_at from public.orders o
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled and p.own_logistics_enabled
 where o.id=p_order and not (o.receipt?'marketplace_connection_id')
  and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)
  and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id);
$own_gate$;
revoke all on function pitacco_private.marketplace_99food_own_gate_v2(uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_partner_enabled_v2(p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $partner_enabled$
 select pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 and exists(select 1 from pitacco_private.marketplace_99food_runtime_v2 rt where rt.connection_id=p_connection and rt.native_enabled and rt.partner_enabled);
$partner_enabled$;
revoke all on function pitacco_private.marketplace_99food_partner_enabled_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_complete_native_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s uuid:=p_store;
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and p.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;

-- Reconcile an official native accept without repeating provider POST.
-- Exact scoped binding and existing admission are mandatory.
create function pitacco_private.marketplace_99food_reconcile_native_accept_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $native_accept$
declare o public.orders%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=p_connection and p.created_at>=rt.cutover_at
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='marketplace' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,p_store)
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and p.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status is distinct from 'pending' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '100'::jsonb
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and (j.state in ('reserved','acknowledged','uncertain') or j.action<>'confirm'))
 then return 'review';end if;
 update public.orders set status='accepted',
 preparation_status=case when p_status=200 then 'preparing' else 'ready' end,
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',p_status,
 'provider_accept_confirmed_at',clock_timestamp(),
 'provider_external_accept_reconciled',true,
 'provider_recovered_accepted',p_status=200 and o.created_at>=clock_timestamp()-interval '5 minutes')
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action='confirm' and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_production_external_accept_reconciled',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance';
end $native_accept$;
revoke all on function pitacco_private.marketplace_99food_reconcile_native_accept_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_record_partner_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s uuid:=p_store;
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status in (200,400,500) then
  perform pitacco_private.marketplace_99food_reconcile_native_accept_v2(p_connection,s,p_external,p_request,p_status,p_observed);
 end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and receipt->>'provider_finance_state' is distinct from 'unreconciled' and pitacco_private.food99_native_financial_basis(receipt) is not null) then
  if pitacco_private.marketplace_99food_complete_native_v2(p_connection,s,p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;

create function pitacco_private.marketplace_99food_record_rider_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint,p_name text,p_phone text
) returns text language plpgsql security invoker set search_path='' as $rider$
declare s uuid:=p_store;
 oid uuid; cutoff timestamptz; previous pitacco_private.food99_production_rider%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff and o.receipt->>'external_order_id'=p_external
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 -- A terminal order never exposes an active contact. Reassignment clears it.
 if p_delivery=180 or p_status not in (100,200,400,500) then p_name:=null;p_phone:=null;end if;
 if p_name is not null and (char_length(p_name)>160 or p_name~'[[:cntrl:]]') then p_name:=null;end if;
 if p_phone is not null and p_phone!~'^\+?[0-9]{8,15}$' then p_phone:=null;end if;
 select * into previous from pitacco_private.food99_production_rider where order_id=oid;
 if found and previous.event_at>p_event then return 'stale';end if;
 if found and previous.event_at=p_event and p_status in (100,200,400,500) then
  if previous.rider_name is not distinct from p_name and previous.rider_phone is not distinct from p_phone then return 'duplicate';end if;
  -- Two different identities at the same timestamp: fail closed.
  p_name:=null;p_phone:=null;
 end if;
 insert into pitacco_private.food99_production_rider(order_id,event_at,rider_name,rider_phone)
 values(oid,p_event,p_name,p_phone)
 on conflict(order_id) do update set event_at=excluded.event_at,rider_name=excluded.rider_name,rider_phone=excluded.rider_phone;
 return 'advance';
end $rider$;

create or replace function public.pitacco_99food_partner_statuses(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $read$
begin
 if auth.uid() is null or p_store is null or public.is_store_manager(p_store) is not true then
  raise exception 'Loja indisponível' using errcode='42501';
 end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
  'order_id',x.order_id,'state',x.state,'provider_order_status',x.provider_order_status,
  'provider_delivery_status',x.provider_delivery_status,'observed_at',x.observed_at,
  'rider_name',case when x.provider_order_status in (100,200,400,500) and x.state not in ('reassigning','attention') and r.event_at=x.provider_timestamp and o.preparation_status is distinct from 'completed' and o.status in ('pending','accepted') then r.rider_name end,
  'rider_phone',case when x.provider_order_status in (100,200,400,500) and x.state not in ('reassigning','attention') and r.event_at=x.provider_timestamp and o.preparation_status is distinct from 'completed' and o.status in ('pending','accepted') then r.rider_phone end)
  order by x.order_id)
 from pitacco_private.food99_production_partner_status x
 left join pitacco_private.food99_production_rider r on r.order_id=x.order_id
 join pitacco_private.food99_production_admissions a on a.order_id=x.order_id
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 cross join lateral pitacco_private.marketplace_99food_partner_gate_v2(o.id) p
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.created_at>=p.cutover_at and o.receipt->>'external_order_id'=a.provider_order_id
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $read$;

create or replace function pitacco_private.food99_prod_ready_departed(
 p_delivery uuid,p_actor uuid
) returns boolean language sql stable security invoker set search_path='' as $compat$
 select exists(select 1 from public.deliveries d
 join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
 and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id'
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.active and c.fleet_type='propria'
 join pitacco_private.food99_production_actions j on j.order_id=o.id and j.store_id=o.store_id
 and j.action='ready' and j.state='committed' and j.provider_errno=0
 and j.provider_status in (400,500) and j.acknowledged_at is not null and j.committed_at is not null
 where d.id=p_delivery
 and d.source='99food' and d.logistics_provider='loja' and d.status='retirada' and d.collected_at is not null
 and o.source='99food' and o.status='accepted' and o.preparation_status='ready'
 and o.receipt->>'environment'='production' and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb)
 and o.receipt->'test'='false'::jsonb and o.receipt->'is_test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'logistics'='loja'
 and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 and not exists(select 1 from pitacco_private.food99_production_own_journal x where x.order_id=o.id and x.action='dispatch')
 and ((d.batch_id is null and exists(select 1 from public.operation_audit x
 where x.store_id=d.store_id and x.order_id=o.id and x.actor=p_actor and x.action='courier_departed_single'
 and x.details->>'delivery'=d.id::text and x.details->>'courier'=d.courier_id::text))
 or (d.batch_id is not null and exists(select 1 from public.delivery_batches b
 where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
 and b.departed_at is not null and b.completed_at is null))))
$compat$;

-- Production-compatible payment proof (verified online never requires a
-- fictitious collection). Unreconciled secondary receipts remain blocked
-- until the independent operational-finance ledger is ported and tested.
create function pitacco_private.marketplace_99food_payment_ready_v2(p_receipt jsonb,p_total numeric,p_courier uuid)
returns boolean language sql stable security invoker set search_path='' as $pay_ready$
 select coalesce(pitacco_private.courier_payment_details(p_receipt,p_total)->>'state'='paid'
 and ((p_receipt->>'payment' in ('PIX','ONLINE')
 and p_receipt->>'payment_status'='paid'
 and p_receipt->'payment_on_delivery'='false'::jsonb
 and p_receipt->'collect_on_delivery'='false'::jsonb
 and p_receipt->'amount_to_collect'='0'::jsonb
 and not (p_receipt ? 'courier_collection'))
 or (p_receipt->>'payment' in ('CASH','card_on_delivery')
 and p_receipt->'payment_on_delivery'='true'::jsonb
 and p_receipt->'collect_on_delivery'='true'::jsonb
 and pitacco_private.courier_payment_details(p_receipt,p_total)->>'received_by_courier'='true'
 and p_receipt->'courier_collection'->>'courier_id'=p_courier::text)),false)
$pay_ready$;
revoke all on function pitacco_private.marketplace_99food_payment_ready_v2(jsonb,numeric,uuid) from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_prod_own_eligible(
 p_delivery uuid,p_actor uuid,p_action text,p_expected integer
) returns boolean language plpgsql security invoker set search_path='' as $eligible$
declare o public.orders%rowtype; d public.deliveries%rowtype; active_return boolean;
begin
 if p_actor is null or p_action is null or p_action not in ('dispatch','track','verify_code')
 or p_expected is null or p_expected not in (200,400,500) then return false;end if;
 select * into d from public.deliveries where id=p_delivery;
 if not found then return false;end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id;
 if not found
 or o.source is distinct from '99food' or d.source is distinct from '99food'
 or d.logistics_provider is distinct from 'loja' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'is_test' is distinct from 'false'::jsonb
 or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.delivery_code_verified_at is not null
 or d.requires_delivery_code is distinct from true
 or not exists(select 1 from pitacco_private.food99_production_admissions a
  where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
  and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from pitacco_private.marketplace_99food_own_gate_v2(o.id) p where o.created_at>=p.cutover_at)
 or not exists(select 1 from public.couriers c join auth.users u on u.id=c.user_id
  where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor
  and c.active and c.fleet_type='propria' and (u.banned_until is null or u.banned_until<=now()))
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 or exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.state<>'committed' and not (a.action='confirm' and a.state='review' and a.reserved_at is null and a.acknowledged_at is null and a.provider_status=200 and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))
 then return false;end if;
 -- A deployment without the physical return workflow cannot send logistics.
 if to_regclass('pitacco_private.own_delivery_returns') is null then return false;end if;
 select exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id) into active_return;
 if active_return then return false;end if;
 if p_action='dispatch' then
  return p_expected=200 and not(o.receipt ? 'provider_dispatch_confirmed_at') and (
   (d.batch_id is null and exists(select 1 from public.operation_audit a
    where a.store_id=d.store_id and a.order_id=o.id and a.actor=p_actor
    and a.action='courier_departed_single' and a.details->>'delivery'=d.id::text
    and a.details->>'courier'=d.courier_id::text))
   or (d.batch_id is not null and exists(select 1 from public.delivery_batches b
    where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id
    and b.departed_at is not null and b.completed_at is null)));
 end if;
 if p_expected not in (400,500) or (not exists(select 1 from pitacco_private.food99_production_own_journal j
 where j.order_id=o.id and j.delivery_id=d.id and j.courier_id=d.courier_id and j.action='dispatch' and j.state='committed')
 and not pitacco_private.food99_prod_ready_departed(d.id,p_actor))
 then return false;end if;
 if p_action='track' then return true;end if;
 -- The same canonical collection check used by the sandbox courier flow.
 return p_action='verify_code' and d.arrived_at is not null
 and pitacco_private.marketplace_99food_payment_ready_v2(o.receipt,o.gross,d.courier_id);
end $eligible$;
revoke all on function pitacco_private.marketplace_99food_complete_native_v2(uuid,uuid,text,uuid,bigint,bigint),
 pitacco_private.marketplace_99food_record_partner_v2(uuid,uuid,text,uuid,bigint,integer,integer,bigint),
 pitacco_private.marketplace_99food_record_rider_v2(uuid,uuid,text,uuid,bigint,integer,integer,bigint,text,text)
 from public,anon,authenticated,service_role;

-- Bind every own-fleet journal operation to the same order, account and
-- authenticated actor. All physical custody, payment and PIN checks remain
-- in the canonical production functions.
create function pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $delivery_bound$
 select exists(select 1 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.active and c.fleet_type='propria'
 join auth.users u on u.id=c.user_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id and x.store_id=d.store_id
 where d.id=p_delivery and d.store_id=p_store and x.connection_id=p_connection and d.source='99food' and d.logistics_provider='loja'
 and (u.banned_until is null or u.banned_until<=now())
 and pitacco_private.marketplace_99food_persisted_scope_v2(d.order_id,d.store_id));
$delivery_bound$;
create function pitacco_private.marketplace_99food_own_bound_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $own_bound$
 select exists(select 1 from pitacco_private.food99_production_own_journal j
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=j.order_id and x.store_id=j.store_id
 where j.id=p_id and j.store_id=p_store and x.connection_id=p_connection and pitacco_private.marketplace_99food_persisted_scope_v2(j.order_id,j.store_id));
$own_bound$;
create function pitacco_private.marketplace_99food_own_reserve_v2(p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_action text,p_expected integer)
returns uuid language plpgsql security invoker set search_path='' as $own_reserve$
begin
 if not pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store) then return null;end if;
 return pitacco_private.food99_prod_own_reserve(p_delivery,p_actor,p_action,p_expected);
end $own_reserve$;
create function pitacco_private.marketplace_99food_own_can_send_v2(p_id uuid,p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_action text,p_expected integer)
returns boolean language sql security invoker set search_path='' as $own_send$
 select pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store)
 and pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store)
 and pitacco_private.food99_prod_own_can_send(p_id,p_delivery,p_actor,p_action,p_expected);
$own_send$;
create function pitacco_private.marketplace_99food_own_record_v2(p_id uuid,p_connection uuid,p_store uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $own_record$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_record(p_id,p_state,p_errno);
end $own_record$;
create function pitacco_private.marketplace_99food_own_reject_v2(p_id uuid,p_connection uuid,p_store uuid,p_status integer,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $own_reject$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_reject_code(p_id,p_status,p_errno);
end $own_reject$;
create function pitacco_private.marketplace_99food_own_track_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language plpgsql security invoker set search_path='' as $own_track$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_commit_track(p_id);
end $own_track$;
create function pitacco_private.marketplace_99food_own_commit_v2(p_id uuid,p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_status integer,p_observed bigint,p_code boolean)
returns boolean language plpgsql security invoker set search_path='' as $own_commit$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store)
 or not pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store) then return false;end if;
 if p_code is true then return pitacco_private.food99_prod_own_commit_code(p_id,p_delivery,p_actor,p_status,p_observed);end if;
 if p_code is false then return pitacco_private.food99_prod_own_commit_dispatch(p_id,p_delivery,p_actor,p_status,p_observed);end if;
 return false;
end $own_commit$;
revoke all on function pitacco_private.marketplace_99food_delivery_bound_v2(uuid,uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_bound_v2(uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_reserve_v2(uuid,uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_can_send_v2(uuid,uuid,uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_record_v2(uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_reject_v2(uuid,uuid,uuid,integer,integer),
 pitacco_private.marketplace_99food_own_track_v2(uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_commit_v2(uuid,uuid,uuid,uuid,uuid,integer,bigint,boolean)
 from public,anon,authenticated,service_role;

-- Private host inventory. No tokens or secrets leave the vault. Only
-- explicitly enrolled production accounts with an admission gate qualify.
create function pitacco_private.marketplace_99food_runtime_registry_v2()
returns jsonb language sql stable security invoker set search_path='' as $runtime_registry$
 select coalesce(jsonb_agg(jsonb_build_object(
 'store_id',c.store_id,'connection_id',c.id,'app_id',s.app_id,'app_shop_id',s.app_shop_id,
 'shop_id',c.external_shop_id,'slot',c.slot,'environment','production','authorized',true,
 'cutover',floor(extract(epoch from rt.cutover_at))::bigint,
 'actions',rt.actions_enabled,'logistics',rt.own_logistics_enabled and rt.delivery_enabled)
 order by c.store_id,c.slot),'[]'::jsonb)
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 where pitacco_private.marketplace_99food_admission_ready_v2(c.id,c.store_id);
$runtime_registry$;
revoke all on function pitacco_private.marketplace_99food_runtime_registry_v2() from public,anon,authenticated,service_role;

-- Owner-only per-store inventory; no provider credentials, raw events,
-- customer details or image digests. SQL switches are not a live VPS heartbeat.
create function public.pitacco_owner_marketplace_diagnostics_v2(p_store uuid,p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $owner_marketplace_diag$
begin
 if auth.uid() is null or not exists(select 1 from pitacco_private.platform_owner where user_id=auth.uid()) then
  raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('ifood','99food') then raise exception 'Canal inválido';end if;
 if not exists(select 1 from public.stores where id=p_store) then raise exception 'Loja indisponível';end if;
 return jsonb_build_object('configured',exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider=p_provider),
 'rollout_enabled',coalesce((select enabled from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider=p_provider),false),
 'accounts',coalesce((select jsonb_agg(jsonb_build_object(
 'connection_id',c.id,'slot',c.slot,'name',r.name,'state',c.state,'has_logo',r.logo_sha256 is not null,
 'external_shop_id',c.external_shop_id,
 'authorization_registered',case when p_provider='ifood' then exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and m.merchant_id::text=c.external_shop_id and not m.test_only and m.enabled)
 else exists(select 1 from pitacco_private.marketplace_99food_scope_v2 s where s.connection_id=c.id and s.enabled) end,
 'admission_enabled',case when p_provider='99food' then coalesce(rt.admission_enabled,false) else null end,
 'actions_enabled',case when p_provider='99food' then coalesce(rt.actions_enabled,false) else null end,
 'own_logistics_enabled',case when p_provider='99food' then coalesce(rt.own_logistics_enabled,false) else null end,
 'orders_count',(select count(*) from pitacco_private.marketplace_order_identity_v2 x where x.connection_id=c.id and x.store_id=p_store),
 'pending_actions',case when p_provider='99food' then (select count(*) from pitacco_private.food99_production_actions q join pitacco_private.marketplace_order_identity_v2 x on x.order_id=q.order_id and x.store_id=q.store_id where x.connection_id=c.id and q.state in ('queued','reserved','acknowledged','uncertain','review')) else null end)
 order by c.slot)
 from pitacco_private.marketplace_connections_v2 c
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=c.id
 left join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=cur.revision
 left join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 where c.store_id=p_store and c.provider=p_provider and c.environment='production' and c.state<>'retired'),'[]'::jsonb));
end $owner_marketplace_diag$;
revoke all on function public.pitacco_owner_marketplace_diagnostics_v2(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_marketplace_diagnostics_v2(uuid,text) to authenticated;

-- Any NEW print job (including canonical reprint) derives its brand from
-- the durable order binding, not from current brand, client receipt or store.
-- Do not rewrite queued/printed jobs or manufacture new jobs.
create function pitacco_private.marketplace_print_snapshot_v2()
returns trigger language plpgsql security definer set search_path='' as $print_snapshot$
declare snapshot jsonb; n text; rev uuid; logo text;
begin
 select r.name,r.revision,r.logo_sha256 into n,rev,logo
 from pitacco_private.marketplace_order_identity_v2 x
 join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
 where x.order_id=new.order_id and x.store_id=new.store_id and x.environment='production';
 if not found then return new;end if;
 select jsonb_build_object('marketplace_connection_id',x.connection_id,
 'marketplace_identity',jsonb_build_object('connection_id',x.connection_id,'provider',x.provider,'name',n,
 'logo_revision',case when logo is not null then rev::text else null end))
 into snapshot from pitacco_private.marketplace_order_identity_v2 x where x.order_id=new.order_id and x.store_id=new.store_id;
 new.receipt:=coalesce(new.receipt,'{}'::jsonb)||snapshot;
 if left(coalesce(new.receipt_text,''),length(n)+1)<>n||chr(10) then
  new.receipt_text:=n||chr(10)||coalesce(new.receipt_text,'');
 end if;
 return new;
end $print_snapshot$;
revoke all on function pitacco_private.marketplace_print_snapshot_v2() from public,anon,authenticated,service_role;
create trigger marketplace_print_snapshot_v2 before insert on public.print_jobs
for each row execute function pitacco_private.marketplace_print_snapshot_v2();


-- v4 external-stage parity: official observation is not a synthetic ACK.
-- Own fleet can recover acceptance only; external Ready is native-only.
create function pitacco_private.marketplace_99food_external_stage_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $external_stage$
declare o public.orders%rowtype; act text;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(p.id) g
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.created_at>=g.cutover_at and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'logistics' in ('loja','marketplace')
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb
 and p_status=200 then act:='confirm';
 elsif o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb
 and o.receipt->>'logistics'='marketplace' and p_status in (400,500) then act:='ready';
 else return 'review_stage';end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and ((j.action=act and (j.state not in ('queued','review') or j.reserved_at is not null or j.acknowledged_at is not null))
 or (j.action<>act and j.state<>'committed' and not(j.action='confirm' and j.state='review' and j.reserved_at is null and j.acknowledged_at is null and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))))
 then return 'review_journal';end if;
 if act='confirm' then
  update public.orders set status='accepted',accepted_at=coalesce(accepted_at,clock_timestamp()),
   receipt=receipt||jsonb_build_object('provider_status',200,'provider_accept_confirmed_at',clock_timestamp(),
   'provider_external_accept_reconciled',true,'provider_recovered_accepted',o.created_at>=clock_timestamp()-interval '10 minutes')
   where id=o.id;
 else
  update public.orders set preparation_status='ready',
   receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_ready_confirmed_at',clock_timestamp(),'provider_external_ready_reconciled',true)
   where id=o.id;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action=act and state='queued' and reserved_at is null;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_external_stage_reconciled',jsonb_build_object('stage',act,'provider_status',p_status,'observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance_'||act;
end $external_stage$;
revoke all on function pitacco_private.marketplace_99food_external_stage_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;
