-- Private service mapping registry; no default city or vehicle guesses.
-- Only an authorized database deployment may populate verified mappings.
begin;
create table if not exists pitacco_private.integration_lalamove_quote_service(
 store_id uuid not null references public.stores(id) on delete restrict,
 environment text not null check(environment in ('sandbox','production')),
 credential_revision bigint not null check(credential_revision>0),
 account_fingerprint text not null check(account_fingerprint ~ '^[0-9a-f]{64}$'),
 store_city text not null check(length(btrim(store_city)) between 1 and 120),
 store_state text not null check(store_state ~ '^[A-Z]{2}$'),
 city_code text not null check(city_code ~ '^BR[ _][A-Z0-9]{2,8}$'),
 service_type text not null check(service_type ~ '^[A-Z0-9_]{1,80}$'),
 vehicle text not null check(vehicle in ('bike','moto')),
 enabled boolean not null default false,
 primary key(store_id,environment,credential_revision,city_code,service_type)
);
alter table pitacco_private.integration_lalamove_quote_service enable row level security;
revoke all on pitacco_private.integration_lalamove_quote_service from public,anon,authenticated,service_role;
create or replace function public.pitacco_delivery_hub_lalamove_quote_context(p_store uuid,p_order uuid,p_actor uuid,p_session uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare b jsonb;s pitacco_private.integration_lalamove_merchant_setup%rowtype;v pitacco_private.integration_credential_vault%rowtype;r pitacco_private.integration_provider_release%rowtype;c pitacco_private.integration_store_connection%rowtype;m jsonb;city text;
begin
 b:=public.pitacco_delivery_hub_route_basis(p_store,p_order,p_actor,p_session);
 if b is null then return null;end if;
 select * into r from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled for share;
 if not found then return null;end if;
 select * into c from pitacco_private.integration_store_connection where store_id=p_store and provider='lalamove' and store_eligible and connected and credentials_verified and store_enabled and 'delivery.quote'=any(capabilities) for share;
 if not found then return null;end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='production' for share;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.store_id=p_store and a.provider='lalamove' and a.environment='production' and a.revision=s.credential_revision and a.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=a.store_id and n.provider=a.provider and n.environment=a.environment and n.revision>a.revision) for share;
 if not found then return null;end if;
 select case when count(distinct x.city_code)=1 then min(x.city_code) end,
 coalesce(jsonb_agg(jsonb_build_object('cityCode',x.city_code,'serviceType',x.service_type,'vehicle',x.vehicle,'environment',x.environment,'credentialRevision',x.credential_revision,'accountFingerprint',x.account_fingerprint,'serviceVerified',true) order by x.service_type),'[]'::jsonb)
 into city,m from pitacco_private.integration_lalamove_quote_service x
 where x.store_id=p_store and x.environment='production' and x.credential_revision=s.credential_revision and x.account_fingerprint=s.account_fingerprint and x.enabled and lower(btrim(x.store_city))=lower(btrim(b#>>'{origin,city}')) and x.store_state=b#>>'{origin,state}';
 if city is null or jsonb_array_length(m) not between 1 and 8 then return null;end if;
 return jsonb_build_object('basis',b,'accountReference',s.account_fingerprint,'credentialRevision',s.credential_revision,'connectionRevision',c.revision,'releaseRevision',r.revision,'cityCode',city,'serviceMappings',m,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_delivery_hub_lalamove_quote_context(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_lalamove_quote_context(uuid,uuid,uuid,uuid) to service_role;
-- The user's verified Data API JWT, not browser fields, provides actor/session.
-- Return no account, location or credential information to the caller.
create or replace function public.pitacco_merchant_delivery_quote_authorize(p_store uuid,p_order uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid();sid text:=auth.jwt()->>'session_id';c jsonb;
begin
 if a is null or sid is null or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 if pitacco_private.integration_own_courier_available(p_store) then return jsonb_build_object('available',false,'reason','own_priority');end if;
 c:=public.pitacco_delivery_hub_lalamove_quote_context(p_store,p_order,a,sid::uuid);
 if c is null then return jsonb_build_object('available',false);end if;
 return jsonb_build_object('available',true,'actorId',a,'sessionId',sid,'storeId',p_store,'orderId',p_order);
end $f$;
revoke all on function public.pitacco_merchant_delivery_quote_authorize(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_delivery_quote_authorize(uuid,uuid) to authenticated;
commit;
