-- Initial merchant-owned Uber Direct enrollment. Read-only verification; no delivery capabilities.
begin;
create table if not exists pitacco_private.integration_uber_merchant_setup(
 store_id uuid not null references public.stores(id) on delete restrict,
 environment text not null check(environment in ('sandbox','production')),
 customer_id uuid not null,client_fingerprint text not null check(client_fingerprint ~ '^[0-9a-f]{64}$'),
 credential_revision bigint not null check(credential_revision>0),
 receiver_id uuid not null unique default gen_random_uuid(),
 verified_at timestamptz not null default now(),
 primary key(store_id,environment),unique(environment,customer_id)
);
create table if not exists pitacco_private.integration_uber_merchant_claim(
 id uuid primary key default gen_random_uuid(),store_id uuid not null references public.stores(id) on delete cascade,
 environment text not null check(environment in ('sandbox','production')),
 actor uuid not null,session_id uuid not null,created_at timestamptz not null default now(),
 started_at timestamptz,consumed_at timestamptz,customer_id uuid,client_fingerprint text
);
alter table pitacco_private.integration_uber_merchant_setup enable row level security;
alter table pitacco_private.integration_uber_merchant_claim enable row level security;
revoke all on pitacco_private.integration_uber_merchant_setup,pitacco_private.integration_uber_merchant_claim from public,anon,authenticated,service_role;
create or replace function public.pitacco_uber_merchant_status(p_store uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_uber_merchant_setup%rowtype;configured boolean;
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 if not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into s from pitacco_private.integration_uber_merchant_setup where store_id=p_store and environment=p_environment;
 configured:=found and exists(select 1 from pitacco_private.integration_credential_vault v where v.store_id=p_store and v.provider='uber-direct' and v.environment=p_environment and v.revision=s.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=v.store_id and n.provider=v.provider and n.environment=v.environment and n.revision>v.revision));
 return jsonb_build_object('configured',configured,'revision',coalesce(s.credential_revision,0),'account_verified',configured,'environment_verified',false,'webhook_verified',false,'dispatch_enabled',false,'setup_available',not exists(select 1 from pitacco_private.integration_credential_vault where store_id=p_store and provider='uber-direct' and environment=p_environment) and (exists(select 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled) or (auth.jwt()->>'aal'='aal2' and (p_environment='sandbox' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id')))));
end $f$;
create or replace function public.pitacco_uber_merchant_claim(p_store uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c uuid;sid text:=auth.jwt()->>'session_id';
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 if not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled for share;
 if not found and not coalesce((auth.jwt()->>'aal'='aal2' and (p_environment='sandbox' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'))),false) then raise exception 'Configuração indisponível' using errcode='55000';end if;
 perform pg_advisory_xact_lock(hashtextextended('uber-merchant:'||p_store::text||':'||p_environment,0));
 if exists(select 1 from pitacco_private.integration_credential_vault where store_id=p_store and provider='uber-direct' and environment=p_environment) or exists(select 1 from pitacco_private.integration_uber_merchant_setup where store_id=p_store and environment=p_environment) then raise exception 'Troca de credenciais exige procedimento próprio' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.integration_uber_merchant_claim where store_id=p_store and environment=p_environment and created_at>clock_timestamp()-interval '65 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_uber_merchant_claim where store_id=p_store and environment=p_environment and created_at<clock_timestamp()-interval '1 day';
 insert into pitacco_private.integration_uber_merchant_claim(store_id,environment,actor,session_id) values(p_store,p_environment,auth.uid(),sid::uuid) returning id into c;
 return jsonb_build_object('claim',c,'store_id',p_store,'environment',p_environment,'revision',1);
end $f$;
-- Trusted service reserves the SAME global client-ID budget used by token refresh.
create or replace function public.pitacco_uber_merchant_begin(p_claim uuid,p_store uuid,p_environment text,p_customer uuid,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_uber_merchant_claim%rowtype;t timestamptz:=clock_timestamp();b timestamptz;
begin
 if p_customer is null or p_fingerprint is null or p_fingerprint !~ '^[0-9a-f]{64}$' then raise exception 'Credencial inválida' using errcode='22023';end if;
 -- Recheck authorization after locking the stored claim.
 perform pg_advisory_xact_lock(hashtextextended('uber-merchant:'||p_store::text||':'||p_environment,0));
 select * into c from pitacco_private.integration_uber_merchant_claim where id=p_claim and store_id=p_store and environment=p_environment for update;
 if not found or c.started_at is not null or c.consumed_at is not null or c.created_at<t-interval '60 seconds' or not pitacco_private.integration_lalamove_manager_allowed(p_store,c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled for share;
 if not found and not (p_environment='sandbox' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,c.actor,c.session_id::text)) then raise exception 'Configuração indisponível' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.integration_uber_merchant_setup where environment=p_environment and customer_id=p_customer) then raise exception 'Conta indisponível' using errcode='55000';end if;
 insert into pitacco_private.integration_uber_token_budget(client_fingerprint,next_allowed_at) values(p_fingerprint,t) on conflict do nothing;
 select next_allowed_at into b from pitacco_private.integration_uber_token_budget where client_fingerprint=p_fingerprint for update;
 if b>t then return jsonb_build_object('authorized',false);end if;
 update pitacco_private.integration_uber_token_budget set next_allowed_at=t+interval '61 seconds' where client_fingerprint=p_fingerprint;
 update pitacco_private.integration_uber_merchant_claim set started_at=t,customer_id=p_customer,client_fingerprint=p_fingerprint where id=c.id;
 return jsonb_build_object('authorized',true,'claim',c.id,'store_id',p_store,'environment',p_environment,'revision',1);
end $f$;
-- Atomically save credentials AND the initial verified OAuth token for reuse.
create or replace function public.pitacco_uber_merchant_commit(p_claim uuid,p_store uuid,p_environment text,p_customer uuid,p_fingerprint text,p_key_id text,p_iv text,p_ciphertext text,p_token_iv text,p_token_ciphertext text,p_expires_ms bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_uber_merchant_claim%rowtype;t timestamptz:=clock_timestamp();e timestamptz;
begin
 -- Recheck authorization after locking the stored claim.
 perform pg_advisory_xact_lock(hashtextextended('uber-merchant:'||p_store::text||':'||p_environment,0));
 select * into c from pitacco_private.integration_uber_merchant_claim where id=p_claim and store_id=p_store and environment=p_environment for update;
 if not found or c.started_at is null or c.started_at<t-interval '60 seconds' or c.consumed_at is not null or c.customer_id is distinct from p_customer or c.client_fingerprint is distinct from p_fingerprint or not pitacco_private.integration_lalamove_manager_allowed(p_store,c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled for share;
 if not found and not (p_environment='sandbox' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,c.actor,c.session_id::text)) then raise exception 'Configuração indisponível' using errcode='55000';end if;
 if p_expires_ms is null or p_expires_ms<=floor(extract(epoch from t)*1000) or p_expires_ms>floor(extract(epoch from t+interval '31 days')*1000) then raise exception 'Token inválido' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where store_id=p_store and provider='uber-direct' and environment=p_environment) then raise exception 'Atualize a situação' using errcode='40001';end if;
 e:=to_timestamp(p_expires_ms::double precision/1000);
 insert into pitacco_private.integration_uber_merchant_setup(store_id,environment,customer_id,client_fingerprint,credential_revision) values(p_store,p_environment,p_customer,p_fingerprint,1);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('uber-direct',p_environment,p_store,1,p_key_id,p_iv,p_ciphertext);
 insert into pitacco_private.integration_uber_token_cache(store_id,environment,credential_revision,client_fingerprint,token_id,expires_at,refresh_at,key_id,iv,ciphertext) values(p_store,p_environment,1,p_fingerprint,c.id,e,e-least(interval '5 minutes',(e-t)/10),p_key_id,p_token_iv,p_token_ciphertext);
 update pitacco_private.integration_uber_merchant_claim set consumed_at=t where id=c.id;
 return jsonb_build_object('configured',true,'revision',1,'account_verified',true,'environment_verified',false,'webhook_verified',false,'dispatch_enabled',false);
end $f$;
revoke all on function public.pitacco_uber_merchant_status(uuid,text),public.pitacco_uber_merchant_claim(uuid,text),public.pitacco_uber_merchant_begin(uuid,uuid,text,uuid,text),public.pitacco_uber_merchant_commit(uuid,uuid,text,uuid,text,text,text,text,text,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_uber_merchant_status(uuid,text),public.pitacco_uber_merchant_claim(uuid,text) to authenticated;
grant execute on function public.pitacco_uber_merchant_begin(uuid,uuid,text,uuid,text),public.pitacco_uber_merchant_commit(uuid,uuid,text,uuid,text,text,text,text,text,text,bigint) to service_role;
commit;
