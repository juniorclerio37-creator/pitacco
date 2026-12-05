-- Private commercial checkout payment intents. No grants, no checkout activation.
-- The eventual checkout orchestrator must supply an independently validated
-- canonical checkout snapshot and total. No order is created by this ledger.
begin;
create table if not exists pitacco_private.mp_commercial_pix_intent(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete restrict,
 checkout_id uuid not null,
 merchant_user_id text not null check(merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 platform_revision bigint not null check(platform_revision>0),
 credential_revision bigint not null check(credential_revision>0),
 amount_cents integer not null check(amount_cents between 1 and 1000000),
 checkout_fingerprint text not null check(checkout_fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz not null default now(),
 expires_at timestamptz not null,
 dispatch_state text not null default 'reserved' check(dispatch_state in ('reserved','claimed','unknown','recorded')),
 payment_id text unique check(payment_id ~ '^[1-9][0-9]{0,29}$'),
 payment_status text check(payment_status in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back')),
 provider_updated_at timestamptz,
 approved_at timestamptz,
 unique(store_id,checkout_id),
 check((dispatch_state='recorded')=(payment_id is not null)),
 check((payment_id is null)=(payment_status is null))
);
alter table pitacco_private.mp_commercial_pix_intent enable row level security;
revoke all on pitacco_private.mp_commercial_pix_intent from public,anon,authenticated,service_role;

-- Reserve only after checkout validation. Replay returns the same intent and
-- rejects any changed total, payload or recipient.
create or replace function pitacco_private.mp_commercial_pix_reserve(p_store uuid,p_checkout uuid,p_amount integer,p_fingerprint text)
returns uuid language plpgsql security invoker set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype;
 a pitacco_private.mp_commercial_pix_intent%rowtype;
begin
 if p_store is null or p_checkout is null or p_amount is null or p_amount not between 1 and 1000000 or p_fingerprint is null or p_fingerprint !~ '^[0-9a-f]{64}$' then raise exception 'Checkout inválido' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||p_store::text||':'||p_checkout::text,0));
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Conta indisponível' using errcode='42501';end if;
 select * into a from pitacco_private.mp_commercial_pix_intent where store_id=p_store and checkout_id=p_checkout for update;
 if found then
  if a.amount_cents<>p_amount or a.checkout_fingerprint<>p_fingerprint or a.merchant_user_id<>c.merchant_user_id then raise exception 'Checkout divergente' using errcode='22023';end if;
  return a.id;
 end if;
 insert into pitacco_private.mp_commercial_pix_intent(store_id,checkout_id,merchant_user_id,platform_revision,credential_revision,amount_cents,checkout_fingerprint,expires_at)
 values(p_store,p_checkout,c.merchant_user_id,c.platform_revision,c.credential_revision,p_amount,p_fingerprint,now()+interval '35 minutes') returning * into a;
 return a.id;
end $f$;

-- A persisted claim precedes the provider request. Never claim a second time,
-- including after timeout. A caller must also check commercial release and
-- merchant activation before dispatch, when the orchestrator is integrated.
create or replace function pitacco_private.mp_commercial_pix_claim(p_intent uuid)
returns boolean language plpgsql security invoker set search_path='' as $f$
begin
 update pitacco_private.mp_commercial_pix_intent a set dispatch_state='claimed'
 where a.id=p_intent and a.dispatch_state='reserved' and a.expires_at>now()+interval '30 minutes'
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c where c.store_id=a.store_id and c.merchant_user_id=a.merchant_user_id and c.platform_revision=a.platform_revision and c.credential_revision=a.credential_revision and c.expires_at>now())
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id=a.store_id and v.revision=a.credential_revision and v.revoked_at is null)
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revision=a.platform_revision and v.revoked_at is null);
 return found;
end $f$;

-- Only the trusted server may call after exact provider GET/POST verification.
-- The first provider ID is immutable; status updates are monotonic. A verified
-- paid intent is not a released order until an atomic checkout finalizer exists.
create or replace function pitacco_private.mp_commercial_pix_record(p_intent uuid,p_store uuid,p_merchant text,p_amount integer,p_payment text,p_status text,p_updated timestamptz)
returns text language plpgsql security invoker set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype;
begin
 select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent for update;
 if not found or a.store_id is distinct from p_store or a.merchant_user_id is distinct from p_merchant or a.amount_cents is distinct from p_amount or a.dispatch_state not in ('claimed','unknown','recorded') or (a.payment_id is not null and a.payment_id is distinct from p_payment) then raise exception 'Pagamento divergente' using errcode='42501';end if;
 if p_payment is null or p_payment !~ '^[1-9][0-9]{0,29}$' or p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or p_updated is null or not isfinite(p_updated) or p_updated>now()+interval '5 minutes' then raise exception 'Estado inválido' using errcode='22023';end if;
 if a.provider_updated_at is not null and (p_updated<a.provider_updated_at or (p_updated=a.provider_updated_at and a.payment_status is distinct from p_status)) then return a.payment_status;end if;
 if a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and a.payment_status is distinct from p_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back')) then return a.payment_status;end if;
 update pitacco_private.mp_commercial_pix_intent set dispatch_state='recorded',payment_id=p_payment,payment_status=p_status,provider_updated_at=p_updated,approved_at=case when p_status='approved' then coalesce(approved_at,now()) else approved_at end where id=a.id;
 return p_status;
end $f$;
revoke all on function pitacco_private.mp_commercial_pix_reserve(uuid,uuid,integer,text),pitacco_private.mp_commercial_pix_claim(uuid),pitacco_private.mp_commercial_pix_record(uuid,uuid,text,integer,text,text,timestamptz) from public,anon,authenticated,service_role;
commit;
