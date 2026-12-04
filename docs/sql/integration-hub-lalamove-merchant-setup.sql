-- Staged merchant-owned Lalamove production credential setup.
-- This does not grant delivery capabilities or activate a connection.
begin;
create table if not exists pitacco_private.integration_lalamove_merchant_setup(
 store_id uuid not null references public.stores(id) on delete restrict,
 environment text not null check(environment in ('sandbox','production')),
 primary key(store_id,environment),
 account_fingerprint text not null unique check(account_fingerprint ~ '^[0-9a-f]{64}$'),
 receiver_id uuid not null unique default gen_random_uuid(),
 credential_revision bigint not null check(credential_revision>0),
 verified_at timestamptz not null default now(),
 city_count integer not null check(city_count between 0 and 500),
 preferred_vehicle text not null default 'moto' check(preferred_vehicle in ('moto','car','van')),
 webhook_verified boolean not null default false
);
alter table pitacco_private.integration_lalamove_merchant_setup enable row level security;
revoke all on pitacco_private.integration_lalamove_merchant_setup from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_lalamove_merchant_claim(
 id uuid primary key default gen_random_uuid(),store_id uuid not null references public.stores(id) on delete cascade,
 environment text not null check(environment in ('sandbox','production')),
 actor uuid not null,session_id uuid not null,revision bigint not null,created_at timestamptz not null default now(),consumed_at timestamptz
);
alter table pitacco_private.integration_lalamove_merchant_claim enable row level security;
revoke all on pitacco_private.integration_lalamove_merchant_claim from public,anon,authenticated,service_role;
create or replace function pitacco_private.integration_lalamove_manager_allowed(p_store uuid,p_actor uuid,p_session text)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from public.store_members m join auth.users u on u.id=m.user_id join auth.sessions s on s.user_id=u.id
 where m.store_id=p_store and m.user_id=p_actor and m.role='gestor' and s.id::text=p_session and (s.not_after is null or s.not_after>now()) and (u.banned_until is null or u.banned_until<=now()))
 and not exists(select 1 from pitacco_private.staff_restricted_identities where user_id=p_actor)
$f$;
revoke all on function pitacco_private.integration_lalamove_manager_allowed(uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_lalamove_merchant_setup_status(p_store uuid,p_environment text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment=p_environment;
 return jsonb_build_object('configured',found,'revision',coalesce(s.credential_revision,0),'verified_at',s.verified_at,'city_count',s.city_count,'preferred_vehicle',coalesce(s.preferred_vehicle,'moto'),'webhook_verified',coalesce(s.webhook_verified,false),'dispatch_enabled',false,'setup_available',exists(select 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled));
end $f$;
create or replace function public.pitacco_lalamove_merchant_setup_claim(p_store uuid,p_environment text,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id';r bigint;c uuid;
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 if a is null or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled) then raise exception 'Configuração indisponível' using errcode='55000';end if;
 perform pg_advisory_xact_lock(hashtextextended('lalamove-merchant:'||p_store::text||':'||p_environment,0));
 select coalesce(max(revision),0) into r from pitacco_private.integration_credential_vault where provider='lalamove' and environment=p_environment and store_id=p_store;
 if p_revision is distinct from r then raise exception 'Atualize a situação' using errcode='40001';end if;
 -- Initial enrollment only. Rotation must preserve in-flight deliveries and webhook history.
 if r<>0 or exists(select 1 from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment=p_environment) then raise exception 'Troca de credenciais exige procedimento próprio' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.integration_lalamove_merchant_claim where store_id=p_store and environment=p_environment and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_lalamove_merchant_claim where store_id=p_store and environment=p_environment and created_at<now()-interval '1 day';
 insert into pitacco_private.integration_lalamove_merchant_claim(store_id,environment,actor,session_id,revision) values(p_store,p_environment,a,sid::uuid,1) returning id into c;
 return jsonb_build_object('claim',c,'store_id',p_store,'environment',p_environment,'revision',1);
end $f$;
create or replace function public.pitacco_lalamove_merchant_setup_commit(p_claim uuid,p_store uuid,p_environment text,p_fingerprint text,p_city_count integer,p_vehicle text,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_lalamove_merchant_claim%rowtype;
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('lalamove-merchant:'||p_store::text||':'||p_environment,0));
 select * into c from pitacco_private.integration_lalamove_merchant_claim where id=p_claim and store_id=p_store and environment=p_environment for update;
 if not found or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_lalamove_manager_allowed(c.store_id,c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled for share;
 if not found then raise exception 'Configuração indisponível' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='lalamove' and environment=p_environment and store_id=p_store) then raise exception 'Atualize a situação' using errcode='40001';end if;
 insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,credential_revision,city_count,preferred_vehicle) values(p_store,p_environment,p_fingerprint,c.revision,p_city_count,p_vehicle);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('lalamove',p_environment,p_store,c.revision,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.integration_lalamove_merchant_claim set consumed_at=now() where id=c.id;
 return jsonb_build_object('configured',true,'revision',c.revision,'webhook_verified',false,'dispatch_enabled',false);
end $f$;
revoke all on function public.pitacco_lalamove_merchant_setup_status(uuid,text),public.pitacco_lalamove_merchant_setup_claim(uuid,text,bigint),public.pitacco_lalamove_merchant_setup_commit(uuid,uuid,text,text,integer,text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_merchant_setup_status(uuid,text),public.pitacco_lalamove_merchant_setup_claim(uuid,text,bigint) to authenticated;
grant execute on function public.pitacco_lalamove_merchant_setup_commit(uuid,uuid,text,text,integer,text,text,text,text) to service_role;
-- Generic modal preference only; each quote resolves the current city service key.
create or replace function public.pitacco_lalamove_merchant_vehicle(p_store uuid,p_environment text,p_vehicle text)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_environment is null or p_environment not in ('sandbox','production') or p_vehicle is null or p_vehicle not in ('moto','car','van') then raise exception 'Preferência inválida' using errcode='22023';end if;
 update pitacco_private.integration_lalamove_merchant_setup set preferred_vehicle=p_vehicle where store_id=p_store and environment=p_environment;
 if not found then raise exception 'Conexão indisponível' using errcode='55000';end if;
 return jsonb_build_object('preferred_vehicle',p_vehicle);
end $f$;
revoke all on function public.pitacco_lalamove_merchant_vehicle(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_merchant_vehicle(uuid,text,text) to authenticated;
commit;
