-- Staged sandbox dispatch reservations. A lost response never frees a reservation.
begin;
create table if not exists pitacco_private.integration_dispatch_test_quote(
 id uuid primary key default gen_random_uuid(),
 account_id uuid not null references pitacco_private.integration_webhook_account(id) on delete restrict,
 test_order_id uuid not null,
 provider text not null check(provider='99entrega'),
 external_reference text not null check(external_reference ~ '^[A-Za-z0-9_-]{1,128}$'),
 estimate_reference text not null check(estimate_reference ~ '^[A-Za-z0-9_-]{1,128}$'),
 fee_cents bigint not null check(fee_cents>=0),
 expires_at timestamptz not null,
 request_fingerprint text not null check(request_fingerprint ~ '^[0-9a-f]{64}$'),
 unique(account_id,estimate_reference)
);
alter table pitacco_private.integration_dispatch_test_quote enable row level security;
revoke all on pitacco_private.integration_dispatch_test_quote from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_dispatch_test_reservation(
 id uuid primary key default gen_random_uuid(),
 quote_id uuid not null unique references pitacco_private.integration_dispatch_test_quote(id) on delete restrict,
 test_order_id uuid not null unique,
 account_id uuid not null references pitacco_private.integration_webhook_account(id) on delete restrict,
 external_reference text not null,
 confirmed_fee_cents bigint not null check(confirmed_fee_cents>=0),
 state text not null default 'reserved' check(state in ('reserved','sending','submitted','uncertain')),
 provider_reference text check(provider_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(account_id,external_reference)
);
alter table pitacco_private.integration_dispatch_test_reservation enable row level security;
revoke all on pitacco_private.integration_dispatch_test_reservation from public,anon,authenticated,service_role;
-- Only trusted server code may insert verified quotes or reserve dispatch after operator confirmation.
create or replace function public.pitacco_99entrega_dispatch_reserve(p_quote uuid,p_fee_cents bigint,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_dispatch_test_quote%rowtype; r pitacco_private.integration_dispatch_test_reservation%rowtype;
begin
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote for update;
 if not found or not exists(select 1 from pitacco_private.integration_webhook_account where id=q.account_id and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Cotação indisponível' using errcode='42501';end if;
 if q.expires_at<=now() or p_fee_cents is distinct from q.fee_cents or p_fingerprint is distinct from q.request_fingerprint then raise exception 'Cotação alterada ou vencida' using errcode='22023';end if;
 insert into pitacco_private.integration_dispatch_test_reservation(quote_id,test_order_id,account_id,external_reference,confirmed_fee_cents)
 values(q.id,q.test_order_id,q.account_id,q.external_reference,q.fee_cents)
 on conflict do nothing returning * into r;
 if not found then raise exception 'Solicitação já reservada; consulte o resultado anterior' using errcode='23505';end if;
 return jsonb_build_object('reservation',r.id,'state',r.state);
end $f$;
create or replace function public.pitacco_99entrega_dispatch_begin(p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_dispatch_test_reservation%rowtype; q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=p_reservation for update;
 if not found or r.state<>'reserved' then raise exception 'Envio já iniciado ou indisponível' using errcode='42501';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=r.quote_id;
 if q.expires_at<=now() or not exists(select 1 from pitacco_private.integration_webhook_account where id=r.account_id and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Cotação ou conta indisponível' using errcode='42501';end if;
 update pitacco_private.integration_dispatch_test_reservation set state='sending',updated_at=now() where id=r.id;
 return jsonb_build_object('reservation',r.id,'state','sending','accountId',r.account_id,'externalOrderId',r.external_reference,'estimateId',q.estimate_reference,'feeCents',r.confirmed_fee_cents,'fingerprint',q.request_fingerprint);
end $f$;
create or replace function public.pitacco_99entrega_dispatch_finish(p_reservation uuid,p_provider_reference text default null)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_dispatch_test_reservation%rowtype; next_state text;
begin
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=p_reservation for update;
 if not found or r.state<>'sending' then raise exception 'Envio indisponível' using errcode='42501';end if;
 next_state:=case when p_provider_reference is null then 'uncertain' else 'submitted' end;
 update pitacco_private.integration_dispatch_test_reservation set state=next_state,provider_reference=p_provider_reference,updated_at=now() where id=r.id;
 -- A successful response binds only the sandbox test delivery, never a real order.
 if next_state='submitted' then
  insert into pitacco_private.integration_99entrega_test_delivery(account_id,external_reference,provider_reference,environment_verified,status)
  values(r.account_id,r.external_reference,p_provider_reference,true,'finding');
 end if;
 return jsonb_build_object('state',next_state);
end $f$;
revoke all on function public.pitacco_99entrega_dispatch_reserve(uuid,bigint,text),public.pitacco_99entrega_dispatch_begin(uuid),public.pitacco_99entrega_dispatch_finish(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_dispatch_reserve(uuid,bigint,text),public.pitacco_99entrega_dispatch_begin(uuid),public.pitacco_99entrega_dispatch_finish(uuid,text) to service_role;
commit;
