-- Sandbox-only registration. Manager consent is recorded before the API write.
-- An uncertain API outcome is never automatically retried or treated as registered.
begin;
alter table pitacco_private.integration_lalamove_merchant_setup
 add column if not exists registration_state text not null default 'not_registered' check(registration_state in ('not_registered','registering','registered','uncertain')),
 add column if not exists registration_claim uuid,
 add column if not exists registration_actor uuid,
 add column if not exists registration_session uuid,
 add column if not exists registration_started_at timestamptz,
 add column if not exists handshake_until timestamptz;
create or replace function public.pitacco_lalamove_webhook_registration_status(p_store uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;
begin
 if not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment=p_environment;
 if not found then return jsonb_build_object('configured',false,'registration_state','not_registered','events_verified',false,'can_register',false);end if;
 return jsonb_build_object('configured',true,'revision',s.credential_revision,'registration_state',case when s.registration_state='registering' and s.registration_started_at<clock_timestamp()-interval '2 minutes' then 'uncertain' else s.registration_state end,'events_verified',s.webhook_verified,'can_register',s.environment='sandbox' and s.registration_state='not_registered' and (exists(select 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled) or coalesce(auth.jwt()->>'aal'='aal2' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false)));
end $f$;
create or replace function public.pitacco_lalamove_webhook_registration_claim(p_store uuid,p_revision bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype; sid text:=auth.jwt()->>'session_id'; c uuid;
begin
 if p_confirmed is distinct from true or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled for share;
 if not found and not coalesce(auth.jwt()->>'aal'='aal2' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Integração indisponível' using errcode='55000';end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='sandbox' for update;
 if not found or s.credential_revision is distinct from p_revision or s.registration_state<>'not_registered' then raise exception 'Registro indisponível; consulte a situação' using errcode='55000';end if;
 if s.registration_started_at>clock_timestamp()-interval '30 seconds' then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 c:=gen_random_uuid();
 update pitacco_private.integration_lalamove_merchant_setup set registration_claim=c,registration_actor=auth.uid(),registration_session=sid::uuid,registration_started_at=clock_timestamp() where receiver_id=s.receiver_id;
 return jsonb_build_object('claim',c,'receiver_id',s.receiver_id,'revision',s.credential_revision);
end $f$;
create or replace function public.pitacco_lalamove_webhook_registration_begin(p_store uuid,p_claim uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;v pitacco_private.integration_credential_vault%rowtype; t timestamptz:=clock_timestamp();
begin
 -- Recheck the original actor and session after locking the registration claim.
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='sandbox' and registration_claim=p_claim for update;
 if not found or s.registration_state<>'not_registered' or s.registration_started_at<t-interval '60 seconds' or not pitacco_private.integration_lalamove_manager_allowed(p_store,s.registration_actor,s.registration_session::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='lalamove' and connector_ready and production_approved and platform_enabled for share;
 if not found and not pitacco_private.integration_sandbox_enrollment_allowed(p_store,s.registration_actor,s.registration_session::text) then raise exception 'Integração indisponível' using errcode='55000';end if;
 select * into v from pitacco_private.integration_credential_vault a where a.provider='lalamove' and a.store_id=p_store and a.environment='sandbox' and a.revision=s.credential_revision and a.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.provider=a.provider and n.store_id=a.store_id and n.environment=a.environment and n.revision>a.revision) for share;
 if not found then raise exception 'Credenciais indisponíveis' using errcode='42501';end if;
 update pitacco_private.integration_lalamove_merchant_setup set registration_state='registering',registration_started_at=t,receiver_enabled=true,handshake_until=t+interval '90 seconds' where receiver_id=s.receiver_id;
 return jsonb_build_object('claim',p_claim,'receiver_id',s.receiver_id,'store_id',p_store,'environment','sandbox','revision',v.revision,'account_fingerprint',s.account_fingerprint,'handshake_until',floor(extract(epoch from t+interval '90 seconds')*1000)::bigint,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
create or replace function public.pitacco_lalamove_webhook_registration_finish(p_store uuid,p_claim uuid,p_registered boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;
begin
 if p_registered is null then raise exception 'Resultado inválido' using errcode='22023';end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='sandbox' and registration_claim=p_claim and registration_state='registering' for update;
 if not found then raise exception 'Registro não confirmado' using errcode='55000';end if;
 -- Keep receiving authenticated callbacks even on uncertain outcome: the
 -- provider might have changed its configuration before a response was lost.
 update pitacco_private.integration_lalamove_merchant_setup set registration_state=case when p_registered then 'registered' else 'uncertain' end,handshake_until=null,registration_claim=null where receiver_id=s.receiver_id;
 return jsonb_build_object('registration_state',case when p_registered then 'registered' else 'uncertain' end,'events_verified',s.webhook_verified,'dispatch_enabled',false);
end $f$;
revoke all on function public.pitacco_lalamove_webhook_registration_status(uuid,text),public.pitacco_lalamove_webhook_registration_claim(uuid,bigint,boolean),public.pitacco_lalamove_webhook_registration_begin(uuid,uuid),public.pitacco_lalamove_webhook_registration_finish(uuid,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_webhook_registration_status(uuid,text),public.pitacco_lalamove_webhook_registration_claim(uuid,bigint,boolean) to authenticated;
grant execute on function public.pitacco_lalamove_webhook_registration_begin(uuid,uuid),public.pitacco_lalamove_webhook_registration_finish(uuid,uuid,boolean) to service_role;
-- Keep all existing receiver checks, and expose handshake only to the trusted receiver.
create or replace function public.pitacco_lalamove_merchant_receiver_context(p_receiver uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;v pitacco_private.integration_credential_vault%rowtype;
begin
 select * into s from pitacco_private.integration_lalamove_merchant_setup where receiver_id=p_receiver and environment=p_environment and receiver_enabled for share;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.store_id=s.store_id and a.provider='lalamove' and a.environment=s.environment and a.revision=s.credential_revision and a.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=a.store_id and n.provider=a.provider and n.environment=a.environment and n.revision>a.revision) for share;
 if not found then return null;end if;
 return jsonb_build_object('receiver_id',s.receiver_id,'store_id',s.store_id,'environment',s.environment,'revision',v.revision,'account_fingerprint',s.account_fingerprint,'handshake_until',case when s.registration_state='registering' then floor(extract(epoch from s.handshake_until)*1000)::bigint else null end,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_lalamove_merchant_receiver_context(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_merchant_receiver_context(uuid,text) to service_role;
commit;
