-- Staged server-only Uber Direct BYOK OAuth cache. No merchant enrollment or dispatch.
begin;
create table if not exists pitacco_private.integration_uber_token_cache(
 store_id uuid not null references public.stores(id) on delete cascade,
 environment text not null check(environment in ('sandbox','production')),
 credential_revision bigint not null check(credential_revision>0),
 client_fingerprint text not null check(client_fingerprint ~ '^[0-9a-f]{64}$'),
 token_id uuid, expires_at timestamptz, refresh_at timestamptz,
 key_id text check(key_id ~ '^[A-Za-z0-9_-]{1,64}$'),
 iv text check(iv ~ '^[A-Za-z0-9+/]{16}$'),
 ciphertext text check(length(ciphertext) between 24 and 43712 and ciphertext ~ '^[A-Za-z0-9+/]+={0,2}$'),
 lease_id uuid,lease_until timestamptz,
 primary key(store_id,environment,credential_revision),
 check((lease_id is null)=(lease_until is null)),
 check((token_id is null and expires_at is null and refresh_at is null and key_id is null and iv is null and ciphertext is null) or
       (token_id is not null and expires_at is not null and refresh_at is not null and key_id is not null and iv is not null and ciphertext is not null and refresh_at<expires_at))
);
create table if not exists pitacco_private.integration_uber_token_budget(
 client_fingerprint text primary key check(client_fingerprint ~ '^[0-9a-f]{64}$'),
 next_allowed_at timestamptz not null
);
alter table pitacco_private.integration_uber_token_cache enable row level security;
alter table pitacco_private.integration_uber_token_budget enable row level security;
revoke all on pitacco_private.integration_uber_token_cache,pitacco_private.integration_uber_token_budget from public,anon,authenticated,service_role;
-- Lock the exact currently active encrypted merchant credential revision. Callers
-- must independently authorize the order and decrypt credentials server-side.
create or replace function pitacco_private.integration_uber_token_scope(p_store uuid,p_environment text,p_revision bigint,p_client_fingerprint text)
returns void language plpgsql set search_path='' as $f$
begin
 if p_store is null or p_environment is null or p_environment not in ('sandbox','production') or p_revision is null or p_revision<1 or p_client_fingerprint is null or p_client_fingerprint !~ '^[0-9a-f]{64}$' then raise exception 'Escopo inválido' using errcode='22023';end if;
 perform 1 from pitacco_private.integration_credential_vault v where v.provider='uber-direct' and v.environment=p_environment and v.store_id=p_store and v.revision=p_revision and v.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)
 for share;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
end $f$;
revoke all on function pitacco_private.integration_uber_token_scope(uuid,text,bigint,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_uber_token_claim(p_store uuid,p_environment text,p_revision bigint,p_client_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_uber_token_cache%rowtype; t timestamptz:=clock_timestamp(); b timestamptz; l uuid;
begin
 perform pitacco_private.integration_uber_token_scope(p_store,p_environment,p_revision,p_client_fingerprint);
 insert into pitacco_private.integration_uber_token_cache(store_id,environment,credential_revision,client_fingerprint) values(p_store,p_environment,p_revision,p_client_fingerprint) on conflict do nothing;
 select * into c from pitacco_private.integration_uber_token_cache where store_id=p_store and environment=p_environment and credential_revision=p_revision for update;
 if c.client_fingerprint<>p_client_fingerprint then raise exception 'Escopo divergente' using errcode='42501';end if;
 if c.token_id is not null and c.refresh_at>t then
  return jsonb_build_object('state','cached','token_id',c.token_id,'expires_at',floor(extract(epoch from c.expires_at)*1000)::bigint,'envelope',jsonb_build_object('version',1,'key_id',c.key_id,'iv',c.iv,'ciphertext',c.ciphertext));
 end if;
 if c.lease_until>t then return jsonb_build_object('state','busy');end if;
 -- Conservative application-wide budget: at most one generation attempt per
 -- minute per client ID, across stores/environments. Failures consume budget too.
 insert into pitacco_private.integration_uber_token_budget(client_fingerprint,next_allowed_at) values(p_client_fingerprint,t) on conflict do nothing;
 select next_allowed_at into b from pitacco_private.integration_uber_token_budget where client_fingerprint=p_client_fingerprint for update;
 if b>t then
  if c.token_id is not null and c.expires_at>t+interval '15 seconds' then
   return jsonb_build_object('state','cached','token_id',c.token_id,'expires_at',floor(extract(epoch from c.expires_at)*1000)::bigint,'envelope',jsonb_build_object('version',1,'key_id',c.key_id,'iv',c.iv,'ciphertext',c.ciphertext));
  end if;
  return jsonb_build_object('state','cooldown');
 end if;
 l:=gen_random_uuid();
 update pitacco_private.integration_uber_token_budget set next_allowed_at=t+interval '61 seconds' where client_fingerprint=p_client_fingerprint;
 update pitacco_private.integration_uber_token_cache set lease_id=l,lease_until=t+interval '45 seconds' where store_id=p_store and environment=p_environment and credential_revision=p_revision;
 return jsonb_build_object('state','refresh','lease_id',l);
end $f$;
create or replace function public.pitacco_uber_token_complete(p_store uuid,p_environment text,p_revision bigint,p_client_fingerprint text,p_lease uuid,p_expires_ms bigint,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_uber_token_cache%rowtype; t timestamptz:=clock_timestamp(); e timestamptz;
begin
 perform pitacco_private.integration_uber_token_scope(p_store,p_environment,p_revision,p_client_fingerprint);
 select * into c from pitacco_private.integration_uber_token_cache where store_id=p_store and environment=p_environment and credential_revision=p_revision for update;
 if not found or c.client_fingerprint<>p_client_fingerprint or p_lease is null or c.lease_id is distinct from p_lease or c.lease_until<=t then return jsonb_build_object('committed',false);end if;
 if p_expires_ms is null and p_key_id is null and p_iv is null and p_ciphertext is null then
  update pitacco_private.integration_uber_token_cache set lease_id=null,lease_until=null where store_id=p_store and environment=p_environment and credential_revision=p_revision;
  return jsonb_build_object('committed',false);
 end if;
 if p_expires_ms is null or p_expires_ms<=floor(extract(epoch from t)*1000) or p_expires_ms>floor(extract(epoch from t+interval '31 days')*1000) or p_key_id is null or p_iv is null or p_ciphertext is null then raise exception 'Token inválido' using errcode='22023';end if;
 e:=to_timestamp(p_expires_ms::double precision/1000);
 update pitacco_private.integration_uber_token_cache set token_id=p_lease,expires_at=e,refresh_at=e-least(interval '5 minutes',(e-t)/10),key_id=p_key_id,iv=p_iv,ciphertext=p_ciphertext,lease_id=null,lease_until=null where store_id=p_store and environment=p_environment and credential_revision=p_revision;
 return jsonb_build_object('committed',true);
end $f$;
create or replace function public.pitacco_uber_token_invalidate(p_store uuid,p_environment text,p_revision bigint,p_client_fingerprint text,p_token uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 perform pitacco_private.integration_uber_token_scope(p_store,p_environment,p_revision,p_client_fingerprint);
 update pitacco_private.integration_uber_token_cache set token_id=null,expires_at=null,refresh_at=null,key_id=null,iv=null,ciphertext=null where store_id=p_store and environment=p_environment and credential_revision=p_revision and client_fingerprint=p_client_fingerprint and token_id=p_token;
 return jsonb_build_object('invalidated',found);
end $f$;
revoke all on function public.pitacco_uber_token_claim(uuid,text,bigint,text),public.pitacco_uber_token_complete(uuid,text,bigint,text,uuid,bigint,text,text,text),public.pitacco_uber_token_invalidate(uuid,text,bigint,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_uber_token_claim(uuid,text,bigint,text),public.pitacco_uber_token_complete(uuid,text,bigint,text,uuid,bigint,text,text,text),public.pitacco_uber_token_invalidate(uuid,text,bigint,text,uuid) to service_role;
commit;
