-- Read-only reconciliation rehearsal for submitted sandbox reservations.
-- Sandbox snapshots are deliberately separate from the live merchant order cards.
begin;
create table if not exists pitacco_private.integration_hub_sandbox_snapshot(
 dispatch_id uuid primary key references pitacco_private.integration_hub_dispatch(id) on delete restrict,
 lease_id uuid, lease_until timestamptz, event_id uuid, event_provider text,
 next_attempt_at timestamptz not null default now(),
 snapshot jsonb, verified_at timestamptz,
 check((lease_id is null)=(lease_until is null)),
 check((lease_id is null)=(event_id is null)),
 check((lease_id is null)=(event_provider is null)),
 check(event_provider is null or event_provider in ('lalamove','uber-direct')),
 check(snapshot is null or jsonb_typeof(snapshot)='object')
);
alter table pitacco_private.integration_hub_sandbox_snapshot enable row level security;
revoke all on pitacco_private.integration_hub_sandbox_snapshot from public,anon,authenticated,service_role;
-- Resolve only exact known provider references, account, revision, store and sandbox.
-- Replacement IDs are never automatically adopted from an incoming callback.
create or replace view pitacco_private.integration_hub_sandbox_pending as
 select 'lalamove'::text provider,i.id event_id,i.received_at,i.occurred_at,s.receiver_id,s.store_id,s.credential_revision,s.account_fingerprint account_reference,i.provider_order_id provider_reference
 from pitacco_private.integration_lalamove_merchant_inbox i
 join pitacco_private.integration_lalamove_merchant_setup s on s.receiver_id=i.receiver_id and s.credential_revision=i.credential_revision
 where i.state='pending_reconciliation' and s.environment='sandbox' and s.receiver_enabled
 union all
 select 'uber-direct'::text,i.id,i.received_at,i.occurred_at,s.receiver_id,s.store_id,s.credential_revision,s.customer_id::text,i.delivery_id
 from pitacco_private.integration_uber_merchant_inbox i
 join pitacco_private.integration_uber_merchant_setup s on s.receiver_id=i.receiver_id and s.credential_revision=i.credential_revision
 where i.state='pending_reconciliation' and s.environment='sandbox' and s.receiver_enabled;
revoke all on pitacco_private.integration_hub_sandbox_pending from public,anon,authenticated,service_role;
create or replace function public.pitacco_delivery_hub_sandbox_reconcile_claim()
returns jsonb language plpgsql security definer set search_path='' as $f$
declare x record;ctx jsonb;l uuid;t timestamptz;
begin
 -- Lock the dispatch row while issuing the lease; one concurrent read per delivery.
 select e.*,d.id dispatch_id,d.order_id,q.vehicle into x
 from pitacco_private.integration_hub_sandbox_pending e
 join pitacco_private.integration_hub_dispatch d on d.store_id=e.store_id and d.provider=e.provider and d.environment='sandbox' and d.state='submitted' and d.provider_reference=e.provider_reference
 join pitacco_private.integration_hub_quote q on q.id=d.quote_id and q.store_id=d.store_id and q.order_id=d.order_id and q.provider=e.provider and q.environment='sandbox' and q.credential_revision=e.credential_revision and q.account_reference=e.account_reference
 left join pitacco_private.integration_hub_sandbox_snapshot p on p.dispatch_id=d.id
 where (p.lease_until is null or p.lease_until<=clock_timestamp()) and (p.next_attempt_at is null or p.next_attempt_at<=clock_timestamp())
 and not exists(select 1 from pitacco_private.integration_hub_dispatch d2 join pitacco_private.integration_hub_quote q2 on q2.id=d2.quote_id where d2.id<>d.id and d2.provider=d.provider and d2.environment='sandbox' and d2.provider_reference=d.provider_reference and q2.account_reference=q.account_reference and d2.state<>'released')
 order by e.received_at,e.event_id limit 1 for update of d skip locked;
 if not found then return null;end if;
 ctx:=case when x.provider='lalamove' then public.pitacco_lalamove_merchant_receiver_context(x.receiver_id,'sandbox') else public.pitacco_uber_merchant_receiver_context(x.receiver_id,'sandbox') end;
 if ctx is null or (ctx->>'revision')::bigint is distinct from x.credential_revision or ctx->>'store_id' is distinct from x.store_id::text then
  insert into pitacco_private.integration_hub_sandbox_snapshot(dispatch_id,next_attempt_at) values(x.dispatch_id,clock_timestamp()+interval '1 minute') on conflict(dispatch_id) do update set next_attempt_at=excluded.next_attempt_at;
  return null;
 end if;
 t:=clock_timestamp();l:=gen_random_uuid();
 insert into pitacco_private.integration_hub_sandbox_snapshot(dispatch_id,lease_id,lease_until,event_id,event_provider,next_attempt_at)
 values(x.dispatch_id,l,t+interval '45 seconds',x.event_id,x.provider,t)
 on conflict(dispatch_id) do update set lease_id=excluded.lease_id,lease_until=excluded.lease_until,event_id=excluded.event_id,event_provider=excluded.event_provider,next_attempt_at=excluded.next_attempt_at;
 return jsonb_build_object('dispatch_id',x.dispatch_id,'order_id',x.order_id,'provider',x.provider,'provider_reference',x.provider_reference,'vehicle',x.vehicle,'lease_id',l,'event_id',x.event_id,'account',ctx);
end $f$;
create or replace function public.pitacco_delivery_hub_sandbox_reconcile_finish(p_dispatch uuid,p_lease uuid,p_state text,p_vehicle text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;s pitacco_private.integration_hub_sandbox_snapshot%rowtype;e record;ctx jsonb;t timestamptz:=clock_timestamp();
begin
 select * into d from pitacco_private.integration_hub_dispatch where id=p_dispatch and environment='sandbox' and state='submitted' for update;
 if not found then return jsonb_build_object('committed',false);end if;
 select * into s from pitacco_private.integration_hub_sandbox_snapshot where dispatch_id=p_dispatch for update;
 if not found or p_lease is null or s.lease_id is distinct from p_lease or s.lease_until<=t then return jsonb_build_object('committed',false);end if;
 select * into q from pitacco_private.integration_hub_quote where id=d.quote_id;
 select * into e from pitacco_private.integration_hub_sandbox_pending where event_id=s.event_id and provider=s.event_provider and provider=d.provider and store_id=d.store_id and provider_reference=d.provider_reference and credential_revision=q.credential_revision and account_reference=q.account_reference;
 if not found then return jsonb_build_object('committed',false);end if;
 ctx:=case when e.provider='lalamove' then public.pitacco_lalamove_merchant_receiver_context(e.receiver_id,'sandbox') else public.pitacco_uber_merchant_receiver_context(e.receiver_id,'sandbox') end;
 if ctx is null or (ctx->>'revision')::bigint is distinct from q.credential_revision or ctx->>'store_id' is distinct from d.store_id::text then return jsonb_build_object('committed',false);end if;
 if p_state is null then
  update pitacco_private.integration_hub_sandbox_snapshot set lease_id=null,lease_until=null,event_id=null,event_provider=null,next_attempt_at=t+interval '1 minute' where dispatch_id=d.id;
  return jsonb_build_object('committed',true,'reconciled',false);
 end if;
 if p_state not in ('searching','courier_on_way','courier_arrived','reassigning','checking','in_delivery','delivered','attention') or (p_vehicle is not null and p_vehicle not in ('bike','moto','car','van','truck','utility','walking')) then raise exception 'Projeção inválida' using errcode='22023';end if;
 -- Do not persist courier contact, GPS, raw response, or unverified assignment IDs.
 update pitacco_private.integration_hub_sandbox_snapshot set snapshot=jsonb_build_object('provider',d.provider,'state',p_state,'vehicle',p_vehicle,'verified',true,'environment','sandbox'),verified_at=t,lease_id=null,lease_until=null,event_id=null,event_provider=null,next_attempt_at=t where dispatch_id=d.id;
 if e.provider='lalamove' then update pitacco_private.integration_lalamove_merchant_inbox set state='reconciled' where id=e.event_id and state='pending_reconciliation';
 else update pitacco_private.integration_uber_merchant_inbox set state='reconciled' where id=e.event_id and state='pending_reconciliation';end if;
 return jsonb_build_object('committed',true,'reconciled',true);
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_reconcile_claim(),public.pitacco_delivery_hub_sandbox_reconcile_finish(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_reconcile_claim(),public.pitacco_delivery_hub_sandbox_reconcile_finish(uuid,uuid,text,text) to service_role;
-- Cancellation rehearsal for the two providers with a shared sandbox dispatch
-- ledger. 99Entrega and iFood retain their separate homologation flows.
-- No production or browser grant; a subsequent worker must do a fresh provider
-- GET, confirm the exact binding and only then consume the one-use permit.
alter table pitacco_private.integration_hub_cancel_intent
 add column if not exists state text not null default 'awaiting_review' check(state in ('awaiting_review','sending','cancellation_requested','cancellation_rejected','uncertain')),
 add column if not exists cancel_actor_session uuid,
 add column if not exists fee_acknowledged boolean not null default false,
 add column if not exists store_custody_confirmed_at timestamptz,
 add column if not exists permit_id uuid,
 add column if not exists sent_at timestamptz,
 add column if not exists finished_at timestamptz;
create or replace function pitacco_private.integration_hub_sandbox_cancel_request(p_store uuid,p_order uuid,p_dispatch uuid,p_fee_ack boolean,p_store_has_package boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d pitacco_private.integration_hub_dispatch%rowtype;i pitacco_private.integration_hub_cancel_intent%rowtype;j jsonb;
begin
 if p_store is null or p_order is null or p_dispatch is null or auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sessão de gestor indisponível' using errcode='42501';end if;
 if p_fee_ack is distinct from true or p_store_has_package is distinct from true then raise exception 'Confirme eventual taxa e pedido ainda na loja' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('delivery-hub:'||p_order::text,0));
 select * into d from pitacco_private.integration_hub_dispatch where id=p_dispatch and store_id=p_store and order_id=p_order and environment='sandbox' and provider in ('lalamove','uber-direct') and state='submitted' for update;
 if not found then raise exception 'Entrega de teste indisponível' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=d.quote_id and approved_until>clock_timestamp()) then raise exception 'Cenário sintético indisponível' using errcode='42501';end if;
 j:=pitacco_private.integration_hub_request_cancel(p_store,p_order,p_dispatch);
 select * into i from pitacco_private.integration_hub_cancel_intent where id=(j->>'intentId')::uuid for update;
 -- Repeated clicks return the same intent; never refresh a stale physical
 -- custody confirmation implicitly or re-arm an already consumed permit.
 if i.store_custody_confirmed_at is null and i.state='awaiting_review' and i.actor_id=auth.uid() then
  update pitacco_private.integration_hub_cancel_intent set cancel_actor_session=(auth.jwt()->>'session_id')::uuid,fee_acknowledged=true,store_custody_confirmed_at=clock_timestamp() where id=i.id returning * into i;
 end if;
 return jsonb_build_object('intentId',i.id,'state',i.state,'operational',false,'allowNewDispatch',false);
end $f$;
revoke all on function pitacco_private.integration_hub_sandbox_cancel_request(uuid,uuid,uuid,boolean,boolean) from public,anon,authenticated,service_role;

create or replace function public.pitacco_delivery_hub_sandbox_cancel_begin(p_intent uuid,p_preflight jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i pitacco_private.integration_hub_cancel_intent%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;s pitacco_private.integration_hub_sandbox_snapshot%rowtype;oid uuid;permit uuid;t timestamptz;v_provider_status text;
begin
 select x.order_id into oid from pitacco_private.integration_hub_cancel_intent c join pitacco_private.integration_hub_dispatch x on x.id=c.dispatch_id where c.id=p_intent;
 if not found then raise exception 'Cancelamento indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('delivery-hub:'||oid::text,0));
 t:=clock_timestamp();
 select * into i from pitacco_private.integration_hub_cancel_intent where id=p_intent for update;
 select * into d from pitacco_private.integration_hub_dispatch where id=i.dispatch_id and environment='sandbox' and provider in ('lalamove','uber-direct') and state='submitted' for update;
 if not found or d.provider_reference is null or i.state<>'awaiting_review' or i.permit_id is not null or not i.fee_acknowledged or i.store_custody_confirmed_at is null or i.store_custody_confirmed_at not between t-interval '2 minutes' and t or i.cancel_actor_session is null or not pitacco_private.integration_lalamove_manager_allowed(d.store_id,i.actor_id,i.cancel_actor_session::text) then raise exception 'Autorização de cancelamento indisponível' using errcode='42501';end if;
 select * into q from pitacco_private.integration_hub_quote where id=d.quote_id and store_id=d.store_id and order_id=d.order_id and provider=d.provider and environment='sandbox' for share;
 if not found or not exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and approved_until>t) then raise exception 'Cenário sintético indisponível' using errcode='42501';end if;
 -- Credential rotation or account mismatch must be reviewed; global pause of
 -- new bookings must not prevent cancellation of an existing delivery.
 if not exists(select 1 from pitacco_private.integration_credential_vault v where v.store_id=d.store_id and v.provider=d.provider and v.environment='sandbox' and v.revision=q.credential_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=v.store_id and n.provider=v.provider and n.environment=v.environment and n.revision>v.revision)) then raise exception 'Credencial alterada' using errcode='42501';end if;
 if d.provider='lalamove' then
  perform 1 from pitacco_private.integration_lalamove_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and account_fingerprint=q.account_reference and receiver_enabled and webhook_verified for share;
 else
  perform 1 from pitacco_private.integration_uber_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and customer_id::text=q.account_reference and receiver_enabled and webhook_verified_at is not null for share;
 end if;
 if not found then raise exception 'Conta de teste alterada' using errcode='42501';end if;
 select * into s from pitacco_private.integration_hub_sandbox_snapshot where dispatch_id=d.id for update;
 t:=clock_timestamp();
 if i.store_custody_confirmed_at not between t-interval '2 minutes' and t or not pitacco_private.integration_lalamove_manager_allowed(d.store_id,i.actor_id,i.cancel_actor_session::text) or not exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and approved_until>t) then raise exception 'Autorização expirada' using errcode='42501';end if;
 if s.dispatch_id is null or s.verified_at is null or s.verified_at<t-interval '30 seconds' or s.verified_at>t or s.snapshot->>'verified' is distinct from 'true' or s.snapshot->>'provider' is distinct from d.provider or s.snapshot->>'environment' is distinct from 'sandbox' or s.lease_id is not null then raise exception 'Atualize a situação da entrega' using errcode='55000';end if;
 v_provider_status:=case s.snapshot->>'state' when 'searching' then 'searching' when 'courier_on_way' then 'assigned' when 'courier_arrived' then 'arrived' when 'reassigning' then 'reassigning' end;
 if v_provider_status is null or p_preflight is null or p_preflight->>'provider' is distinct from d.provider or p_preflight->>'providerOrderId' is distinct from d.provider_reference or p_preflight->>'accountReference' is distinct from q.account_reference or p_preflight->>'credentialRevision' is distinct from q.credential_revision::text or p_preflight->>'status' is distinct from v_provider_status or p_preflight->>'environment' is distinct from 'sandbox' or p_preflight->>'custody' is distinct from 'store' or p_preflight->>'custodyVerified' is distinct from 'true' or p_preflight->>'bindingVerified' is distinct from 'true' then raise exception 'Coleta ou vínculo não confirmado' using errcode='55000';end if;
 if exists(select 1 from public.deliveries where order_id=d.order_id and store_id=d.store_id and collected_at is not null) then raise exception 'Pedido já coletado' using errcode='55000';end if;
 if not exists(select 1 from public.orders o where o.id=d.order_id and o.store_id=d.store_id and o.status='accepted') then raise exception 'Pedido indisponível' using errcode='55000';end if;
 permit:=gen_random_uuid();
 update pitacco_private.integration_hub_cancel_intent set state='sending',permit_id=permit,sent_at=clock_timestamp() where id=i.id;
 return jsonb_build_object('state','sending','permitId',permit,'intentId',i.id,'dispatchId',d.id,'storeId',d.store_id,'orderId',d.order_id,'provider',d.provider,'providerOrderId',d.provider_reference,'accountReference',q.account_reference,'credentialRevision',q.credential_revision,'environment','sandbox','possibleFeeAcknowledged',true,'custody','store','custodyVerified',true,'status',v_provider_status);
end $f$;

create or replace function public.pitacco_delivery_hub_sandbox_cancel_finish(p_intent uuid,p_permit uuid,p_state text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i pitacco_private.integration_hub_cancel_intent%rowtype;oid uuid;
begin
 if p_permit is null or p_state is null or p_state not in ('cancellation_requested','cancellation_rejected','uncertain') then raise exception 'Resultado inválido' using errcode='22023';end if;
 select d.order_id into oid from pitacco_private.integration_hub_cancel_intent c join pitacco_private.integration_hub_dispatch d on d.id=c.dispatch_id where c.id=p_intent and d.environment='sandbox' and d.provider in ('lalamove','uber-direct');
 if not found then raise exception 'Cancelamento indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('delivery-hub:'||oid::text,0));
 select * into i from pitacco_private.integration_hub_cancel_intent where id=p_intent and permit_id=p_permit for update;
 if not found then raise exception 'Autorização indisponível' using errcode='42501';end if;
 if i.state=p_state then return jsonb_build_object('committed',true,'state',i.state,'allowNewDispatch',false);end if;
 if i.state<>'sending' then raise exception 'Resultado já registrado' using errcode='55000';end if;
 update pitacco_private.integration_hub_cancel_intent set state=p_state,finished_at=clock_timestamp() where id=i.id;
 -- A 2xx, a timeout, or a rejection is never evidence of closed custody and charges.
 return jsonb_build_object('committed',true,'state',p_state,'allowNewDispatch',false);
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_cancel_begin(uuid,jsonb),public.pitacco_delivery_hub_sandbox_cancel_finish(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_cancel_begin(uuid,jsonb),public.pitacco_delivery_hub_sandbox_cancel_finish(uuid,uuid,text) to service_role;
-- Exact cancellation observation is distinct from rejection, expiration,
-- return, or a successful cancellation request. The existing lease validates
-- the order/account binding; this wrapper adds only a redacted boolean.
create or replace function public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(p_dispatch uuid,p_lease uuid,p_state text,p_vehicle text,p_cancel_observed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;
begin
 if p_cancel_observed is null or (p_cancel_observed and p_state is distinct from 'attention') then raise exception 'Observação inválida' using errcode='22023';end if;
 j:=public.pitacco_delivery_hub_sandbox_reconcile_finish(p_dispatch,p_lease,p_state,p_vehicle);
 if j->>'committed'='true' and j->>'reconciled'='true' then
  update pitacco_private.integration_hub_sandbox_snapshot set snapshot=snapshot||jsonb_build_object('cancellationObserved',p_cancel_observed) where dispatch_id=p_dispatch;
 end if;
 return j;
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(uuid,uuid,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(uuid,uuid,text,text,boolean) to service_role;

-- Manual review rehearsal only. An authorized database reviewer, not a browser
-- or generic webhook, must verify current package custody, all linked attempts
-- and final charges independently. No grants or automatic release path.
create table if not exists pitacco_private.integration_hub_cancel_review(
 intent_id uuid primary key references pitacco_private.integration_hub_cancel_intent(id) on delete restrict,
 reviewed_by uuid not null,
 reviewed_at timestamptz not null default clock_timestamp(),
 observed_at timestamptz not null,
 evidence_reference text not null check(evidence_reference ~ '^[A-Za-z0-9_-]{1,160}$')
);
alter table pitacco_private.integration_hub_cancel_review enable row level security;
revoke all on pitacco_private.integration_hub_cancel_review from public,anon,authenticated,service_role;
-- A quoted fee is not the final charge. Record separately the provider's
-- confirmed final logistics cost (BRL cents) for this pre-pickup attempt.
-- This is manual evidence in a sandbox, not a payable, payment, refund,
-- commission adjustment, return purchase or permission to debit a customer.
create table if not exists pitacco_private.integration_hub_sandbox_cancel_finance(
 intent_id uuid primary key references pitacco_private.integration_hub_cancel_intent(id) on delete restrict,
 dispatch_id uuid not null unique references pitacco_private.integration_hub_dispatch(id) on delete restrict,
 reviewed_by uuid not null,
 reviewed_at timestamptz not null default clock_timestamp(),
 observed_at timestamptz not null,
 evidence_hash text not null check(evidence_hash ~ '^[0-9a-f]{64}$'),
 original_quote_cents bigint not null check(original_quote_cents>=0),
 final_cost_cents bigint not null check(final_cost_cents between 0 and 100000000),
 currency text not null default 'BRL' check(currency='BRL')
);
alter table pitacco_private.integration_hub_sandbox_cancel_finance enable row level security;
revoke all on pitacco_private.integration_hub_sandbox_cancel_finance from public,anon,authenticated,service_role;
-- A database reviewer with the store manager identity must verify the final
-- statement directly with the partner before recording this immutable receipt.
-- A SHA-256 evidence digest is an audit pointer, not proof of payment.
create or replace function pitacco_private.integration_hub_sandbox_cancel_finance_record(p_intent uuid,p_final_cents bigint,p_evidence_hash text,p_final_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i pitacco_private.integration_hub_cancel_intent%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;s pitacco_private.integration_hub_sandbox_snapshot%rowtype;v pitacco_private.integration_hub_sandbox_cancel_finance%rowtype;oid uuid;t timestamptz;
begin
 if auth.uid() is null then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_final_confirmed is distinct from true or p_final_cents is null or p_final_cents not between 0 and 100000000 or p_evidence_hash is null or p_evidence_hash !~ '^[0-9a-f]{64}$' then raise exception 'Conferência financeira final obrigatória' using errcode='22023';end if;
 select x.order_id into oid from pitacco_private.integration_hub_cancel_intent c join pitacco_private.integration_hub_dispatch x on x.id=c.dispatch_id where c.id=p_intent;
 if not found then raise exception 'Cancelamento indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('delivery-hub:'||oid::text,0));
 t:=clock_timestamp();
 select * into i from pitacco_private.integration_hub_cancel_intent where id=p_intent for update;
 select * into d from pitacco_private.integration_hub_dispatch where id=i.dispatch_id and environment='sandbox' and provider in ('lalamove','uber-direct') for update;
 if not found or not coalesce(public.is_store_manager(d.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into v from pitacco_private.integration_hub_sandbox_cancel_finance where intent_id=i.id;
 if found then
  if v.final_cost_cents is distinct from p_final_cents or v.evidence_hash is distinct from p_evidence_hash then raise exception 'Conferência financeira já registrada' using errcode='55000';end if;
  return jsonb_build_object('recorded',true,'final_cost_cents',v.final_cost_cents,'currency','BRL','allowNewDispatch',false);
 end if;
 if d.state<>'submitted' or i.state not in ('cancellation_requested','uncertain') or i.sent_at is null or i.permit_id is null then raise exception 'Cancelamento não reconciliável' using errcode='55000';end if;
 select * into s from pitacco_private.integration_hub_sandbox_snapshot where dispatch_id=d.id for update;
 if not found or s.lease_id is not null or s.verified_at is null or s.verified_at<i.sent_at or s.verified_at<t-interval '2 minutes' or s.verified_at>t or s.snapshot->>'verified' is distinct from 'true' or s.snapshot->>'environment' is distinct from 'sandbox' or s.snapshot->>'provider' is distinct from d.provider or s.snapshot->>'state' is distinct from 'attention' or s.snapshot->>'cancellationObserved' is distinct from 'true' or coalesce(s.snapshot->>'occurrence','delivery_issue')<>'delivery_issue' then raise exception 'Confirme o cancelamento antes da conferência financeira' using errcode='55000';end if;
 insert into pitacco_private.integration_hub_sandbox_cancel_finance(intent_id,dispatch_id,reviewed_by,observed_at,evidence_hash,original_quote_cents,final_cost_cents)
 values(i.id,d.id,auth.uid(),s.verified_at,p_evidence_hash,d.fee_cents,p_final_cents);
 return jsonb_build_object('recorded',true,'final_cost_cents',p_final_cents,'currency','BRL','allowNewDispatch',false);
end $f$;
revoke all on function pitacco_private.integration_hub_sandbox_cancel_finance_record(uuid,bigint,text,boolean) from public,anon,authenticated,service_role;
create or replace function pitacco_private.integration_hub_sandbox_cancel_release(p_intent uuid,p_evidence_reference text,p_package_at_store boolean,p_all_attempts_closed boolean,p_charges_resolved boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i pitacco_private.integration_hub_cancel_intent%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;s pitacco_private.integration_hub_sandbox_snapshot%rowtype;oid uuid;t timestamptz;
begin
 if auth.uid() is null or p_evidence_reference is null or p_evidence_reference !~ '^[A-Za-z0-9_-]{1,160}$' or p_package_at_store is distinct from true or p_all_attempts_closed is distinct from true or p_charges_resolved is distinct from true then raise exception 'Revisão incompleta' using errcode='22023';end if;
 select x.order_id into oid from pitacco_private.integration_hub_cancel_intent c join pitacco_private.integration_hub_dispatch x on x.id=c.dispatch_id where c.id=p_intent;
 if not found then raise exception 'Cancelamento indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('delivery-hub:'||oid::text,0));
 t:=clock_timestamp();
 select * into i from pitacco_private.integration_hub_cancel_intent where id=p_intent for update;
 select * into d from pitacco_private.integration_hub_dispatch where id=i.dispatch_id and environment='sandbox' and provider in ('lalamove','uber-direct') for update;
 if not found or not coalesce(public.is_store_manager(d.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if d.state='released' and exists(select 1 from pitacco_private.integration_hub_cancel_review where intent_id=i.id) then return jsonb_build_object('state','cancellation_confirmed','allowNewDispatch',true,'environment','sandbox');end if;
 if d.state<>'submitted' or i.state not in ('cancellation_requested','uncertain') or i.sent_at is null or i.permit_id is null then raise exception 'Cancelamento não reconciliável' using errcode='55000';end if;
 select * into s from pitacco_private.integration_hub_sandbox_snapshot where dispatch_id=d.id for update;
 if not found or s.lease_id is not null or s.verified_at is null or s.verified_at<i.sent_at or s.verified_at<t-interval '2 minutes' or s.verified_at>t or s.snapshot->>'verified' is distinct from 'true' or s.snapshot->>'environment' is distinct from 'sandbox' or s.snapshot->>'provider' is distinct from d.provider or s.snapshot->>'state' is distinct from 'attention' or s.snapshot->>'cancellationObserved' is distinct from 'true' then raise exception 'Cancelamento não confirmado pelo parceiro' using errcode='55000';end if;
 if coalesce(s.snapshot->>'occurrence','delivery_issue')<>'delivery_issue' then raise exception 'Ocorrência após coleta requer revisão própria' using errcode='55000';end if;
 if not exists(select 1 from pitacco_private.integration_hub_sandbox_cancel_finance f where f.intent_id=i.id and f.dispatch_id=d.id and f.observed_at>=i.sent_at and f.observed_at<=s.verified_at and f.reviewed_at<=t and f.original_quote_cents=d.fee_cents) then raise exception 'Conferência financeira registrada obrigatória' using errcode='55000';end if;
 if not exists(select 1 from public.orders where id=d.order_id and store_id=d.store_id and status='accepted') or exists(select 1 from public.deliveries where order_id=d.order_id and store_id=d.store_id and collected_at is not null) then raise exception 'Custódia ou pedido incompatível' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.integration_hub_dispatch where order_id=d.order_id and id<>d.id and state<>'released') then raise exception 'Outra contratação permanece aberta' using errcode='55000';end if;
 insert into pitacco_private.integration_hub_cancel_review(intent_id,reviewed_by,observed_at,evidence_reference) values(i.id,auth.uid(),s.verified_at,p_evidence_reference);
 update pitacco_private.integration_hub_dispatch set state='released',updated_at=t where id=d.id;
 return jsonb_build_object('state','cancellation_confirmed','allowNewDispatch',true,'environment','sandbox');
end $f$;
revoke all on function pitacco_private.integration_hub_sandbox_cancel_release(uuid,text,boolean,boolean,boolean) from public,anon,authenticated,service_role;
-- Internal context for cancellation only. No merchant browser access, and no
-- dependency on the global flag for NEW dispatches.
create or replace function public.pitacco_delivery_hub_sandbox_cancel_context(p_intent uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i pitacco_private.integration_hub_cancel_intent%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;q pitacco_private.integration_hub_quote%rowtype;a jsonb;r uuid;t timestamptz:=clock_timestamp();
begin
 select * into i from pitacco_private.integration_hub_cancel_intent where id=p_intent and state='awaiting_review' and permit_id is null and fee_acknowledged and store_custody_confirmed_at between t-interval '2 minutes' and t;
 if not found then return null;end if;
 select * into d from pitacco_private.integration_hub_dispatch where id=i.dispatch_id and environment='sandbox' and provider in ('lalamove','uber-direct') and state='submitted' and provider_reference is not null;
 if not found or i.cancel_actor_session is null or not pitacco_private.integration_lalamove_manager_allowed(d.store_id,i.actor_id,i.cancel_actor_session::text) then return null;end if;
 select * into q from pitacco_private.integration_hub_quote where id=d.quote_id and store_id=d.store_id and order_id=d.order_id and provider=d.provider and environment='sandbox';
 if not found or not exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=q.id and approved_until>t) then return null;end if;
 if exists(select 1 from public.deliveries where store_id=d.store_id and order_id=d.order_id and collected_at is not null) or not exists(select 1 from public.orders where id=d.order_id and store_id=d.store_id and status='accepted') then return null;end if;
 if d.provider='lalamove' then
  select receiver_id into r from pitacco_private.integration_lalamove_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and account_fingerprint=q.account_reference and receiver_enabled and webhook_verified;
  if not found then return null;end if;
  a:=public.pitacco_lalamove_merchant_receiver_context(r,'sandbox');
 else
  select receiver_id into r from pitacco_private.integration_uber_merchant_setup where store_id=d.store_id and environment='sandbox' and credential_revision=q.credential_revision and customer_id::text=q.account_reference and receiver_enabled and webhook_verified_at is not null;
  if not found then return null;end if;
  a:=public.pitacco_uber_merchant_receiver_context(r,'sandbox');
 end if;
 if a is null or a->>'store_id' is distinct from d.store_id::text or a->>'environment' is distinct from 'sandbox' or a->>'revision' is distinct from q.credential_revision::text then return null;end if;
 return jsonb_build_object('intentId',i.id,'dispatchId',d.id,'orderId',d.order_id,'storeId',d.store_id,'provider',d.provider,'providerOrderId',d.provider_reference,'environment','sandbox','credentialRevision',q.credential_revision,'accountReference',q.account_reference,'possibleFeeAcknowledged',true,'storeCustodyConfirmed',true,'account',a);
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_cancel_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_cancel_context(uuid) to service_role;
-- Redacted return evidence; never expose related delivery IDs or credentials.
create or replace function public.pitacco_delivery_hub_sandbox_reconcile_finish_v3(p_dispatch uuid,p_lease uuid,p_state text,p_vehicle text,p_cancel_observed boolean,p_occurrence text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;
begin
 if p_occurrence is not null and (p_state is distinct from 'attention' or p_occurrence not in ('delivery_issue','return_checking','return_in_progress','return_reported') or (p_cancel_observed is true and p_occurrence<>'delivery_issue')) then raise exception 'Ocorrência inválida' using errcode='22023';end if;
 j:=public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(p_dispatch,p_lease,p_state,p_vehicle,p_cancel_observed);
 if j->>'committed'='true' and j->>'reconciled'='true' and p_occurrence is not null then
  update pitacco_private.integration_hub_sandbox_snapshot set snapshot=snapshot||jsonb_build_object('occurrence',p_occurrence) where dispatch_id=p_dispatch;
 end if;
 return j;
end $f$;
revoke all on function public.pitacco_delivery_hub_sandbox_reconcile_finish_v3(uuid,uuid,text,text,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_sandbox_reconcile_finish_v3(uuid,uuid,text,text,boolean,text) to service_role;
commit;
