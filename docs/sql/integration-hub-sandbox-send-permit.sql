-- Sandbox send authorization. No automatic enrollment of actual customer orders.
-- An administrator must explicitly approve a synthetic quote and synthetic contact
-- fingerprint in an isolated test database. There is deliberately no public writer.
begin;
create table if not exists pitacco_private.integration_hub_sandbox_fixture(
 quote_id uuid primary key references pitacco_private.integration_hub_quote(id) on delete restrict,
 contact_fingerprint text not null check(contact_fingerprint ~ '^[0-9a-f]{64}$'),
 approved_until timestamptz not null
);
alter table pitacco_private.integration_hub_sandbox_fixture enable row level security;
revoke all on pitacco_private.integration_hub_sandbox_fixture from public,anon,authenticated,service_role;
alter table pitacco_private.integration_hub_dispatch add column if not exists actor_session uuid,
 add column if not exists send_permit uuid;
-- A preapproved synthetic quote may be exercised before commercial release.
-- The private fixture is still database-admin enrolled, not browser writable.
-- This gate NEVER creates or validates a production quote or changes release flags.
create or replace function pitacco_private.integration_hub_sandbox_dispatch_scope(p_quote uuid)
returns void language plpgsql set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;
begin
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and environment='sandbox' and provider in ('lalamove','uber-direct') for share;
 if not found or q.expires_at<=clock_timestamp() or q.vehicle not in ('moto','bike') then raise exception 'Cotação de teste indisponível' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_hub_sandbox_fixture x where x.quote_id=q.id and x.approved_until>clock_timestamp() for share;
 if not found then raise exception 'Cenário sintético não autorizado' using errcode='42501';end if;
 if pitacco_private.integration_hub_order_fingerprint(q.store_id,q.order_id) is distinct from q.order_fingerprint then raise exception 'Pedido alterado' using errcode='40001';end if;
 -- Preserve revision invalidation, but never require commercial publication
 -- for a separately authorized sandbox scenario.
 perform 1 from pitacco_private.integration_provider_release r where r.provider=q.provider and r.revision=q.release_revision for share;
 if not found then raise exception 'Revisão do conector alterada' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_store_connection c where c.store_id=q.store_id and c.provider=q.provider and c.revision=q.connection_revision and c.store_eligible and c.connected and c.credentials_verified and 'delivery.dispatch'=any(c.capabilities) for share;
 if not found then raise exception 'Conexão de teste indisponível' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.environment='sandbox' and v.store_id=q.store_id and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.provider=v.provider and n.environment=v.environment and n.store_id=v.store_id and n.revision>v.revision) for share;
 if not found then raise exception 'Credencial de teste indisponível' using errcode='42501';end if;
 if q.provider='lalamove' then
  perform 1 from pitacco_private.integration_lalamove_merchant_setup m where m.store_id=q.store_id and m.environment='sandbox' and m.credential_revision=q.credential_revision and m.account_fingerprint=q.account_reference and m.receiver_enabled and m.webhook_verified for share;
 else
  perform 1 from pitacco_private.integration_uber_merchant_setup m where m.store_id=q.store_id and m.environment='sandbox' and m.credential_revision=q.credential_revision and m.customer_id::text=q.account_reference and m.receiver_enabled and m.webhook_verified_at is not null for share;
 end if;
 if not found then raise exception 'Conta de teste indisponível' using errcode='42501';end if;
end $f$;
revoke all on function pitacco_private.integration_hub_sandbox_dispatch_scope(uuid) from public,anon,authenticated,service_role;
-- Reuse the existing reservation transaction, exclusion lock and idempotency.
-- Only its sandbox branch changes; the production scope remains verbatim.
do $patch$
declare f text;original text:=$old$perform pitacco_private.integration_hub_quote_scope(p_store,p_order,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');$old$;
begin
 select pg_get_functiondef('public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint)'::regprocedure) into f;
 if strpos(f,'pitacco_private.integration_hub_sandbox_dispatch_scope(q.id)')=0 then
  if strpos(f,original)=0 then raise exception 'Unexpected reservation definition';end if;
  execute replace(f,original,'if q.environment=''sandbox'' and q.provider in (''lalamove'',''uber-direct'') then perform pitacco_private.integration_hub_sandbox_dispatch_scope(q.id);else '||original||' end if;');
 end if;
end $patch$;
revoke all on function public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint) from public,anon,authenticated,service_role;
create or replace function public.pitacco_delivery_hub_sandbox_reserve(p_store uuid,p_order uuid,p_quote uuid,p_fee bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype; j jsonb; sid text:=auth.jwt()->>'session_id';
begin
 if not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and order_id=p_order and provider in ('lalamove','uber-direct') and environment='sandbox' for update;
 if not found then raise exception 'Cotação de teste indisponível' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and approved_until>clock_timestamp() for share;
 if not found then raise exception 'Cenário sintético não autorizado' using errcode='42501';end if;
 if exists(select 1 from pitacco_private.integration_hub_dispatch where order_id=p_order and state<>'released') then raise exception 'Reserva existente' using errcode='23505';end if;
 j:=public.pitacco_delivery_hub_reserve(p_store,p_order,p_quote,p_fee);
 update pitacco_private.integration_hub_dispatch set actor_session=sid::uuid where id=(j->>'reservationId')::uuid;
 return j;
end $f$;
create or replace function public.pitacco_delivery_hub_sandbox_begin(p_reservation uuid,p_contact_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;permit uuid;fingerprint text;t timestamptz:=clock_timestamp(); oid uuid;
begin
 select order_id into oid from pitacco_private.integration_hub_dispatch where id=p_reservation;
 if not found then raise exception 'Reserva indisponível' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||oid::text,0));
 select * into d from pitacco_private.integration_hub_dispatch where id=p_reservation and environment='sandbox' and provider in ('lalamove','uber-direct') and state='reserved' and actor_session is not null for update;
 if not found or not pitacco_private.integration_lalamove_manager_allowed(d.store_id,d.actor_id,d.actor_session::text) then raise exception 'Autorização indisponível' using errcode='42501';end if;
 select * into q from pitacco_private.integration_hub_quote where id=d.quote_id and store_id=d.store_id and order_id=d.order_id and provider=d.provider and environment=d.environment for share;
 if not found or q.fee_cents<>d.fee_cents or q.expires_at<=t+interval '2 seconds' or (q.provider='lalamove' and (q.expires_at>q.quoted_at+interval '5 minutes' or q.continuation->>'serviceType' is null or jsonb_array_length(q.continuation->'stopIds') is distinct from 2)) or (q.provider='uber-direct' and (q.expires_at>q.quoted_at+interval '15 minutes' or q.provider_quote !~ '^dqt_[A-Za-z0-9_-]{1,156}$')) then raise exception 'Cotação indisponível' using errcode='22023';end if;
 perform 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and contact_fingerprint=p_contact_fingerprint and approved_until>t+interval '2 seconds' for share;
 if not found then raise exception 'Cenário sintético não autorizado' using errcode='42501';end if;
 perform pitacco_private.integration_hub_sandbox_dispatch_scope(q.id);
 if d.provider='lalamove' then
  perform 1 from pitacco_private.integration_lalamove_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and account_fingerprint=q.account_reference and receiver_enabled and webhook_verified for share;
 else
  select client_fingerprint into fingerprint from pitacco_private.integration_uber_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and customer_id::text=q.account_reference and receiver_enabled and webhook_verified_at is not null for share;
 end if;
 if not found then raise exception 'Conta de teste indisponível' using errcode='42501';end if;
 if exists(select 1 from pitacco_private.integration_hub_dispatch where order_id=d.order_id and id<>d.id and state<>'released') or exists(select 1 from public.deliveries where order_id=d.order_id and store_id=d.store_id and status<>'cancelada') then raise exception 'Entrega existente' using errcode='55000';end if;
 permit:=gen_random_uuid();
 update pitacco_private.integration_hub_dispatch set state='sending',send_permit=permit,updated_at=clock_timestamp() where id=d.id;
 return jsonb_build_object('state','sending','permitId',permit,'reservationId',d.id,'provider',d.provider,'environment','sandbox','storeId',d.store_id,'orderId',d.order_id,'accountReference',q.account_reference,'credentialRevision',q.credential_revision,'estimateId',q.provider_quote,'feeCents',q.fee_cents,'expiresAt',floor(extract(epoch from q.expires_at)*1000)::bigint,'serviceType',q.continuation->>'serviceType','stopIds',q.continuation->'stopIds','contactFingerprint',p_contact_fingerprint,'vehicle',q.vehicle,'routeMeters',q.route_meters,'clientFingerprint',fingerprint,'externalOrderId',q.external_reference,'createdAt',floor(extract(epoch from q.quoted_at)*1000)::bigint);
end $f$;
create or replace function public.pitacco_delivery_hub_sandbox_finish(p_reservation uuid,p_permit uuid,p_reference text,p_state text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;oid uuid;
begin
 if p_state is null or p_state not in ('submitted','uncertain') or (p_state='submitted' and p_reference is null) or (p_reference is not null and p_reference !~ '^([0-9]{1,30}|del_[A-Za-z0-9_-]{1,156})$') then raise exception 'Resultado inválido' using errcode='22023';end if;
 select order_id into oid from pitacco_private.integration_hub_dispatch where id=p_reservation;
 if not found then raise exception 'Reserva indisponível' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||oid::text,0));
 select * into d from pitacco_private.integration_hub_dispatch where id=p_reservation and environment='sandbox' and provider in ('lalamove','uber-direct') and send_permit=p_permit for update;
 if not found then raise exception 'Envio indisponível' using errcode='42501';end if;
 if p_reference is not null and ((d.provider='lalamove' and p_reference !~ '^[0-9]{1,30}$') or (d.provider='uber-direct' and p_reference !~ '^del_[A-Za-z0-9_-]{1,156}$')) then raise exception 'Referência divergente' using errcode='22023';end if;
 if d.state=p_state and d.provider_reference is not distinct from p_reference then return jsonb_build_object('state',d.state);end if;
 if d.state<>'sending' then raise exception 'Envio já finalizado' using errcode='55000';end if;
 update pitacco_private.integration_hub_dispatch set state=p_state,provider_reference=p_reference,updated_at=clock_timestamp() where id=d.id;
 return jsonb_build_object('state',p_state);
end $f$;
-- Read the current reservation and credentials before any provider I/O.
-- The worker must still obtain the one-use permit immediately before sending.
create or replace function public.pitacco_delivery_hub_sandbox_dispatch_context(p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;a jsonb;r uuid;t timestamptz:=clock_timestamp();
begin
 select * into d from pitacco_private.integration_hub_dispatch where id=p_reservation and environment='sandbox' and provider in ('lalamove','uber-direct') and state='reserved' and actor_session is not null;
 if not found or not pitacco_private.integration_lalamove_manager_allowed(d.store_id,d.actor_id,d.actor_session::text) then return null;end if;
 select * into q from pitacco_private.integration_hub_quote where id=d.quote_id and store_id=d.store_id and order_id=d.order_id and environment='sandbox' and provider=d.provider;
 if not found or q.expires_at<=t+interval '2 seconds' or q.fee_cents<>d.fee_cents then return null;end if;
 if not exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and approved_until>t+interval '2 seconds') then return null;end if;
 perform pitacco_private.integration_hub_sandbox_dispatch_scope(q.id);
 if d.provider='lalamove' then
  select receiver_id into r from pitacco_private.integration_lalamove_merchant_setup where store_id=d.store_id and environment='sandbox' and account_fingerprint=q.account_reference and credential_revision=q.credential_revision and receiver_enabled and webhook_verified;
  if not found then return null;end if;
  a:=public.pitacco_lalamove_merchant_receiver_context(r,'sandbox');
 else
  select receiver_id into r from pitacco_private.integration_uber_merchant_setup where store_id=d.store_id and environment='sandbox' and customer_id::text=q.account_reference and credential_revision=q.credential_revision and receiver_enabled and webhook_verified_at is not null;
  if not found then return null;end if;
  a:=public.pitacco_uber_merchant_receiver_context(r,'sandbox');
 end if;
 if a is null or a->>'store_id' is distinct from d.store_id::text or (a->>'revision')::bigint is distinct from q.credential_revision then return null;end if;
 return jsonb_build_object('reservationId',d.id,'provider',d.provider,'environment','sandbox','storeId',d.store_id,'orderId',d.order_id,'estimateId',q.provider_quote,'externalOrderId',q.external_reference,'accountReference',q.account_reference,'credentialRevision',q.credential_revision,'feeCents',q.fee_cents,'createdAt',floor(extract(epoch from q.quoted_at)*1000)::bigint,'expiresAt',floor(extract(epoch from q.expires_at)*1000)::bigint,'serviceType',q.continuation->>'serviceType','stopIds',q.continuation->'stopIds','vehicle',q.vehicle,'routeMeters',q.route_meters,'account',a);
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_dispatch_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_dispatch_context(uuid) to service_role;
revoke all on function public.pitacco_delivery_hub_sandbox_reserve(uuid,uuid,uuid,bigint),public.pitacco_delivery_hub_sandbox_begin(uuid,text),public.pitacco_delivery_hub_sandbox_finish(uuid,uuid,text,text) from public,anon,authenticated,service_role;
-- Keep reservation unavailable to production browser clients until test deployment.
grant execute on function public.pitacco_delivery_hub_sandbox_begin(uuid,text),public.pitacco_delivery_hub_sandbox_finish(uuid,uuid,text,text) to service_role;
-- Control Center may reserve only an already enrolled synthetic quote.
-- This is not a send permit, fixture enrollment or an authorization of production.
create or replace function public.pitacco_owner_delivery_sandbox_reserve(p_store uuid,p_provider text,p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;j jsonb;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_provider is null or p_provider not in ('uber-direct','lalamove') or p_fee is null or p_fee<0 then raise exception 'Confirme o cenário de teste e o valor' using errcode='22023';end if;
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and provider=p_provider and environment='sandbox';
 if not found then raise exception 'Cotação de teste indisponível' using errcode='42501';end if;
 -- The original transaction re-locks the quote, validates fee, fixture,
 -- all revisions, the order fingerprint, manager session and exclusion.
 j:=public.pitacco_delivery_hub_sandbox_reserve(p_store,q.order_id,p_quote,p_fee);
 return jsonb_build_object('scenario_id',q.id,'provider',q.provider,'store_id',q.store_id,'environment','sandbox','reservation_id',j->>'reservationId','state',j->>'state','fee_cents',j->'feeCents','provider_called',false);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_reserve(uuid,text,uuid,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_reserve(uuid,text,uuid,bigint,boolean) to authenticated;
-- The portal can start only its own already approved sandbox reservation.
-- The Edge Function checks this again immediately before the existing send permit.
create or replace function public.pitacco_owner_delivery_sandbox_send_authorize(p_store uuid,p_provider text,p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_provider is null or p_provider not in ('lalamove','uber-direct') or p_fee is null or p_fee<0 then raise exception 'Confirme a solicitação de teste' using errcode='22023';end if;
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and provider=p_provider and environment='sandbox' and fee_cents=p_fee and expires_at>clock_timestamp()+interval '2 seconds';
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 select * into d from pitacco_private.integration_hub_dispatch where quote_id=q.id and store_id=q.store_id and order_id=q.order_id and provider=q.provider and environment='sandbox' and state='reserved' and send_permit is null and fee_cents=p_fee and actor_id=auth.uid() and actor_session::text=auth.jwt()->>'session_id';
 if not found then raise exception 'Reserva indisponível; consulte a situação' using errcode='42501';end if;
 perform pitacco_private.integration_hub_sandbox_dispatch_scope(q.id);
 return jsonb_build_object('authorized',true,'store_id',p_store,'provider',p_provider,'scenario_id',q.id,'environment','sandbox','reservation_id',d.id,'fee_cents',d.fee_cents);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_send_authorize(uuid,text,uuid,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_send_authorize(uuid,text,uuid,bigint,boolean) to authenticated;
-- Reuse the existing cancellation intent and one-use permit. No new ledger.
create or replace function public.pitacco_owner_delivery_sandbox_cancel_authorize(p_store uuid,p_provider text,p_quote uuid,p_fee_ack boolean,p_store_has_package boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;i pitacco_private.integration_hub_cancel_intent%rowtype;j jsonb;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_fee_ack is distinct from true or p_store_has_package is distinct from true or p_provider is null or p_provider not in ('uber-direct','lalamove') then raise exception 'Confirme custódia e eventual taxa' using errcode='22023';end if;
 select * into d from pitacco_private.integration_hub_dispatch where quote_id=p_quote and store_id=p_store and provider=p_provider and environment='sandbox' and state='submitted' and send_permit is not null and provider_reference is not null;
 if not found then raise exception 'Entrega de teste indisponível' using errcode='42501';end if;
 j:=pitacco_private.integration_hub_sandbox_cancel_request(p_store,d.order_id,d.id,true,true);
 select * into i from pitacco_private.integration_hub_cancel_intent where id=(j->>'intentId')::uuid and dispatch_id=d.id and state='awaiting_review' and permit_id is null and actor_id=auth.uid() and cancel_actor_session::text=auth.jwt()->>'session_id' and store_custody_confirmed_at between clock_timestamp()-interval '2 minutes' and clock_timestamp() and fee_acknowledged;
 if not found then raise exception 'Cancelamento já iniciado ou autorização expirada' using errcode='55000';end if;
 return jsonb_build_object('authorized',true,'intent_id',i.id,'scenario_id',p_quote,'provider',p_provider,'store_id',p_store,'environment','sandbox');
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_cancel_authorize(uuid,text,uuid,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_cancel_authorize(uuid,text,uuid,boolean,boolean) to authenticated;
-- Read-only synthetic quotation authorization; no order, fixture, reserve or release mutation.
create or replace function public.pitacco_owner_partner_sandbox_quote_authorize(p_store uuid,p_provider text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;r uuid;v bigint;account text;m jsonb;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider='lalamove' then
  select receiver_id,credential_revision,account_fingerprint into r,v,account from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='sandbox' and receiver_enabled and webhook_verified;
  if not found then return jsonb_build_object('authorized',false);end if;
  a:=public.pitacco_lalamove_merchant_receiver_context(r,'sandbox');
  select coalesce(jsonb_agg(jsonb_build_object('cityCode',city_code,'serviceType',service_type,'vehicle',vehicle,'environment','sandbox','credentialRevision',credential_revision,'accountFingerprint',account_fingerprint,'serviceVerified',true) order by city_code,service_type),'[]'::jsonb) into m from pitacco_private.integration_lalamove_quote_service where store_id=p_store and environment='sandbox' and credential_revision=v and account_fingerprint=account and enabled;
 elsif p_provider='uber-direct' then
  select receiver_id,credential_revision,customer_id::text into r,v,account from pitacco_private.integration_uber_merchant_setup where store_id=p_store and environment='sandbox' and receiver_enabled and webhook_verified_at is not null;
  if not found then return jsonb_build_object('authorized',false);end if;
  a:=public.pitacco_uber_merchant_receiver_context(r,'sandbox');
 else raise exception 'Parceiro inválido' using errcode='22023';
 end if;
 if a is null or a->>'store_id' is distinct from p_store::text or a->>'receiver_id' is distinct from r::text or a->>'environment' is distinct from 'sandbox' or a->>'revision' is distinct from v::text then return jsonb_build_object('authorized',false);end if;
 return jsonb_build_object('authorized',true,'storeId',p_store,'provider',p_provider,'environment','sandbox','receiverId',r,'credentialRevision',v,'accountReference',account,'serviceMappings',coalesce(m,'[]'::jsonb));
end $f$;
revoke all on function public.pitacco_owner_partner_sandbox_quote_authorize(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_partner_sandbox_quote_authorize(uuid,text) to authenticated;
-- Trusted server-only enrollment of an explicitly preprovisioned synthetic
-- order. No creation of sales, store connections or commercial permissions.
-- The existing test-only store classification is intentionally restrictive:
-- ordinary stores, even if a browser sets a receipt flag, are not eligible.
create or replace function public.pitacco_lalamove_sandbox_quote_record(p_store uuid,p_order uuid,p_actor uuid,p_session uuid,p_order_fingerprint text,p_city text,p_quote jsonb,p_contact_fingerprint text,p_approved_until timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;s pitacco_private.integration_lalamove_merchant_setup%rowtype;c pitacco_private.integration_store_connection%rowtype;r bigint;t timestamptz:=clock_timestamp();created timestamptz;expires timestamptz;distance numeric;fee numeric;vehicle text;service text;
begin
 if not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_order is null or p_order_fingerprint is null or p_order_fingerprint !~ '^[0-9a-f]{64} No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 if p_provider='99entrega' then
  -- Legacy quotes without a creation timestamp remain historical evidence.
  -- Newly recorded quotes carry their actual credential revision and timestamp.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select q.expires_at stamp,jsonb_build_object('scenario_id',q.id,'provider','99entrega','environment','sandbox','expires_at',q.expires_at,
    'credential_revision',case when q.quoted_at is not null then q.credential_revision end,'current_credential',case when q.quoted_at is not null and q.credential_revision is not null then pitacco_private.integration_99entrega_quote_credential(q.id) is not null end,
    'fee_cents',q.fee_cents,'reservation_state',coalesce(r.state,'not_reserved'),
    'cancel_available',coalesce(q.quoted_at is not null and q.external_reference='pitacco-test-'||q.test_order_id::text and r.actor_id is not null and r.state='submitted' and d.environment_verified and d.status in ('finding','waiting') and c.id is null,false),
    'cancel_state',c.state,'reconcile_available',coalesce(q.quoted_at is not null and r.actor_id is not null and r.state='submitted' and c.permit_id is not null and c.state in ('sending','uncertain','cancellation_requested') and c.cancellation_observed_at is null,false),
    'dispatch_recorded',coalesce(r.state='submitted' and d.environment_verified,false),
    'tracking_recorded',coalesce(r.state='submitted' and d.environment_verified and (d.revision>1 or (c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference)),false),
    'cancellation_observed',coalesce(r.state='submitted' and d.environment_verified and c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference,false),
    'cancellation_recorded',false)||case when q.quoted_at is not null then jsonb_build_object('quoted_at',q.quoted_at) else '{}'::jsonb end j
   from pitacco_private.integration_dispatch_test_quote q
   join pitacco_private.integration_webhook_account a on a.id=q.account_id and a.provider='99entrega' and a.environment='sandbox' and a.verified_at is not null
   left join pitacco_private.integration_dispatch_test_reservation r on r.quote_id=q.id and r.account_id=q.account_id and r.test_order_id=q.test_order_id and r.external_reference=q.external_reference
   left join pitacco_private.integration_99entrega_test_delivery d on d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified
   left join pitacco_private.integration_99entrega_test_cancel c on c.reservation_id=r.id
   where q.provider='99entrega'
   order by q.expires_at desc,q.id limit 10
  )z),'[]'::jsonb);
 elsif p_provider='ifood-shipping' then
  -- Read the original test merchant's external quote, booking and event
  -- ledgers; do not include marketplace or production orders.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select x.updated_at stamp,jsonb_build_object('scenario_id',x.quote_id,'provider','ifood-shipping','environment','sandbox','expires_at',x.expires_at,
    'credential_revision',null,'current_credential',null,
    'dispatch_recorded',b.submitted,
    'tracking_recorded',b.submitted and (e.tracked or e.cancelled),
    'cancellation_observed',b.submitted and e.cancelled,
    'cancellation_recorded',false) j
   from pitacco_private.ifood_shipping_external_tests x
   join pitacco_private.ifood_merchants m on m.merchant_id=x.merchant_id and m.store_id=x.store_id and m.test_only and m.credential is null
   cross join lateral(select coalesce(x.state='submitted' and x.attempt is not null and x.provider_http=202 and x.external_id is not null,false) submitted)b
   cross join lateral(select
    exists(select 1 from pitacco_private.ifood_shipping_test_events ev where ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at<=now() and ev.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER','DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED')) tracked,
    exists(select 1 from pitacco_private.ifood_shipping_external_actions c join pitacco_private.ifood_shipping_test_events ev on ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at>=c.claimed_at and ev.event_at<=now() and ev.code in ('CANCELLED','DELIVERY_CANCELLED') where c.external_id=x.external_id and c.kind='cancel' and c.request_id=x.external_id) cancelled)e
   order by x.updated_at desc,x.quote_id limit 10
  )z),'[]'::jsonb);
 end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'expires_at',q.expires_at,'approval_expires_at',x.approved_until,
   'store_id',q.store_id,'fee_cents',q.fee_cents,
   'reservation_state',coalesce(d.state,'not_reserved'),
   'cancel_available',coalesce(d.state='submitted' and d.send_permit is not null and d.provider_reference is not null and x.approved_until>now() and i.id is null and s.lease_id is null and s.verified_at>=now()-interval '30 seconds' and s.verified_at<=now() and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and s.snapshot->>'state' in ('searching','courier_on_way'),false),
   'cancel_state',i.state,
   'scenario_window_open',q.expires_at>now() and x.approved_until>now(),
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_observed',coalesce(d.send_permit is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_recorded',coalesce(d.send_permit is not null and i.permit_id is not null and i.sent_at is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and d.state='released' and r.intent_id is not null and f.intent_id is not null,false),
   'checked_at',s.verified_at) j
  from pitacco_private.integration_hub_quote q
  join pitacco_private.integration_hub_sandbox_fixture x on x.quote_id=q.id
  left join pitacco_private.integration_hub_dispatch d on d.quote_id=q.id and d.store_id=q.store_id and d.order_id=q.order_id and d.provider=q.provider and d.environment='sandbox'
  left join pitacco_private.integration_hub_sandbox_snapshot s on s.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_intent i on i.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_review r on r.intent_id=i.id
  left join pitacco_private.integration_hub_sandbox_cancel_finance f on f.intent_id=i.id and f.dispatch_id=d.id
  where q.environment='sandbox' and q.provider=p_provider
  order by q.quoted_at desc,q.id limit 10
 )z),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_evidence(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_evidence(text) to authenticated;
commit;
 or p_contact_fingerprint is null or p_contact_fingerprint !~ '^[0-9a-f]{64} No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 if p_provider='99entrega' then
  -- Legacy quotes without a creation timestamp remain historical evidence.
  -- Newly recorded quotes carry their actual credential revision and timestamp.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select q.expires_at stamp,jsonb_build_object('scenario_id',q.id,'provider','99entrega','environment','sandbox','expires_at',q.expires_at,
    'credential_revision',case when q.quoted_at is not null then q.credential_revision end,'current_credential',case when q.quoted_at is not null and q.credential_revision is not null then pitacco_private.integration_99entrega_quote_credential(q.id) is not null end,
    'fee_cents',q.fee_cents,'reservation_state',coalesce(r.state,'not_reserved'),
    'cancel_available',coalesce(q.quoted_at is not null and q.external_reference='pitacco-test-'||q.test_order_id::text and r.actor_id is not null and r.state='submitted' and d.environment_verified and d.status in ('finding','waiting') and c.id is null,false),
    'cancel_state',c.state,'reconcile_available',coalesce(q.quoted_at is not null and r.actor_id is not null and r.state='submitted' and c.permit_id is not null and c.state in ('sending','uncertain','cancellation_requested') and c.cancellation_observed_at is null,false),
    'dispatch_recorded',coalesce(r.state='submitted' and d.environment_verified,false),
    'tracking_recorded',coalesce(r.state='submitted' and d.environment_verified and (d.revision>1 or (c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference)),false),
    'cancellation_observed',coalesce(r.state='submitted' and d.environment_verified and c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference,false),
    'cancellation_recorded',false)||case when q.quoted_at is not null then jsonb_build_object('quoted_at',q.quoted_at) else '{}'::jsonb end j
   from pitacco_private.integration_dispatch_test_quote q
   join pitacco_private.integration_webhook_account a on a.id=q.account_id and a.provider='99entrega' and a.environment='sandbox' and a.verified_at is not null
   left join pitacco_private.integration_dispatch_test_reservation r on r.quote_id=q.id and r.account_id=q.account_id and r.test_order_id=q.test_order_id and r.external_reference=q.external_reference
   left join pitacco_private.integration_99entrega_test_delivery d on d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified
   left join pitacco_private.integration_99entrega_test_cancel c on c.reservation_id=r.id
   where q.provider='99entrega'
   order by q.expires_at desc,q.id limit 10
  )z),'[]'::jsonb);
 elsif p_provider='ifood-shipping' then
  -- Read the original test merchant's external quote, booking and event
  -- ledgers; do not include marketplace or production orders.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select x.updated_at stamp,jsonb_build_object('scenario_id',x.quote_id,'provider','ifood-shipping','environment','sandbox','expires_at',x.expires_at,
    'credential_revision',null,'current_credential',null,
    'dispatch_recorded',b.submitted,
    'tracking_recorded',b.submitted and (e.tracked or e.cancelled),
    'cancellation_observed',b.submitted and e.cancelled,
    'cancellation_recorded',false) j
   from pitacco_private.ifood_shipping_external_tests x
   join pitacco_private.ifood_merchants m on m.merchant_id=x.merchant_id and m.store_id=x.store_id and m.test_only and m.credential is null
   cross join lateral(select coalesce(x.state='submitted' and x.attempt is not null and x.provider_http=202 and x.external_id is not null,false) submitted)b
   cross join lateral(select
    exists(select 1 from pitacco_private.ifood_shipping_test_events ev where ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at<=now() and ev.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER','DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED')) tracked,
    exists(select 1 from pitacco_private.ifood_shipping_external_actions c join pitacco_private.ifood_shipping_test_events ev on ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at>=c.claimed_at and ev.event_at<=now() and ev.code in ('CANCELLED','DELIVERY_CANCELLED') where c.external_id=x.external_id and c.kind='cancel' and c.request_id=x.external_id) cancelled)e
   order by x.updated_at desc,x.quote_id limit 10
  )z),'[]'::jsonb);
 end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'expires_at',q.expires_at,'approval_expires_at',x.approved_until,
   'store_id',q.store_id,'fee_cents',q.fee_cents,
   'reservation_state',coalesce(d.state,'not_reserved'),
   'cancel_available',coalesce(d.state='submitted' and d.send_permit is not null and d.provider_reference is not null and x.approved_until>now() and i.id is null and s.lease_id is null and s.verified_at>=now()-interval '30 seconds' and s.verified_at<=now() and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and s.snapshot->>'state' in ('searching','courier_on_way'),false),
   'cancel_state',i.state,
   'scenario_window_open',q.expires_at>now() and x.approved_until>now(),
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_observed',coalesce(d.send_permit is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_recorded',coalesce(d.send_permit is not null and i.permit_id is not null and i.sent_at is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and d.state='released' and r.intent_id is not null and f.intent_id is not null,false),
   'checked_at',s.verified_at) j
  from pitacco_private.integration_hub_quote q
  join pitacco_private.integration_hub_sandbox_fixture x on x.quote_id=q.id
  left join pitacco_private.integration_hub_dispatch d on d.quote_id=q.id and d.store_id=q.store_id and d.order_id=q.order_id and d.provider=q.provider and d.environment='sandbox'
  left join pitacco_private.integration_hub_sandbox_snapshot s on s.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_intent i on i.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_review r on r.intent_id=i.id
  left join pitacco_private.integration_hub_sandbox_cancel_finance f on f.intent_id=i.id and f.dispatch_id=d.id
  where q.environment='sandbox' and q.provider=p_provider
  order by q.quoted_at desc,q.id limit 10
 )z),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_evidence(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_evidence(text) to authenticated;
commit;
 or p_approved_until is null or p_approved_until<=t+interval '2 seconds' or p_approved_until>t+interval '24 hours' then raise exception 'Autorização sintética inválida' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 if not exists(select 1 from pitacco_private.ifood_merchants where store_id=p_store and test_only)
 or exists(select 1 from pitacco_private.ifood_merchants where store_id=p_store and not test_only)
 or exists(select 1 from public.orders where store_id=p_store and (receipt->>'pitacco_sandbox_fixture') is distinct from 'true' and (receipt->>'ifood_test') is distinct from 'true')
 or not exists(select 1 from public.orders where id=p_order and store_id=p_store and receipt->>'pitacco_sandbox_fixture'='true' and preparation_status='ready' for share)
 or exists(select 1 from public.deliveries where store_id=p_store and order_id=p_order)
 or exists(select 1 from pitacco_private.integration_hub_dispatch where order_id=p_order and state<>'released') then raise exception 'Cenário não isolado' using errcode='42501';end if;
 if pitacco_private.integration_hub_order_fingerprint(p_store,p_order) is distinct from p_order_fingerprint then raise exception 'Cenário alterado' using errcode='40001';end if;
 select * into s from pitacco_private.integration_lalamove_merchant_setup where store_id=p_store and environment='sandbox' and receiver_enabled and webhook_verified for share;
 if not found then raise exception 'Conta de teste indisponível' using errcode='42501';end if;
 select revision into r from pitacco_private.integration_provider_release where provider='lalamove' for share;
 select * into c from pitacco_private.integration_store_connection where store_id=p_store and provider='lalamove' and store_eligible and connected and credentials_verified and not store_enabled and 'delivery.quote'=any(capabilities) and 'delivery.dispatch'=any(capabilities) for share;
 if not found or r is null then raise exception 'Conexão de teste indisponível' using errcode='42501';end if;
 if p_quote is null or jsonb_typeof(p_quote)<>'object' or p_quote->>'provider' is distinct from 'lalamove' or p_quote->>'environment' is distinct from 'sandbox' or p_quote->>'storeId' is distinct from p_store::text or p_quote->>'orderId' is distinct from p_order::text or p_quote->>'externalOrderId' is distinct from ('pitacco-test-'||p_order::text) or p_quote->>'accountFingerprint' is distinct from s.account_fingerprint or p_quote->>'credentialRevision' is distinct from s.credential_revision::text or p_quote->>'routeRevision' is distinct from '1' or p_quote->>'vehicleVerified' is distinct from 'true' or p_quote->>'currency' is distinct from 'BRL' or p_quote->>'estimateId' is null or p_quote->>'estimateId' !~ '^[A-Za-z0-9_-]{1,160} No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 if p_provider='99entrega' then
  -- Legacy quotes without a creation timestamp remain historical evidence.
  -- Newly recorded quotes carry their actual credential revision and timestamp.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select q.expires_at stamp,jsonb_build_object('scenario_id',q.id,'provider','99entrega','environment','sandbox','expires_at',q.expires_at,
    'credential_revision',case when q.quoted_at is not null then q.credential_revision end,'current_credential',case when q.quoted_at is not null and q.credential_revision is not null then pitacco_private.integration_99entrega_quote_credential(q.id) is not null end,
    'fee_cents',q.fee_cents,'reservation_state',coalesce(r.state,'not_reserved'),
    'cancel_available',coalesce(q.quoted_at is not null and q.external_reference='pitacco-test-'||q.test_order_id::text and r.actor_id is not null and r.state='submitted' and d.environment_verified and d.status in ('finding','waiting') and c.id is null,false),
    'cancel_state',c.state,'reconcile_available',coalesce(q.quoted_at is not null and r.actor_id is not null and r.state='submitted' and c.permit_id is not null and c.state in ('sending','uncertain','cancellation_requested') and c.cancellation_observed_at is null,false),
    'dispatch_recorded',coalesce(r.state='submitted' and d.environment_verified,false),
    'tracking_recorded',coalesce(r.state='submitted' and d.environment_verified and (d.revision>1 or (c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference)),false),
    'cancellation_observed',coalesce(r.state='submitted' and d.environment_verified and c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference,false),
    'cancellation_recorded',false)||case when q.quoted_at is not null then jsonb_build_object('quoted_at',q.quoted_at) else '{}'::jsonb end j
   from pitacco_private.integration_dispatch_test_quote q
   join pitacco_private.integration_webhook_account a on a.id=q.account_id and a.provider='99entrega' and a.environment='sandbox' and a.verified_at is not null
   left join pitacco_private.integration_dispatch_test_reservation r on r.quote_id=q.id and r.account_id=q.account_id and r.test_order_id=q.test_order_id and r.external_reference=q.external_reference
   left join pitacco_private.integration_99entrega_test_delivery d on d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified
   left join pitacco_private.integration_99entrega_test_cancel c on c.reservation_id=r.id
   where q.provider='99entrega'
   order by q.expires_at desc,q.id limit 10
  )z),'[]'::jsonb);
 elsif p_provider='ifood-shipping' then
  -- Read the original test merchant's external quote, booking and event
  -- ledgers; do not include marketplace or production orders.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select x.updated_at stamp,jsonb_build_object('scenario_id',x.quote_id,'provider','ifood-shipping','environment','sandbox','expires_at',x.expires_at,
    'credential_revision',null,'current_credential',null,
    'dispatch_recorded',b.submitted,
    'tracking_recorded',b.submitted and (e.tracked or e.cancelled),
    'cancellation_observed',b.submitted and e.cancelled,
    'cancellation_recorded',false) j
   from pitacco_private.ifood_shipping_external_tests x
   join pitacco_private.ifood_merchants m on m.merchant_id=x.merchant_id and m.store_id=x.store_id and m.test_only and m.credential is null
   cross join lateral(select coalesce(x.state='submitted' and x.attempt is not null and x.provider_http=202 and x.external_id is not null,false) submitted)b
   cross join lateral(select
    exists(select 1 from pitacco_private.ifood_shipping_test_events ev where ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at<=now() and ev.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER','DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED')) tracked,
    exists(select 1 from pitacco_private.ifood_shipping_external_actions c join pitacco_private.ifood_shipping_test_events ev on ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at>=c.claimed_at and ev.event_at<=now() and ev.code in ('CANCELLED','DELIVERY_CANCELLED') where c.external_id=x.external_id and c.kind='cancel' and c.request_id=x.external_id) cancelled)e
   order by x.updated_at desc,x.quote_id limit 10
  )z),'[]'::jsonb);
 end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'expires_at',q.expires_at,'approval_expires_at',x.approved_until,
   'store_id',q.store_id,'fee_cents',q.fee_cents,
   'reservation_state',coalesce(d.state,'not_reserved'),
   'cancel_available',coalesce(d.state='submitted' and d.send_permit is not null and d.provider_reference is not null and x.approved_until>now() and i.id is null and s.lease_id is null and s.verified_at>=now()-interval '30 seconds' and s.verified_at<=now() and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and s.snapshot->>'state' in ('searching','courier_on_way'),false),
   'cancel_state',i.state,
   'scenario_window_open',q.expires_at>now() and x.approved_until>now(),
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_observed',coalesce(d.send_permit is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_recorded',coalesce(d.send_permit is not null and i.permit_id is not null and i.sent_at is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and d.state='released' and r.intent_id is not null and f.intent_id is not null,false),
   'checked_at',s.verified_at) j
  from pitacco_private.integration_hub_quote q
  join pitacco_private.integration_hub_sandbox_fixture x on x.quote_id=q.id
  left join pitacco_private.integration_hub_dispatch d on d.quote_id=q.id and d.store_id=q.store_id and d.order_id=q.order_id and d.provider=q.provider and d.environment='sandbox'
  left join pitacco_private.integration_hub_sandbox_snapshot s on s.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_intent i on i.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_review r on r.intent_id=i.id
  left join pitacco_private.integration_hub_sandbox_cancel_finance f on f.intent_id=i.id and f.dispatch_id=d.id
  where q.environment='sandbox' and q.provider=p_provider
  order by q.quoted_at desc,q.id limit 10
 )z),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_evidence(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_evidence(text) to authenticated;
commit;
 then raise exception 'Cotação divergente' using errcode='22023';end if;
 vehicle:=p_quote->>'vehicle';service:=p_quote->>'serviceType';
 if vehicle is null or vehicle not in ('bike','moto') or service is null or not exists(select 1 from pitacco_private.integration_lalamove_quote_service m where m.store_id=p_store and m.environment='sandbox' and m.credential_revision=s.credential_revision and m.account_fingerprint=s.account_fingerprint and m.city_code=p_city and m.service_type=service and m.vehicle=vehicle and m.enabled) then raise exception 'Serviço não confirmado' using errcode='42501';end if;
 if jsonb_typeof(p_quote->'distanceMeters') is distinct from 'number' or jsonb_typeof(p_quote->'feeCents') is distinct from 'number' or jsonb_typeof(p_quote->'createdAt') is distinct from 'number' or jsonb_typeof(p_quote->'expiresAt') is distinct from 'number' or jsonb_typeof(p_quote->'stopIds') is distinct from 'array' then raise exception 'Cotação inválida' using errcode='22023';end if;
 distance:=(p_quote->>'distanceMeters')::numeric;fee:=(p_quote->>'feeCents')::numeric;
 if distance<>trunc(distance) or distance not between 1 and case when vehicle='bike' then 3000 else 7000 end or fee<>trunc(fee) or fee not between 0 and 9007199254740991 or jsonb_array_length(p_quote->'stopIds')<>2 or exists(select 1 from jsonb_array_elements(p_quote->'stopIds') a where jsonb_typeof(a)<>'string' or a#>>'{}' !~ '^[A-Za-z0-9_-]{1,160} No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 if p_provider='99entrega' then
  -- Legacy quotes without a creation timestamp remain historical evidence.
  -- Newly recorded quotes carry their actual credential revision and timestamp.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select q.expires_at stamp,jsonb_build_object('scenario_id',q.id,'provider','99entrega','environment','sandbox','expires_at',q.expires_at,
    'credential_revision',case when q.quoted_at is not null then q.credential_revision end,'current_credential',case when q.quoted_at is not null and q.credential_revision is not null then pitacco_private.integration_99entrega_quote_credential(q.id) is not null end,
    'fee_cents',q.fee_cents,'reservation_state',coalesce(r.state,'not_reserved'),
    'cancel_available',coalesce(q.quoted_at is not null and q.external_reference='pitacco-test-'||q.test_order_id::text and r.actor_id is not null and r.state='submitted' and d.environment_verified and d.status in ('finding','waiting') and c.id is null,false),
    'cancel_state',c.state,'reconcile_available',coalesce(q.quoted_at is not null and r.actor_id is not null and r.state='submitted' and c.permit_id is not null and c.state in ('sending','uncertain','cancellation_requested') and c.cancellation_observed_at is null,false),
    'dispatch_recorded',coalesce(r.state='submitted' and d.environment_verified,false),
    'tracking_recorded',coalesce(r.state='submitted' and d.environment_verified and (d.revision>1 or (c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference)),false),
    'cancellation_observed',coalesce(r.state='submitted' and d.environment_verified and c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference,false),
    'cancellation_recorded',false)||case when q.quoted_at is not null then jsonb_build_object('quoted_at',q.quoted_at) else '{}'::jsonb end j
   from pitacco_private.integration_dispatch_test_quote q
   join pitacco_private.integration_webhook_account a on a.id=q.account_id and a.provider='99entrega' and a.environment='sandbox' and a.verified_at is not null
   left join pitacco_private.integration_dispatch_test_reservation r on r.quote_id=q.id and r.account_id=q.account_id and r.test_order_id=q.test_order_id and r.external_reference=q.external_reference
   left join pitacco_private.integration_99entrega_test_delivery d on d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified
   left join pitacco_private.integration_99entrega_test_cancel c on c.reservation_id=r.id
   where q.provider='99entrega'
   order by q.expires_at desc,q.id limit 10
  )z),'[]'::jsonb);
 elsif p_provider='ifood-shipping' then
  -- Read the original test merchant's external quote, booking and event
  -- ledgers; do not include marketplace or production orders.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select x.updated_at stamp,jsonb_build_object('scenario_id',x.quote_id,'provider','ifood-shipping','environment','sandbox','expires_at',x.expires_at,
    'credential_revision',null,'current_credential',null,
    'dispatch_recorded',b.submitted,
    'tracking_recorded',b.submitted and (e.tracked or e.cancelled),
    'cancellation_observed',b.submitted and e.cancelled,
    'cancellation_recorded',false) j
   from pitacco_private.ifood_shipping_external_tests x
   join pitacco_private.ifood_merchants m on m.merchant_id=x.merchant_id and m.store_id=x.store_id and m.test_only and m.credential is null
   cross join lateral(select coalesce(x.state='submitted' and x.attempt is not null and x.provider_http=202 and x.external_id is not null,false) submitted)b
   cross join lateral(select
    exists(select 1 from pitacco_private.ifood_shipping_test_events ev where ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at<=now() and ev.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER','DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED')) tracked,
    exists(select 1 from pitacco_private.ifood_shipping_external_actions c join pitacco_private.ifood_shipping_test_events ev on ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at>=c.claimed_at and ev.event_at<=now() and ev.code in ('CANCELLED','DELIVERY_CANCELLED') where c.external_id=x.external_id and c.kind='cancel' and c.request_id=x.external_id) cancelled)e
   order by x.updated_at desc,x.quote_id limit 10
  )z),'[]'::jsonb);
 end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'expires_at',q.expires_at,'approval_expires_at',x.approved_until,
   'store_id',q.store_id,'fee_cents',q.fee_cents,
   'reservation_state',coalesce(d.state,'not_reserved'),
   'cancel_available',coalesce(d.state='submitted' and d.send_permit is not null and d.provider_reference is not null and x.approved_until>now() and i.id is null and s.lease_id is null and s.verified_at>=now()-interval '30 seconds' and s.verified_at<=now() and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and s.snapshot->>'state' in ('searching','courier_on_way'),false),
   'cancel_state',i.state,
   'scenario_window_open',q.expires_at>now() and x.approved_until>now(),
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_observed',coalesce(d.send_permit is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_recorded',coalesce(d.send_permit is not null and i.permit_id is not null and i.sent_at is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and d.state='released' and r.intent_id is not null and f.intent_id is not null,false),
   'checked_at',s.verified_at) j
  from pitacco_private.integration_hub_quote q
  join pitacco_private.integration_hub_sandbox_fixture x on x.quote_id=q.id
  left join pitacco_private.integration_hub_dispatch d on d.quote_id=q.id and d.store_id=q.store_id and d.order_id=q.order_id and d.provider=q.provider and d.environment='sandbox'
  left join pitacco_private.integration_hub_sandbox_snapshot s on s.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_intent i on i.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_review r on r.intent_id=i.id
  left join pitacco_private.integration_hub_sandbox_cancel_finance f on f.intent_id=i.id and f.dispatch_id=d.id
  where q.environment='sandbox' and q.provider=p_provider
  order by q.quoted_at desc,q.id limit 10
 )z),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_evidence(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_evidence(text) to authenticated;
commit;
) or p_quote->'stopIds'->>0=p_quote->'stopIds'->>1 then raise exception 'Distância, valor ou paradas inválidos' using errcode='22023';end if;
 created:=to_timestamp((p_quote->>'createdAt')::double precision/1000);expires:=to_timestamp((p_quote->>'expiresAt')::double precision/1000);
 if created>t or expires<=t+interval '2 seconds' or expires<=created or expires>created+interval '5 minutes' then raise exception 'Cotação vencida' using errcode='22023';end if;
 insert into pitacco_private.integration_hub_quote(store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,provider_distance_meters,quoted_at,expires_at,continuation)
 values(p_store,p_order,'lalamove','sandbox',s.account_fingerprint,s.credential_revision,c.revision,r,1,p_order_fingerprint,distance::integer,p_quote->>'estimateId',p_quote->>'externalOrderId',vehicle,fee::bigint,distance::integer,created,expires,jsonb_build_object('serviceType',service,'stopIds',p_quote->'stopIds'))
 returning * into q;
 insert into pitacco_private.integration_hub_sandbox_fixture(quote_id,contact_fingerprint,approved_until) values(q.id,p_contact_fingerprint,p_approved_until);
 -- Recheck the original reservation gate and roll back both writes on mismatch.
 perform pitacco_private.integration_hub_sandbox_dispatch_scope(q.id);
 return jsonb_build_object('quoteId',q.id,'provider','lalamove','environment','sandbox','feeCents',q.fee_cents,'vehicle',q.vehicle,'providerCalled',false);
end $f$;
revoke all on function public.pitacco_lalamove_sandbox_quote_record(uuid,uuid,uuid,uuid,text,text,jsonb,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_sandbox_quote_record(uuid,uuid,uuid,uuid,text,text,jsonb,text,timestamptz) to service_role;
-- Owner-only historical projection of the SAME sandbox ledger. No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 if p_provider='99entrega' then
  -- Legacy quotes without a creation timestamp remain historical evidence.
  -- Newly recorded quotes carry their actual credential revision and timestamp.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select q.expires_at stamp,jsonb_build_object('scenario_id',q.id,'provider','99entrega','environment','sandbox','expires_at',q.expires_at,
    'credential_revision',case when q.quoted_at is not null then q.credential_revision end,'current_credential',case when q.quoted_at is not null and q.credential_revision is not null then pitacco_private.integration_99entrega_quote_credential(q.id) is not null end,
    'fee_cents',q.fee_cents,'reservation_state',coalesce(r.state,'not_reserved'),
    'cancel_available',coalesce(q.quoted_at is not null and q.external_reference='pitacco-test-'||q.test_order_id::text and r.actor_id is not null and r.state='submitted' and d.environment_verified and d.status in ('finding','waiting') and c.id is null,false),
    'cancel_state',c.state,'reconcile_available',coalesce(q.quoted_at is not null and r.actor_id is not null and r.state='submitted' and c.permit_id is not null and c.state in ('sending','uncertain','cancellation_requested') and c.cancellation_observed_at is null,false),
    'dispatch_recorded',coalesce(r.state='submitted' and d.environment_verified,false),
    'tracking_recorded',coalesce(r.state='submitted' and d.environment_verified and (d.revision>1 or (c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference)),false),
    'cancellation_observed',coalesce(r.state='submitted' and d.environment_verified and c.permit_id is not null and c.cancellation_observed_at>=c.sent_at and c.cancellation_observed_reference=c.observed_reference,false),
    'cancellation_recorded',false)||case when q.quoted_at is not null then jsonb_build_object('quoted_at',q.quoted_at) else '{}'::jsonb end j
   from pitacco_private.integration_dispatch_test_quote q
   join pitacco_private.integration_webhook_account a on a.id=q.account_id and a.provider='99entrega' and a.environment='sandbox' and a.verified_at is not null
   left join pitacco_private.integration_dispatch_test_reservation r on r.quote_id=q.id and r.account_id=q.account_id and r.test_order_id=q.test_order_id and r.external_reference=q.external_reference
   left join pitacco_private.integration_99entrega_test_delivery d on d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified
   left join pitacco_private.integration_99entrega_test_cancel c on c.reservation_id=r.id
   where q.provider='99entrega'
   order by q.expires_at desc,q.id limit 10
  )z),'[]'::jsonb);
 elsif p_provider='ifood-shipping' then
  -- Read the original test merchant's external quote, booking and event
  -- ledgers; do not include marketplace or production orders.
  return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
   select x.updated_at stamp,jsonb_build_object('scenario_id',x.quote_id,'provider','ifood-shipping','environment','sandbox','expires_at',x.expires_at,
    'credential_revision',null,'current_credential',null,
    'dispatch_recorded',b.submitted,
    'tracking_recorded',b.submitted and (e.tracked or e.cancelled),
    'cancellation_observed',b.submitted and e.cancelled,
    'cancellation_recorded',false) j
   from pitacco_private.ifood_shipping_external_tests x
   join pitacco_private.ifood_merchants m on m.merchant_id=x.merchant_id and m.store_id=x.store_id and m.test_only and m.credential is null
   cross join lateral(select coalesce(x.state='submitted' and x.attempt is not null and x.provider_http=202 and x.external_id is not null,false) submitted)b
   cross join lateral(select
    exists(select 1 from pitacco_private.ifood_shipping_test_events ev where ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at<=now() and ev.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER','DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED')) tracked,
    exists(select 1 from pitacco_private.ifood_shipping_external_actions c join pitacco_private.ifood_shipping_test_events ev on ev.merchant_id=x.merchant_id and ev.external_id=x.external_id and ev.event_at>=c.claimed_at and ev.event_at<=now() and ev.code in ('CANCELLED','DELIVERY_CANCELLED') where c.external_id=x.external_id and c.kind='cancel' and c.request_id=x.external_id) cancelled)e
   order by x.updated_at desc,x.quote_id limit 10
  )z),'[]'::jsonb);
 end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'expires_at',q.expires_at,'approval_expires_at',x.approved_until,
   'store_id',q.store_id,'fee_cents',q.fee_cents,
   'reservation_state',coalesce(d.state,'not_reserved'),
   'cancel_available',coalesce(d.state='submitted' and d.send_permit is not null and d.provider_reference is not null and x.approved_until>now() and i.id is null and s.lease_id is null and s.verified_at>=now()-interval '30 seconds' and s.verified_at<=now() and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and s.snapshot->>'state' in ('searching','courier_on_way'),false),
   'cancel_state',i.state,
   'scenario_window_open',q.expires_at>now() and x.approved_until>now(),
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_observed',coalesce(d.send_permit is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
   'cancellation_recorded',coalesce(d.send_permit is not null and i.permit_id is not null and i.sent_at is not null and s.snapshot->>'cancellationObserved'='true' and s.verified_at>=i.sent_at and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox' and d.state='released' and r.intent_id is not null and f.intent_id is not null,false),
   'checked_at',s.verified_at) j
  from pitacco_private.integration_hub_quote q
  join pitacco_private.integration_hub_sandbox_fixture x on x.quote_id=q.id
  left join pitacco_private.integration_hub_dispatch d on d.quote_id=q.id and d.store_id=q.store_id and d.order_id=q.order_id and d.provider=q.provider and d.environment='sandbox'
  left join pitacco_private.integration_hub_sandbox_snapshot s on s.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_intent i on i.dispatch_id=d.id
  left join pitacco_private.integration_hub_cancel_review r on r.intent_id=i.id
  left join pitacco_private.integration_hub_sandbox_cancel_finance f on f.intent_id=i.id and f.dispatch_id=d.id
  where q.environment='sandbox' and q.provider=p_provider
  order by q.quoted_at desc,q.id limit 10
 )z),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_owner_delivery_sandbox_evidence(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_delivery_sandbox_evidence(text) to authenticated;
commit;
