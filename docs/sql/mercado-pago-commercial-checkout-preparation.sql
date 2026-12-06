-- Private checkout preparation. No merchant activation, no public RPC,
-- no external provider call. The default disabled flag must remain false
-- until an independently tested payment finalizer and refund path exist.
begin;
create table if not exists pitacco_private.mp_commercial_pix_release(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false
);
insert into pitacco_private.mp_commercial_pix_release(singleton) values(true) on conflict do nothing;
create table if not exists pitacco_private.mp_commercial_pix_store(
 store_id uuid primary key references public.stores(id) on delete cascade,
 enabled boolean not null default false
);
alter table pitacco_private.mp_commercial_pix_release enable row level security;
alter table pitacco_private.mp_commercial_pix_store enable row level security;
revoke all on pitacco_private.mp_commercial_pix_release,pitacco_private.mp_commercial_pix_store from public,anon,authenticated,service_role;
-- Renewal coordination only; the production worker is not enabled.
create table if not exists pitacco_private.mp_oauth_renewal_release(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false
);
insert into pitacco_private.mp_oauth_renewal_release(singleton) values(true) on conflict do nothing;
create table if not exists pitacco_private.mp_oauth_renewal_attempt(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete restrict,
 credential_revision bigint not null check(credential_revision>0),
 platform_revision bigint not null check(platform_revision>0),
 merchant_user_id text not null,
 state text not null default 'claimed' check(state in ('claimed','completed','review_required')),
 created_at timestamptz not null default now(),
 resolved_at timestamptz,
 unique(store_id,credential_revision)
);
alter table pitacco_private.mp_oauth_renewal_release enable row level security;
alter table pitacco_private.mp_oauth_renewal_attempt enable row level security;
revoke all on pitacco_private.mp_oauth_renewal_release,pitacco_private.mp_oauth_renewal_attempt from public,anon,authenticated,service_role;


create or replace function pitacco_private.mp_commercial_pix_eligible(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from pitacco_private.mp_commercial_pix_release where singleton and enabled)
 and not coalesce(pitacco_private.commercial_orders_blocked(p_store),true)
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c
  join pitacco_private.integration_credential_vault v on v.store_id=c.store_id and v.provider='mercado-pago' and v.environment='production' and v.revision=c.credential_revision and v.revoked_at is null
  join pitacco_private.integration_credential_vault p on p.store_id is null and p.provider='mercado-pago' and p.environment='production' and p.revision=c.platform_revision and p.revoked_at is null
  where c.store_id=p_store and c.expires_at>now()+interval '1 hour'
   and not exists(select 1 from pitacco_private.mp_oauth_renewal_attempt a where a.store_id=c.store_id and a.credential_revision=c.credential_revision and a.state in ('claimed','review_required')))
$f$;
revoke all on function pitacco_private.mp_commercial_pix_eligible(uuid) from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_commercial_pix_ready(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select pitacco_private.mp_commercial_pix_eligible(p_store)
 and exists(select 1 from pitacco_private.mp_commercial_pix_store where store_id=p_store and enabled)
$f$;
revoke all on function pitacco_private.mp_commercial_pix_ready(uuid) from public,anon,authenticated,service_role;

-- Recheck release and store eligibility when the reserved attempt is claimed.
-- This supersedes the ledger-only claim after the readiness function exists.
-- Permanently fence reservations that expired before dispatch.
alter table pitacco_private.mp_commercial_pix_intent add column if not exists abandoned_at timestamptz;
create or replace function pitacco_private.mp_commercial_pix_claim(p_intent uuid)
returns boolean language plpgsql security invoker set search_path='' as $f$
begin
 update pitacco_private.mp_commercial_pix_intent a set dispatch_state='claimed'
 where a.id=p_intent and pitacco_private.mp_commercial_pix_ready(a.store_id) and a.dispatch_state='reserved' and a.abandoned_at is null and a.expires_at>now()+interval '30 minutes'
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c where c.store_id=a.store_id and c.merchant_user_id=a.merchant_user_id and c.platform_revision=a.platform_revision and c.credential_revision=a.credential_revision and c.expires_at>now())
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id=a.store_id and v.revision=a.credential_revision and v.revoked_at is null)
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revision=a.platform_revision and v.revoked_at is null);
 return found;
end $f$;
revoke all on function pitacco_private.mp_commercial_pix_claim(uuid) from public,anon,authenticated,service_role;

-- Add a separate online payment method without placing it into the normal
-- PDV/public configuration arrays or altering manual Pix. Keep existing
-- checkout behavior for every other method.
alter table pitacco_private.mp_commercial_pix_intent add column if not exists checkout_payload jsonb;
create or replace function pitacco_private.checkout_channel_payment_allowed(p_store uuid,p_request uuid,p_payment text,p_public text[],p_pdv text[])
returns boolean language sql stable set search_path='' as $f$
 select case when p_payment='pix_mercado_pago' then
  (pitacco_private.mp_commercial_pix_ready(p_store) or exists(
   select 1 from pitacco_private.mp_commercial_pix_intent a
   where a.store_id=p_store and a.checkout_id=p_request and a.dispatch_state='recorded'
    and a.payment_status='approved' and a.approved_at is not null and a.payment_id is not null
    and a.checkout_payload is not null and a.order_id is null
  ))
  and not (auth.uid() is not null and public.is_store_manager(p_store) and current_setting('pitacco.pdv_checkout_scope',true) is not distinct from p_store::text||':'||p_request::text)
 else coalesce(p_payment=any(methods) or
 (p_payment in ('cartao_credito','cartao_debito') and 'cartao_entrega'=any(methods)),false) end
 from (select case when auth.uid() is not null and public.is_store_manager(p_store)
 and current_setting('pitacco.pdv_checkout_scope',true)=p_store::text||':'||p_request::text
 then coalesce(p_pdv,p_public) else p_public end methods) s
$f$;
revoke all on function pitacco_private.checkout_channel_payment_allowed(uuid,uuid,text,text[],text[]) from public,anon,authenticated,service_role;

-- Store the validated request privately for eventual server-side finalization.
-- No CPF, payer email, credentials or browser-visible token is stored here.

create or replace function pitacco_private.mp_commercial_checkout_prepare(
 p_slug text,p_request uuid,p_customer text,p_phone text,p_address text,p_items jsonb,
 p_fulfillment text,p_notes text,p_expected_cents integer,p_quote uuid default null,
 p_scheduled_for timestamptz default null,p_key text default '',p_coupon text default '',
 p_reward text default '',p_price_revision bigint default null,p_use_loyalty boolean default false)
returns jsonb language plpgsql security invoker set search_path='' as $f$
declare s uuid; a pitacco_private.mp_commercial_pix_intent%rowtype; payload jsonb; detail text; calculated jsonb; intent uuid; result jsonb;
begin
 select store_id into s from public.public_menu_settings where slug=p_slug and enabled;
 if s is not null then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||s::text,0));end if;
 if s is null or p_request is null or p_expected_cents is null or p_expected_cents not between 1 and 1000000 or not pitacco_private.mp_commercial_pix_ready(s) then raise exception 'Pix online indisponível' using errcode='42501';end if;
 if p_use_loyalty is null or (not p_use_loyalty and (coalesce(p_coupon,'')<>'' or coalesce(p_reward,'')<>'' or coalesce(p_key,'')<>'')) then raise exception 'Benefícios inválidos' using errcode='22023';end if;
 payload:=jsonb_build_object('slug',p_slug,'request',p_request,'customer',p_customer,'phone',p_phone,'address',p_address,'items',p_items,'fulfillment',p_fulfillment,'notes',p_notes,'expected_cents',p_expected_cents,'quote',p_quote,'scheduled_for',p_scheduled_for,'key',p_key,'coupon',p_coupon,'reward',p_reward,'price_revision',p_price_revision,'use_loyalty',p_use_loyalty);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||s::text||':'||p_request::text,0));
 select * into a from pitacco_private.mp_commercial_pix_intent where store_id=s and checkout_id=p_request;
 if found then
  if a.abandoned_at is not null then raise exception 'Reserva encerrada' using errcode='42501';end if;
  if a.checkout_payload is distinct from payload or a.amount_cents<>p_expected_cents then raise exception 'Checkout divergente' using errcode='22023';end if;
  return jsonb_build_object('intent_id',a.id,'amount_cents',a.amount_cents,'expires_at',a.expires_at);
 end if;
 if exists(select 1 from public.public_checkouts where store_id=s and request_id=p_request) then raise exception 'Pedido já registrado' using errcode='22023';end if;
 -- This subtransaction must abort at the commercial order trigger, before
 -- any order, print, commission, stock movement or coupon can be committed.
 begin
  if p_price_revision is not null then
   result:=public.pitacco_confirm_priced_public_checkout(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,'pix_mercado_pago',p_notes,p_expected_cents::bigint,p_price_revision,p_key,p_coupon,p_reward,p_quote,p_scheduled_for,p_use_loyalty);
  elsif p_use_loyalty then
   result:=public.pitacco_loyalty_checkout(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,'pix_mercado_pago',p_notes,coalesce(p_key,''),coalesce(p_coupon,''),coalesce(p_reward,''),p_quote,p_scheduled_for,null);
  elsif p_fulfillment='delivery' then
   result:=public.pitacco_checkout_quoted_delivery(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,'pix_mercado_pago',p_notes,p_quote,p_scheduled_for);
  elsif p_scheduled_for is not null then
   result:=public.pitacco_checkout_scheduled_order(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,'pix_mercado_pago',p_notes,p_scheduled_for);
  else
   result:=public.checkout_public_order(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,'pix_mercado_pago',p_notes);
  end if;
  raise exception 'Checkout não interrompido pelo bloqueio Pix' using errcode='PMP02';
 exception when sqlstate 'PMP01' then
  get stacked diagnostics detail=PG_EXCEPTION_DETAIL;
  calculated:=detail::jsonb;
 end;
 if (calculated->>'amount_cents')::integer is distinct from p_expected_cents then raise exception 'Total atualizado. Confira o valor do pedido.' using errcode='22023';end if;
 intent:=pitacco_private.mp_commercial_pix_reserve(s,p_request,p_expected_cents,calculated->>'checkout_fingerprint');
 update pitacco_private.mp_commercial_pix_intent set checkout_payload=payload where id=intent and checkout_payload is null returning * into a;
 if not found then raise exception 'Reserva não confirmada';end if;
 return jsonb_build_object('intent_id',a.id,'amount_cents',a.amount_cents,'expires_at',a.expires_at);
end $f$;
revoke all on function pitacco_private.mp_commercial_checkout_prepare(text,uuid,text,text,text,jsonb,text,text,integer,uuid,timestamptz,text,text,text,bigint,boolean) from public,anon,authenticated,service_role;


-- Trusted backend only. Scope is bound to the exact prepared checkout.
-- A create claim is committed before an external request; recovery never claims.
create or replace function public.pitacco_mp_commercial_dispatch_scope(p_store uuid,p_checkout uuid,p_intent uuid,p_claim boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 if p_claim then perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||p_store::text,0));end if;
 select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent and store_id=p_store and checkout_id=p_checkout and checkout_payload is not null for update;
 if not found or p_claim is null then raise exception 'Checkout indisponível' using errcode='42501';end if;
 if p_claim then
  if not pitacco_private.mp_commercial_pix_claim(a.id) then return null;end if;
  select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent;
 elsif a.dispatch_state not in ('claimed','unknown','recorded') then return null;
 end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=a.store_id and merchant_user_id=a.merchant_user_id and expires_at>now();
 if not found or (p_claim and (c.credential_revision<>a.credential_revision or c.platform_revision<>a.platform_revision)) then raise exception 'Conta indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=a.store_id and revision=c.credential_revision and revoked_at is null;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Credencial indisponível' using errcode='42501';end if;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'checkout_id',a.checkout_id,'store_id',a.store_id,'merchant_user_id',a.merchant_user_id,'amount_cents',a.amount_cents,'currency','BRL','authorized',true,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'expires_at',a.expires_at),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;

create or replace function public.pitacco_mp_commercial_dispatch_record(p_store uuid,p_checkout uuid,p_intent uuid,p_merchant text,p_amount integer,p_payment text,p_status text,p_updated timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare status text;
begin
 if not exists(select 1 from pitacco_private.mp_commercial_pix_intent where id=p_intent and store_id=p_store and checkout_id=p_checkout and checkout_payload is not null) then raise exception 'Checkout indisponível' using errcode='42501';end if;
 status:=pitacco_private.mp_commercial_pix_record(p_intent,p_store,p_merchant,p_amount,p_payment,p_status,p_updated);
 return jsonb_build_object('payment_id',p_payment,'payment_status',status);
end $f$;
revoke all on function public.pitacco_mp_commercial_dispatch_scope(uuid,uuid,uuid,boolean),public.pitacco_mp_commercial_dispatch_record(uuid,uuid,uuid,text,integer,text,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_dispatch_scope(uuid,uuid,uuid,boolean),public.pitacco_mp_commercial_dispatch_record(uuid,uuid,uuid,text,integer,text,text,timestamptz) to service_role;


-- Checkout ownership uses a separate random 256-bit bearer capability, never
-- a phone number or a public request ID. Store only its SHA-256 digest.
alter table pitacco_private.mp_commercial_pix_intent add column if not exists client_capability_hash text check(client_capability_hash ~ '^[0-9a-f]{64}$');
create or replace function public.pitacco_mp_commercial_prepare_bound(
 p_capability text,p_slug text,p_request uuid,p_customer text,p_phone text,p_address text,p_items jsonb,
 p_fulfillment text,p_notes text,p_expected_cents integer,p_quote uuid default null,
 p_scheduled_for timestamptz default null,p_key text default '',p_coupon text default '',
 p_reward text default '',p_price_revision bigint default null,p_use_loyalty boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s uuid; a pitacco_private.mp_commercial_pix_intent%rowtype; digest text; result jsonb; i uuid;
begin
 if p_capability is null or p_capability !~ '^[0-9a-f]{64}$' or p_request is null then raise exception 'Checkout indisponível' using errcode='42501';end if;
 select store_id into s from public.public_menu_settings where slug=p_slug and enabled;
 if s is null then raise exception 'Checkout indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||s::text,0));
 digest:=encode(sha256(convert_to(p_capability,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||s::text||':'||p_request::text,0));
 select * into a from pitacco_private.mp_commercial_pix_intent where store_id=s and checkout_id=p_request;
 if found and a.client_capability_hash is distinct from digest then raise exception 'Checkout indisponível' using errcode='42501';end if;
 result:=pitacco_private.mp_commercial_checkout_prepare(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,p_notes,p_expected_cents,p_quote,p_scheduled_for,p_key,p_coupon,p_reward,p_price_revision,p_use_loyalty);
 i:=(result->>'intent_id')::uuid;
 update pitacco_private.mp_commercial_pix_intent set client_capability_hash=digest where id=i and client_capability_hash is null;
 return result||jsonb_build_object('store_id',s,'checkout_id',p_request);
end $f$;
revoke all on function public.pitacco_mp_commercial_prepare_bound(text,text,uuid,text,text,text,jsonb,text,text,integer,uuid,timestamptz,text,text,text,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_prepare_bound(text,text,uuid,text,text,text,jsonb,text,text,integer,uuid,timestamptz,text,text,text,bigint,boolean) to service_role;


-- Public storefront receives a single boolean, never the merchant account or vault.
create or replace function public.pitacco_mp_commercial_public_available(p_slug text)
returns boolean language sql stable security definer set search_path='' as $f$
 select exists(select 1 from public.public_menu_settings m where m.slug=p_slug and m.enabled and pitacco_private.mp_commercial_pix_ready(m.store_id))
$f$;
create or replace function public.pitacco_mp_commercial_store_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('available',pitacco_private.mp_commercial_pix_eligible(p_store),'enabled',exists(select 1 from pitacco_private.mp_commercial_pix_store where store_id=p_store and enabled),'active',pitacco_private.mp_commercial_pix_ready(p_store));
end $f$;
create or replace function public.pitacco_mp_commercial_store_set(p_store uuid,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 perform public.pitacco_mp_commercial_store_status(p_store);
 if p_enabled is null or (p_enabled and not pitacco_private.mp_commercial_pix_eligible(p_store)) then raise exception 'Pix online indisponível' using errcode='42501';end if;
 insert into pitacco_private.mp_commercial_pix_store(store_id,enabled) values(p_store,p_enabled) on conflict(store_id) do update set enabled=excluded.enabled;
 return public.pitacco_mp_commercial_store_status(p_store);
end $f$;
revoke all on function public.pitacco_mp_commercial_public_available(text),public.pitacco_mp_commercial_store_status(uuid),public.pitacco_mp_commercial_store_set(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_public_available(text) to anon,authenticated;
grant execute on function public.pitacco_mp_commercial_store_status(uuid),public.pitacco_mp_commercial_store_set(uuid,boolean) to authenticated;


-- A durable single claim per revision. Exclude the legacy pilot until its
-- historical payment recovery is compatible with rotation. No secrets returned.
create or replace function public.pitacco_mp_oauth_renewal_claim(p_store uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; a uuid;
begin
 if not exists(select 1 from pitacco_private.mp_oauth_renewal_release where singleton and enabled) then return null;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||p_store::text,0));
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and credential_revision=p_revision for update;
 if not found or c.expires_at<=now() or c.expires_at>now()+interval '7 days' then return null;end if;
 if exists(select 1 from pitacco_private.mp_production_pilot where store_id=p_store)
 or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null)
 or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null)
 or exists(select 1 from pitacco_private.mp_commercial_pix_intent where store_id=p_store and dispatch_state in ('reserved','claimed','unknown') and abandoned_at is null and expires_at>now()) then return null;end if;
 insert into pitacco_private.mp_oauth_renewal_attempt(store_id,credential_revision,platform_revision,merchant_user_id)
 values(p_store,c.credential_revision,c.platform_revision,c.merchant_user_id)
 on conflict(store_id,credential_revision) do nothing returning id into a;
 if a is null then return null;end if;
 return jsonb_build_object('claim_id',a,'store_id',p_store,'credential_revision',c.credential_revision,'platform_revision',c.platform_revision,'expires_at',c.expires_at);
end $f$;
revoke all on function public.pitacco_mp_oauth_renewal_claim(uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_oauth_renewal_claim(uuid,bigint) to service_role;


-- Permit revision rotation without changing the immutable merchant identity.
alter table pitacco_private.mp_production_oauth_connection drop constraint if exists mp_production_oauth_connection_credential_revision_check;
alter table pitacco_private.mp_production_oauth_connection add constraint mp_production_oauth_connection_credential_revision_check check(credential_revision>0);

alter table pitacco_private.mp_oauth_renewal_attempt add column if not exists dispatched_at timestamptz;

-- Atomic publication of an already verified encrypted envelope. Only the
-- internal service may call this after an exclusive renewal claim.
create or replace function public.pitacco_mp_oauth_renewal_commit(p_claim uuid,p_store uuid,p_revision bigint,p_merchant text,p_expires_at timestamptz,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_oauth_renewal_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype;
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||p_store::text,0));
 select * into a from pitacco_private.mp_oauth_renewal_attempt where id=p_claim and store_id=p_store and credential_revision=p_revision and merchant_user_id=p_merchant for update;
 if not found then raise exception 'Renovação indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and merchant_user_id=p_merchant for update;
 if not found or c.platform_revision<>a.platform_revision then raise exception 'Conexão divergente' using errcode='42501';end if;
 if a.state='completed' and c.credential_revision=p_revision+1 and c.expires_at=p_expires_at then return jsonb_build_object('completed',true,'revision',c.credential_revision);end if;
 if a.state<>'claimed' or a.dispatched_at is null or c.credential_revision<>p_revision or p_expires_at is null or p_expires_at<=c.expires_at or p_expires_at>now()+interval '366 days' or not isfinite(p_expires_at) then raise exception 'Renovação inválida' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Plataforma alterada' using errcode='42501';end if;
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext)
 values('mercado-pago','production',p_store,p_revision+1,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.integration_credential_vault set revoked_at=now() where provider='mercado-pago' and environment='production' and store_id=p_store and revision=p_revision and revoked_at is null;
 if not found then raise exception 'Revisão anterior indisponível' using errcode='42501';end if;
 update pitacco_private.mp_production_oauth_connection set credential_revision=p_revision+1,expires_at=p_expires_at where store_id=p_store and credential_revision=p_revision;
 update pitacco_private.mp_oauth_renewal_attempt set state='completed',resolved_at=now() where id=p_claim;
 return jsonb_build_object('completed',true,'revision',p_revision+1);
end $f$;
revoke all on function public.pitacco_mp_oauth_renewal_commit(uuid,uuid,bigint,text,timestamptz,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_oauth_renewal_commit(uuid,uuid,bigint,text,timestamptz,text,text,text) to service_role;


-- Scheduler discovery returns only store identifiers and current revision.
create or replace function public.pitacco_mp_oauth_renewal_due(p_limit integer default 20)
returns jsonb language sql stable security definer set search_path='' as $f$
 select coalesce(jsonb_agg(to_jsonb(q) order by q.expires_at),'[]'::jsonb) from (
  select c.store_id,c.credential_revision,c.expires_at
  from pitacco_private.mp_production_oauth_connection c
  where exists(select 1 from pitacco_private.mp_oauth_renewal_release where singleton and enabled)
   and c.expires_at>now() and c.expires_at<=now()+interval '7 days'
   and not exists(select 1 from pitacco_private.mp_production_pilot p where p.store_id=c.store_id)
   and not exists(select 1 from pitacco_private.mp_oauth_renewal_attempt a where a.store_id=c.store_id and a.credential_revision=c.credential_revision)
   and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id=c.store_id and v.revision=c.credential_revision and v.revoked_at is null)
   and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revision=c.platform_revision and v.revoked_at is null)
   and not exists(select 1 from pitacco_private.mp_commercial_pix_intent i where i.store_id=c.store_id and i.dispatch_state in ('reserved','claimed','unknown') and abandoned_at is null and i.expires_at>now())
  order by c.expires_at,c.store_id limit greatest(1,least(coalesce(p_limit,20),50))
 ) q
$f$;

-- Mark the attempt before any external token exchange. Never hand out a
-- second dispatch authorization, even if a previous response was lost.
create or replace function public.pitacco_mp_oauth_renewal_scope(p_claim uuid,p_store uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_oauth_renewal_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype; p pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||p_store::text,0));
 if not exists(select 1 from pitacco_private.mp_oauth_renewal_release where singleton and enabled) then return null;end if;
 select * into a from pitacco_private.mp_oauth_renewal_attempt where id=p_claim and store_id=p_store and credential_revision=p_revision and state='claimed' and dispatched_at is null for update;
 if not found then return null;end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and credential_revision=p_revision and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and expires_at>now() for update;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null;
 if not found then return null;end if;
 select * into p from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null;
 if not found then return null;end if;
 update pitacco_private.mp_oauth_renewal_attempt set dispatched_at=now() where id=p_claim;
 return jsonb_build_object('claim_id',a.id,'store_id',a.store_id,'merchant_user_id',a.merchant_user_id,'expires_at',c.expires_at,
 'merchant',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),
 'platform',jsonb_build_object('version',1,'revision',p.revision,'key_id',p.key_id,'iv',p.iv,'ciphertext',p.ciphertext));
end $f$;
create or replace function public.pitacco_mp_oauth_renewal_review(p_claim uuid,p_store uuid,p_revision bigint)
returns boolean language plpgsql security definer set search_path='' as $f$
begin
 update pitacco_private.mp_oauth_renewal_attempt set state='review_required',resolved_at=now()
 where id=p_claim and store_id=p_store and credential_revision=p_revision and state='claimed';
 return found;
end $f$;
revoke all on function public.pitacco_mp_oauth_renewal_due(integer),public.pitacco_mp_oauth_renewal_scope(uuid,uuid,bigint),public.pitacco_mp_oauth_renewal_review(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_oauth_renewal_due(integer),public.pitacco_mp_oauth_renewal_scope(uuid,uuid,bigint),public.pitacco_mp_oauth_renewal_review(uuid,uuid,bigint) to service_role;

commit;
