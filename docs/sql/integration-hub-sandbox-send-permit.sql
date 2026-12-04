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
 perform pitacco_private.integration_hub_quote_scope(d.store_id,d.order_id,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');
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
 perform pitacco_private.integration_hub_quote_scope(d.store_id,d.order_id,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');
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
-- Owner-only historical projection of the SAME sandbox ledger. No new table,
-- no duplicated report, no write, no provider call, no commercial approval.
create or replace function public.pitacco_owner_delivery_sandbox_evidence(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('lalamove','uber-direct') then raise exception 'Conector sem projeção de evidências' using errcode='22023';end if;
 return coalesce((select jsonb_agg(z.j order by z.stamp desc) from (
  select q.quoted_at stamp,jsonb_build_object(
   'scenario_id',q.id,'provider',q.provider,'environment','sandbox','quoted_at',q.quoted_at,
   'credential_revision',q.credential_revision,
   'current_credential',exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=q.provider and v.store_id=q.store_id and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault newer where newer.provider=v.provider and newer.store_id=v.store_id and newer.environment=v.environment and newer.revision>v.revision)),
   'dispatch_recorded',coalesce(d.send_permit is not null and d.provider_reference is not null and d.state in ('submitted','released'),false),
   'tracking_recorded',coalesce(d.send_permit is not null and s.verified_at is not null and s.snapshot->>'verified'='true' and s.snapshot->>'provider'=q.provider and s.snapshot->>'environment'='sandbox',false),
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
