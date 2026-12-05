-- Production OAuth pilot ONLY. Empty allowlist by default. No payment or split permissions.
-- Operator must bind the exact approved store UUID and independently verified seller account ID in the VPS.
begin;
create table if not exists pitacco_private.mp_production_pilot(
 singleton boolean primary key default true check(singleton),
 store_id uuid not null unique references public.stores(id) on delete restrict,
 expected_merchant_user_id text not null check(expected_merchant_user_id ~ '^[1-9][0-9]{0,29}create table if not exists pitacco_private.mp_production_oauth_claim(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 actor uuid not null, session_id uuid not null,
 platform_revision bigint not null check(platform_revision>0),
 state_hash text not null unique check(state_hash ~ '^[A-Za-z0-9_-]{43}$'),
 key_id text not null check(key_id ~ '^[A-Za-z0-9_-]{1,64}$'),
 iv text check(iv ~ '^[A-Za-z0-9+/]{16}$'),
 ciphertext text check(length(ciphertext) between 24 and 43712 and ciphertext ~ '^[A-Za-z0-9+/]+={0,2}$'),
 created_at timestamptz not null default now(), consumed_at timestamptz, committed_at timestamptz,
 check((consumed_at is null and iv is not null and ciphertext is not null) or (consumed_at is not null and iv is null and ciphertext is null))
);
alter table pitacco_private.mp_production_oauth_claim enable row level security;
revoke all on pitacco_private.mp_production_oauth_claim from public,anon,authenticated,service_role;
create table if not exists pitacco_private.mp_production_oauth_connection(
 store_id uuid primary key references public.stores(id) on delete restrict,
 merchant_user_id text not null unique check(merchant_user_id ~ '^[0-9]{1,30}$'),
 platform_revision bigint not null check(platform_revision>0),
 credential_revision bigint not null check(credential_revision=1),
 expires_at timestamptz not null, connected_at timestamptz not null default now()
);
alter table pitacco_private.mp_production_oauth_connection enable row level security;
revoke all on pitacco_private.mp_production_oauth_connection from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_production_oauth_authorize(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('actor',auth.uid(),'session_id',auth.jwt()->>'session_id','store_id',p_store);
end $f$;
create or replace function public.pitacco_mp_production_oauth_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; active boolean;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store;
 select exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) into active;
 return jsonb_build_object('connected',active and c.expires_at>now(),'configured',c.store_id is not null,'expires_at',c.expires_at,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;
create or replace function public.pitacco_mp_production_oauth_start(p_store uuid,p_actor uuid,p_session uuid,p_platform_revision bigint,p_state_hash text,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare claim_id uuid;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=p_platform_revision and revoked_at is null) then raise exception 'Credencial indisponível';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) then raise exception 'Reconexão requer procedimento próprio';end if;
 if exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>now()-interval '30 seconds') then raise exception 'Aguarde';end if;
 delete from pitacco_private.mp_production_oauth_claim where created_at<now()-interval '1 day';
 -- Revoke older outstanding authorizations when a newer one is requested.
 delete from pitacco_private.mp_production_oauth_claim where store_id=p_store and consumed_at is null;
 insert into pitacco_private.mp_production_oauth_claim(store_id,actor,session_id,platform_revision,state_hash,key_id,iv,ciphertext) values(p_store,p_actor,p_session,p_platform_revision,p_state_hash,p_key_id,p_iv,p_ciphertext) returning id into claim_id;
 return jsonb_build_object('started',true,'claim',claim_id);
end $f$;
create or replace function public.pitacco_mp_production_oauth_consume(p_store uuid,p_actor uuid,p_session uuid,p_state_hash text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where store_id=p_store and actor=p_actor and session_id=p_session and state_hash=p_state_hash and consumed_at is null and created_at>now()-interval '10 minutes' for update;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Autorização inválida' using errcode='42501';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) then raise exception 'Loja já vinculada';end if;
 update pitacco_private.mp_production_oauth_claim set consumed_at=now(),iv=null,ciphertext=null where id=c.id;
 return jsonb_build_object('claim',c.id,'platform_revision',c.platform_revision,'version',1,'key_id',c.key_id,'iv',c.iv,'ciphertext',c.ciphertext);
end $f$;
create or replace function public.pitacco_mp_production_oauth_commit(p_claim uuid,p_store uuid,p_actor uuid,p_session uuid,p_merchant_user_id text,p_expires_at timestamptz,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p_claim and store_id=p_store and actor=p_actor and session_id=p_session and consumed_at>now()-interval '60 seconds' and committed_at is null for update;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) or exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>c.created_at) then raise exception 'Autorização inválida' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.mp_production_pilot where singleton and enabled and store_id=p_store and expected_merchant_user_id=p_merchant_user_id) then raise exception 'Conta recebedora divergente' using errcode='42501';end if;
 if p_expires_at is null or p_expires_at<=now() or p_expires_at>now()+interval '366 days' or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) then raise exception 'Vínculo inválido';end if;
 insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values(p_store,p_merchant_user_id,c.platform_revision,1,p_expires_at);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production',p_store,1,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.mp_production_oauth_claim set committed_at=now() where id=c.id;
 return jsonb_build_object('connected',true,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;
revoke all on function public.pitacco_mp_production_oauth_authorize(uuid),public.pitacco_mp_production_oauth_status(uuid),public.pitacco_mp_production_oauth_start(uuid,uuid,uuid,bigint,text,text,text,text),public.pitacco_mp_production_oauth_consume(uuid,uuid,uuid,text),public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_production_oauth_authorize(uuid),public.pitacco_mp_production_oauth_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_production_oauth_start(uuid,uuid,uuid,bigint,text,text,text,text),public.pitacco_mp_production_oauth_consume(uuid,uuid,uuid,text),public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text) to service_role;
commit;
),
 enabled boolean not null default false,
 created_at timestamptz not null default now()
);
alter table pitacco_private.mp_production_pilot enable row level security;
revoke all on pitacco_private.mp_production_pilot from public,anon,authenticated,service_role;
create or replace function pitacco_private.mp_production_pilot_allowed(p_store uuid,p_actor uuid,p_session text)
returns boolean language sql stable set search_path='' as $f$
 select coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,p_actor,p_session),false)
 and exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled)
$f$;
revoke all on function pitacco_private.mp_production_pilot_allowed(uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_production_oauth_envelope(p_store uuid,p_actor uuid,p_session uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if not pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text) then raise exception 'Sem permissão' using errcode='42501';end if;
 return (select jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext)
 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revoked_at is null order by v.revision desc limit 1);
end $f$;
revoke all on function public.pitacco_mp_production_oauth_envelope(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_production_oauth_envelope(uuid,uuid,uuid) to service_role;
create table if not exists pitacco_private.mp_production_oauth_claim(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 actor uuid not null, session_id uuid not null,
 platform_revision bigint not null check(platform_revision>0),
 state_hash text not null unique check(state_hash ~ '^[A-Za-z0-9_-]{43}$'),
 key_id text not null check(key_id ~ '^[A-Za-z0-9_-]{1,64}$'),
 iv text check(iv ~ '^[A-Za-z0-9+/]{16}$'),
 ciphertext text check(length(ciphertext) between 24 and 43712 and ciphertext ~ '^[A-Za-z0-9+/]+={0,2}$'),
 created_at timestamptz not null default now(), consumed_at timestamptz, committed_at timestamptz,
 check((consumed_at is null and iv is not null and ciphertext is not null) or (consumed_at is not null and iv is null and ciphertext is null))
);
alter table pitacco_private.mp_production_oauth_claim enable row level security;
revoke all on pitacco_private.mp_production_oauth_claim from public,anon,authenticated,service_role;
create table if not exists pitacco_private.mp_production_oauth_connection(
 store_id uuid primary key references public.stores(id) on delete restrict,
 merchant_user_id text not null unique check(merchant_user_id ~ '^[0-9]{1,30}$'),
 platform_revision bigint not null check(platform_revision>0),
 credential_revision bigint not null check(credential_revision=1),
 expires_at timestamptz not null, connected_at timestamptz not null default now()
);
alter table pitacco_private.mp_production_oauth_connection enable row level security;
revoke all on pitacco_private.mp_production_oauth_connection from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_production_oauth_authorize(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('actor',auth.uid(),'session_id',auth.jwt()->>'session_id','store_id',p_store);
end $f$;
create or replace function public.pitacco_mp_production_oauth_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; active boolean;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store;
 select exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) into active;
 return jsonb_build_object('connected',active and c.expires_at>now(),'configured',c.store_id is not null,'expires_at',c.expires_at,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;
create or replace function public.pitacco_mp_production_oauth_start(p_store uuid,p_actor uuid,p_session uuid,p_platform_revision bigint,p_state_hash text,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare claim_id uuid;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=p_platform_revision and revoked_at is null) then raise exception 'Credencial indisponível';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) then raise exception 'Reconexão requer procedimento próprio';end if;
 if exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>now()-interval '30 seconds') then raise exception 'Aguarde';end if;
 delete from pitacco_private.mp_production_oauth_claim where created_at<now()-interval '1 day';
 -- Revoke older outstanding authorizations when a newer one is requested.
 delete from pitacco_private.mp_production_oauth_claim where store_id=p_store and consumed_at is null;
 insert into pitacco_private.mp_production_oauth_claim(store_id,actor,session_id,platform_revision,state_hash,key_id,iv,ciphertext) values(p_store,p_actor,p_session,p_platform_revision,p_state_hash,p_key_id,p_iv,p_ciphertext) returning id into claim_id;
 return jsonb_build_object('started',true,'claim',claim_id);
end $f$;
create or replace function public.pitacco_mp_production_oauth_consume(p_store uuid,p_actor uuid,p_session uuid,p_state_hash text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where store_id=p_store and actor=p_actor and session_id=p_session and state_hash=p_state_hash and consumed_at is null and created_at>now()-interval '10 minutes' for update;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Autorização inválida' using errcode='42501';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) then raise exception 'Loja já vinculada';end if;
 update pitacco_private.mp_production_oauth_claim set consumed_at=now(),iv=null,ciphertext=null where id=c.id;
 return jsonb_build_object('claim',c.id,'platform_revision',c.platform_revision,'version',1,'key_id',c.key_id,'iv',c.iv,'ciphertext',c.ciphertext);
end $f$;
create or replace function public.pitacco_mp_production_oauth_commit(p_claim uuid,p_store uuid,p_actor uuid,p_session uuid,p_merchant_user_id text,p_expires_at timestamptz,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p_claim and store_id=p_store and actor=p_actor and session_id=p_session and consumed_at>now()-interval '60 seconds' and committed_at is null for update;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) or exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>c.created_at) then raise exception 'Autorização inválida' using errcode='42501';end if;
 if p_expires_at is null or p_expires_at<=now() or p_expires_at>now()+interval '366 days' or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) then raise exception 'Vínculo inválido';end if;
 insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values(p_store,p_merchant_user_id,c.platform_revision,1,p_expires_at);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production',p_store,1,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.mp_production_oauth_claim set committed_at=now() where id=c.id;
 return jsonb_build_object('connected',true,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;
revoke all on function public.pitacco_mp_production_oauth_authorize(uuid),public.pitacco_mp_production_oauth_status(uuid),public.pitacco_mp_production_oauth_start(uuid,uuid,uuid,bigint,text,text,text,text),public.pitacco_mp_production_oauth_consume(uuid,uuid,uuid,text),public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_production_oauth_authorize(uuid),public.pitacco_mp_production_oauth_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_production_oauth_start(uuid,uuid,uuid,bigint,text,text,text,text),public.pitacco_mp_production_oauth_consume(uuid,uuid,uuid,text),public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text) to service_role;
commit;
