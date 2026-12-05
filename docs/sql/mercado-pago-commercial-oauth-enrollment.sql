-- Commercial account enrollment only. The pilot payment gates are unchanged.
begin;
create table if not exists pitacco_private.mp_commercial_oauth_release(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false
);
alter table pitacco_private.mp_commercial_oauth_release enable row level security;
revoke all on pitacco_private.mp_commercial_oauth_release from public,anon,authenticated,service_role;
insert into pitacco_private.mp_commercial_oauth_release(singleton) values(true) on conflict do nothing;
create or replace function pitacco_private.mp_production_enrollment_allowed(p_store uuid,p_actor uuid,p_session text)
returns boolean language sql stable set search_path='' as $f$
 select coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session),false)
 or (
  not exists(select 1 from pitacco_private.mp_production_pilot where store_id=p_store)
  and exists(select 1 from pitacco_private.mp_commercial_oauth_release where singleton and enabled)
  and exists(select 1 from pitacco_private.integration_configuration_visibility where provider='mercado-pago' and visible)
  and coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,p_actor,p_session),false)
 )
$f$;
revoke all on function pitacco_private.mp_production_enrollment_allowed(uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_production_oauth_envelope(p_store uuid,p_actor uuid,p_session uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if not pitacco_private.mp_production_enrollment_allowed(p_store,p_actor,p_session::text) then raise exception 'Sem permissão' using errcode='42501';end if;
 return (select jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext)
 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revoked_at is null order by v.revision desc limit 1);
end $f$;

create or replace function public.pitacco_mp_production_oauth_start(p_store uuid,p_actor uuid,p_session uuid,p_platform_revision bigint,p_state_hash text,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare claim_id uuid;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_enrollment_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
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
 if not coalesce(pitacco_private.mp_production_enrollment_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where store_id=p_store and actor=p_actor and session_id=p_session and state_hash=p_state_hash and consumed_at is null and created_at>now()-interval '10 minutes' for update;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Autorização inválida' using errcode='42501';end if;
 if exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) then raise exception 'Loja já vinculada';end if;
 update pitacco_private.mp_production_oauth_claim set consumed_at=now(),iv=null,ciphertext=null where id=c.id;
 return jsonb_build_object('claim',c.id,'platform_revision',c.platform_revision,'version',1,'key_id',c.key_id,'iv',c.iv,'ciphertext',c.ciphertext);
end $f$;

create or replace function public.pitacco_mp_production_oauth_authorize(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(auth.jwt()->>'aal' in ('aal1','aal2'),false) or not coalesce(pitacco_private.mp_production_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('actor',auth.uid(),'session_id',auth.jwt()->>'session_id','store_id',p_store);
end $f$;

create or replace function public.pitacco_mp_production_oauth_stage(p_claim uuid,p_store uuid,p_actor uuid,p_session uuid,p_merchant_user_id text,p_account_hint text,p_expires_at timestamptz,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype; pilot pitacco_private.mp_production_pilot%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_enrollment_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p_claim and store_id=p_store and actor=p_actor and session_id=p_session and consumed_at>now()-interval '60 seconds' and committed_at is null for update;
 if not found or exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>c.created_at) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select * into pilot from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled for update;
 if found and (pilot.expected_merchant_user_id is not null and pilot.expected_merchant_user_id is distinct from p_merchant_user_id) then raise exception 'Conta divergente' using errcode='42501';end if;
 if p_merchant_user_id is null or p_merchant_user_id !~ '^[1-9][0-9]{0,29}$' or p_expires_at is null or p_expires_at<=now() or p_expires_at>now()+interval '366 days' or exists(select 1 from pitacco_private.mp_production_oauth_pending where claim_id=p_claim) or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Vínculo inválido';end if;
 delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;
 insert into pitacco_private.mp_production_oauth_pending(store_id,claim_id,actor,session_id,platform_revision,merchant_user_id,account_hint,expires_at,confirm_until,key_id,iv,ciphertext)
 values(p_store,p_claim,p_actor,p_session,c.platform_revision,p_merchant_user_id,coalesce(p_account_hint,''),p_expires_at,least(p_expires_at,now()+interval '10 minutes'),p_key_id,p_iv,p_ciphertext);
 return jsonb_build_object('pending_confirmation',true,'claim_id',p_claim,'merchant_user_id',p_merchant_user_id,'account_hint',coalesce(p_account_hint,''));
end $f$;

create or replace function public.pitacco_mp_production_oauth_confirm(p_store uuid,p_claim uuid,p_merchant_user_id text,p_accept boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare p pitacco_private.mp_production_oauth_pending%rowtype; c pitacco_private.mp_production_oauth_claim%rowtype; pilot pitacco_private.mp_production_pilot%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into p from pitacco_private.mp_production_oauth_pending where store_id=p_store and claim_id=p_claim and actor=auth.uid() and session_id::text=auth.jwt()->>'session_id' and confirm_until>now() for update;
 if not found or p_accept is null or p.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Confirmação inválida' using errcode='42501';end if;
 if not p_accept then delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;return jsonb_build_object('cancelled',true);end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p.claim_id and committed_at is null for update;
 if not found or exists(select 1 from pitacco_private.mp_production_oauth_claim n where n.store_id=p_store and n.created_at>c.created_at) then raise exception 'Autorização substituída';end if;
 select * into pilot from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled for update;
 if found and (pilot.expected_merchant_user_id is not null and pilot.expected_merchant_user_id is distinct from p.merchant_user_id) then raise exception 'Conta divergente' using errcode='42501';end if;
 if p.expires_at<=now() or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=p.platform_revision and revoked_at is null) then raise exception 'Vínculo inválido';end if;
 update pitacco_private.mp_production_pilot set expected_merchant_user_id=p.merchant_user_id where singleton and store_id=p_store;
 insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values(p_store,p.merchant_user_id,p.platform_revision,1,p.expires_at);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production',p_store,1,p.key_id,p.iv,p.ciphertext);
 update pitacco_private.mp_production_oauth_claim set committed_at=now() where id=p.claim_id;
 delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;
 return jsonb_build_object('connected',true,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;

-- Existing signatures retain existing grants. No payment permissions change.
commit;
