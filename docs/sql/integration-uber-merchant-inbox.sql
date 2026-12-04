-- Merchant-scoped Uber Direct status callbacks; sandbox only.
-- No order mutation or activation of billable delivery capabilities.
begin;
alter table pitacco_private.integration_uber_merchant_setup
 add column if not exists receiver_enabled boolean not null default false,
 add column if not exists webhook_verified_at timestamptz;
create table if not exists pitacco_private.integration_uber_merchant_inbox(
 id uuid primary key default gen_random_uuid(),
 receiver_id uuid not null references pitacco_private.integration_uber_merchant_setup(receiver_id) on delete restrict,
 credential_revision bigint not null check(credential_revision>0),
 event_id text not null check(event_id ~ '^evt_[A-Za-z0-9_-]{1,156}$'),
 delivery_id text not null check(delivery_id ~ '^del_[A-Za-z0-9_-]{1,156}$'),
 batch_id text check(batch_id ~ '^bat_[A-Za-z0-9_-]{1,156}$'),
 provider_status text not null check(provider_status in ('pending','pickup','pickup_complete','dropoff','delivered','canceled','returned')),
 occurred_at timestamptz not null,
 received_at timestamptz not null default now(),
 state text not null default 'pending_reconciliation' check(state in ('pending_reconciliation','reconciled','attention')),
 unique(receiver_id,credential_revision,event_id)
);
alter table pitacco_private.integration_uber_merchant_inbox enable row level security;
revoke all on pitacco_private.integration_uber_merchant_inbox from public,anon,authenticated,service_role;
create or replace function public.pitacco_uber_merchant_receiver_context(p_receiver uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_uber_merchant_setup%rowtype;v pitacco_private.integration_credential_vault%rowtype;
begin
 if p_environment is distinct from 'sandbox' then return null;end if;
 select * into s from pitacco_private.integration_uber_merchant_setup where receiver_id=p_receiver and environment='sandbox' and receiver_enabled for share;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.store_id=s.store_id and a.provider='uber-direct' and a.environment=s.environment and a.revision=s.credential_revision and a.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=a.store_id and n.provider=a.provider and n.environment=a.environment and n.revision>a.revision) for share;
 if not found then return null;end if;
 return jsonb_build_object('receiver_id',s.receiver_id,'store_id',s.store_id,'environment',s.environment,'customer_id',s.customer_id,'revision',v.revision,'client_fingerprint',s.client_fingerprint,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
create or replace function public.pitacco_uber_merchant_webhook_status(p_store uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_uber_merchant_setup%rowtype;current_credential boolean;
begin
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido' using errcode='22023';end if;
 if not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into s from pitacco_private.integration_uber_merchant_setup where store_id=p_store and environment=p_environment;
 if not found then return jsonb_build_object('configured',false,'can_enable',false,'receiver_enabled',false,'events_verified',false);end if;
 current_credential:=exists(select 1 from pitacco_private.integration_credential_vault v where v.store_id=s.store_id and v.provider='uber-direct' and v.environment=s.environment and v.revision=s.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=v.store_id and n.provider=v.provider and n.environment=v.environment and n.revision>v.revision));
 return jsonb_build_object('configured',current_credential,'revision',s.credential_revision,'can_enable',current_credential and s.environment='sandbox' and (exists(select 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled) or coalesce(auth.jwt()->>'aal'='aal2' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false)),'receiver_enabled',current_credential and s.receiver_enabled and s.environment='sandbox','events_verified',current_credential and s.receiver_enabled and s.environment='sandbox' and s.webhook_verified_at is not null,'callback_url',case when current_credential and s.receiver_enabled and s.environment='sandbox' then 'https://pitacco.com.br/api/integrations/webhooks/uber-direct/sandbox/'||s.receiver_id::text else null end,'dispatch_enabled',false);
end $f$;
create or replace function public.pitacco_uber_merchant_webhook_enable(p_store uuid,p_revision bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_uber_merchant_setup%rowtype;
begin
 if p_confirmed is distinct from true or not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_provider_release where provider='uber-direct' and connector_ready and production_approved and platform_enabled for share;
 if not found and not coalesce(auth.jwt()->>'aal'='aal2' and pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Integração indisponível' using errcode='55000';end if;
 select * into s from pitacco_private.integration_uber_merchant_setup where store_id=p_store and environment='sandbox' for update;
 if not found or s.credential_revision is distinct from p_revision then raise exception 'Conexão indisponível' using errcode='42501';end if;
 perform pitacco_private.integration_uber_token_scope(p_store,'sandbox',p_revision,s.client_fingerprint);
 update pitacco_private.integration_uber_merchant_setup set receiver_enabled=true where receiver_id=s.receiver_id;
 return public.pitacco_uber_merchant_webhook_status(p_store,'sandbox');
end $f$;
create or replace function public.pitacco_uber_merchant_inbox_record(p_receiver uuid,p_environment text,p_revision bigint,p_customer uuid,p_event text,p_delivery text,p_batch text,p_status text,p_occurred timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c jsonb; inserted boolean;
begin
 perform pg_advisory_xact_lock(hashtextextended('uber-merchant-inbox:'||p_receiver::text,0));
 c:=public.pitacco_uber_merchant_receiver_context(p_receiver,p_environment);
 if c is null or (c->>'revision')::bigint is distinct from p_revision or (c->>'customer_id')::uuid is distinct from p_customer then raise exception 'Receptor indisponível' using errcode='42501';end if;
 if p_occurred is null or p_occurred<clock_timestamp()-interval '25 hours' or p_occurred>clock_timestamp()+interval '2 minutes' then raise exception 'Evento inválido' using errcode='22023';end if;
 insert into pitacco_private.integration_uber_merchant_inbox(receiver_id,credential_revision,event_id,delivery_id,batch_id,provider_status,occurred_at)
 values(p_receiver,p_revision,p_event,p_delivery,p_batch,p_status,p_occurred)
 on conflict(receiver_id,credential_revision,event_id) do nothing;
 inserted:=found;
 -- Verification proves receipt of a signed sandbox event, not the operational
 -- readiness of the delivery adapter or ownership of a particular Pitacco order.
 update pitacco_private.integration_uber_merchant_setup set webhook_verified_at=coalesce(webhook_verified_at,clock_timestamp()) where receiver_id=p_receiver;
 return jsonb_build_object('recorded',true,'duplicate',not inserted);
end $f$;
revoke all on function public.pitacco_uber_merchant_receiver_context(uuid,text),public.pitacco_uber_merchant_webhook_status(uuid,text),public.pitacco_uber_merchant_webhook_enable(uuid,bigint,boolean),public.pitacco_uber_merchant_inbox_record(uuid,text,bigint,uuid,text,text,text,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_uber_merchant_webhook_status(uuid,text),public.pitacco_uber_merchant_webhook_enable(uuid,bigint,boolean) to authenticated;
grant execute on function public.pitacco_uber_merchant_receiver_context(uuid,text),public.pitacco_uber_merchant_inbox_record(uuid,text,bigint,uuid,text,text,text,text,timestamptz) to service_role;
commit;
