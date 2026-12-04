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
alter table pitacco_private.integration_dispatch_test_reservation
 add column if not exists actor_id uuid,
 add column if not exists actor_session uuid;
-- Bind the original global 99Entrega sandbox pilot account to a specific
-- credential revision only after independent provider sandbox confirmation.
-- An OAuth token or a signed webhook alone never sets this attestation.
alter table pitacco_private.integration_webhook_account
 add column if not exists sandbox_credential_revision bigint check(sandbox_credential_revision>0),
 add column if not exists sandbox_credential_verified_at timestamptz;
alter table pitacco_private.integration_dispatch_test_quote
 add column if not exists credential_revision bigint check(credential_revision>0),
 add column if not exists quoted_at timestamptz;
create or replace function public.pitacco_99entrega_bound_sandbox_credential(p_account uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare v pitacco_private.integration_credential_vault%rowtype;
begin
 if p_revision is null or p_revision<1 then return null;end if;
 perform 1 from pitacco_private.integration_webhook_account a where a.id=p_account and a.provider='99entrega' and a.environment='sandbox' and a.store_id is null and a.enabled and a.verified_at is not null and a.sandbox_credential_revision=p_revision and a.sandbox_credential_verified_at is not null and a.sandbox_credential_verified_at<=clock_timestamp() for share;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.provider='99entrega' and a.environment='sandbox' and a.store_id is null and a.revision=p_revision and a.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.provider=a.provider and n.environment=a.environment and n.store_id is null and n.revision>a.revision) for share;
 if not found then return null;end if;
 return jsonb_build_object('accountId',p_account,'provider','99entrega','environment','sandbox','environmentVerified',true,'storeId',null,'revision',v.revision,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_99entrega_bound_sandbox_credential(uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_bound_sandbox_credential(uuid,bigint) to service_role;
create or replace function pitacco_private.integration_99entrega_quote_credential(p_quote uuid)
returns bigint language plpgsql set search_path='' as $f$
declare q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote;
 if not found or q.credential_revision is null or public.pitacco_99entrega_bound_sandbox_credential(q.account_id,q.credential_revision) is null then return null;end if;
 return q.credential_revision;
end $f$;
revoke all on function pitacco_private.integration_99entrega_quote_credential(uuid) from public,anon,authenticated,service_role;
-- Independently provisioned per-store webhook accounts. No OAuth success alone
-- or browser action can set the verified account/credential attestation.
create or replace function public.pitacco_99entrega_webhook_context(p_account uuid,p_store uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.integration_webhook_account%rowtype;
begin
 select * into a from pitacco_private.integration_webhook_account x where x.id=p_account and x.provider='99entrega' and x.environment='sandbox' and x.store_id is not distinct from p_store and x.enabled and x.verified_at is not null and x.verified_at<=clock_timestamp() for share;
 if not found then return null;end if;
 if p_store is null then
  if p_revision is not null then return null;end if;
 else
  if p_revision is null or p_revision<1 or a.sandbox_credential_revision is distinct from p_revision or a.sandbox_credential_verified_at is null or a.sandbox_credential_verified_at>clock_timestamp() then return null;end if;
  perform 1 from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id=p_store and v.revision=p_revision and v.revoked_at is null and not exists(select 1 from pitacco_private.integration_credential_vault n where n.provider=v.provider and n.environment=v.environment and n.store_id=v.store_id and n.revision>v.revision) for share;
  if not found then return null;end if;
 end if;
 return jsonb_build_object('account_id',a.id,'store_id',a.store_id,'credential_revision',p_revision,'environment','sandbox','encoding',a.signature_encoding);
end $f$;
revoke all on function public.pitacco_99entrega_webhook_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_webhook_context(uuid,uuid,bigint) to service_role;
-- Recheck the exact store, encoding and credential revision in the durable
-- receipt transaction. No business state mutation or new event ledger.
create or replace function public.pitacco_99entrega_scoped_inbox_record(p_account uuid,p_store uuid,p_revision bigint,p_encoding text,p_event_id text,p_event_type text,p_timestamp bigint,p_order text,p_replacement text,p_external text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;
begin
 j:=public.pitacco_99entrega_webhook_context(p_account,p_store,p_revision);
 if j is null or j->>'encoding' is distinct from p_encoding then raise exception 'Conta de webhook indisponível' using errcode='42501';end if;
 return public.pitacco_99entrega_inbox_record(p_account,p_event_id,p_event_type,p_timestamp,p_order,p_replacement,p_external);
end $f$;
revoke all on function public.pitacco_99entrega_scoped_inbox_record(uuid,uuid,bigint,text,text,text,bigint,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_scoped_inbox_record(uuid,uuid,bigint,text,text,text,bigint,text,text,text) to service_role;
create or replace function public.pitacco_owner_99entrega_store_webhook_status(p_store uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a record;j jsonb;n integer:=0;account uuid;
begin
 if p_store is null or auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 for a in select id,sandbox_credential_revision from pitacco_private.integration_webhook_account where provider='99entrega' and environment='sandbox' and store_id=p_store loop
  j:=public.pitacco_99entrega_webhook_context(a.id,p_store,a.sandbox_credential_revision);
  if j is not null then n:=n+1;account:=a.id;end if;
 end loop;
 return jsonb_build_object('store_id',p_store,'account_bound',n=1,'receiver_id',case when n=1 then account end,'received_24h',(select count(*) from pitacco_private.integration_webhook_inbox i join pitacco_private.integration_webhook_account wa on wa.id=i.account_id where wa.provider='99entrega' and wa.environment='sandbox' and wa.store_id=p_store and i.received_at>=now()-interval '24 hours'));
end $f$;
revoke all on function public.pitacco_owner_99entrega_store_webhook_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_store_webhook_status(uuid) to authenticated;
-- Store credential resolution does not grant dispatch. Keep the original global
-- credential resolver and reservation authorization isolated from this scope.
create or replace function public.pitacco_99entrega_store_bound_sandbox_credential(p_account uuid,p_store uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare v pitacco_private.integration_credential_vault%rowtype;
begin
 if p_store is null or p_revision is null or p_revision<1 or public.pitacco_99entrega_webhook_context(p_account,p_store,p_revision) is null then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.provider='99entrega' and a.environment='sandbox' and a.store_id=p_store and a.revision=p_revision and a.revoked_at is null for share;
 if not found then return null;end if;
 return jsonb_build_object('accountId',p_account,'provider','99entrega','environment','sandbox','environmentVerified',true,'storeId',p_store,'revision',v.revision,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_99entrega_store_bound_sandbox_credential(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_bound_sandbox_credential(uuid,uuid,bigint) to service_role;
create or replace function public.pitacco_owner_99entrega_store_quote_authorize(p_store uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a record;j jsonb;n integer:=0;
begin
 if p_store is null or auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 for a in select id,sandbox_credential_revision from pitacco_private.integration_webhook_account where provider='99entrega' and environment='sandbox' and store_id=p_store loop
  if public.pitacco_99entrega_store_bound_sandbox_credential(a.id,p_store,a.sandbox_credential_revision) is not null then
   n:=n+1;j:=jsonb_build_object('authorized',true,'accountId',a.id,'credentialRevision',a.sandbox_credential_revision,'environment','sandbox','storeId',p_store,'actorId',auth.uid(),'sessionId',auth.jwt()->>'session_id');
  end if;
 end loop;
 if n<>1 then return jsonb_build_object('authorized',false);end if;
 return j;
end $f$;
revoke all on function public.pitacco_owner_99entrega_store_quote_authorize(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_store_quote_authorize(uuid) to authenticated;
-- Resolve the one independently attested global pilot account. Do not choose
-- arbitrarily when multiple accounts are configured; no browser account input.
create or replace function public.pitacco_owner_99entrega_quote_authorize()
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a record;n integer:=0;j jsonb;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 for a in select id,sandbox_credential_revision from pitacco_private.integration_webhook_account where provider='99entrega' and environment='sandbox' and store_id is null and enabled and verified_at is not null and sandbox_credential_revision is not null loop
  if public.pitacco_99entrega_bound_sandbox_credential(a.id,a.sandbox_credential_revision) is not null then
   n:=n+1;j:=jsonb_build_object('authorized',true,'accountId',a.id,'credentialRevision',a.sandbox_credential_revision,'environment','sandbox');
  end if;
 end loop;
 if n<>1 then return jsonb_build_object('authorized',false);end if;
 return j;
end $f$;
revoke all on function public.pitacco_owner_99entrega_quote_authorize() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_quote_authorize() to authenticated;
-- Persist a real response from the trusted quotation worker, not a browser.
-- Synthetic UUIDs must not reference any actual sale.
create or replace function pitacco_private.integration_99entrega_record_quote(p_store uuid,p_account uuid,p_revision bigint,p_test_order uuid,p_external text,p_estimate text,p_fee bigint,p_quoted timestamptz,p_expires timestamptz,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 if (p_store is null and public.pitacco_99entrega_bound_sandbox_credential(p_account,p_revision) is null) or (p_store is not null and public.pitacco_99entrega_store_bound_sandbox_credential(p_account,p_store,p_revision) is null) then raise exception 'Conta de teste sem vínculo confirmado' using errcode='42501';end if;
 if p_test_order is null or exists(select 1 from public.orders where id=p_test_order) or p_external is distinct from ('pitacco-test-'||p_test_order::text) or p_fee is null or p_fee<0 or p_quoted is null or p_expires is null or p_quoted>clock_timestamp()+interval '1 minute' or p_expires<=clock_timestamp() or p_expires<=p_quoted or p_expires>p_quoted+interval '24 hours' then raise exception 'Cenário sintético inválido' using errcode='22023';end if;
 perform pg_advisory_xact_lock(992026,2);
 if exists(select 1 from pitacco_private.integration_dispatch_test_reservation where test_order_id=p_test_order) then raise exception 'Cenário já reservado' using errcode='23505';end if;
 insert into pitacco_private.integration_dispatch_test_quote(account_id,test_order_id,provider,external_reference,estimate_reference,fee_cents,expires_at,request_fingerprint,credential_revision,quoted_at)
 values(p_account,p_test_order,'99entrega',p_external,p_estimate,p_fee,p_expires,p_fingerprint,p_revision,p_quoted)
 on conflict(account_id,estimate_reference) do nothing returning * into q;
 if not found then raise exception 'Cotação já registrada' using errcode='23505';end if;
 return jsonb_build_object('quoteId',q.id,'feeCents',q.fee_cents,'credentialRevision',q.credential_revision,'environment','sandbox')||case when p_store is null then '{}'::jsonb else jsonb_build_object('storeId',p_store) end;
end $f$;
revoke all on function pitacco_private.integration_99entrega_record_quote(uuid,uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_quote_record(p_account uuid,p_revision bigint,p_test_order uuid,p_external text,p_estimate text,p_fee bigint,p_quoted timestamptz,p_expires timestamptz,p_fingerprint text)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_record_quote(null,p_account,p_revision,p_test_order,p_external,p_estimate,p_fee,p_quoted,p_expires,p_fingerprint)
$f$;
revoke all on function public.pitacco_99entrega_test_quote_record(uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_test_quote_record(uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text) to service_role;
create or replace function public.pitacco_99entrega_store_quote_record(p_store uuid,p_actor uuid,p_session uuid,p_account uuid,p_revision bigint,p_test_order uuid,p_external text,p_estimate text,p_fee bigint,p_quoted timestamptz,p_expires timestamptz,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return pitacco_private.integration_99entrega_record_quote(p_store,p_account,p_revision,p_test_order,p_external,p_estimate,p_fee,p_quoted,p_expires,p_fingerprint);
end $f$;
revoke all on function public.pitacco_99entrega_store_quote_record(uuid,uuid,uuid,uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_quote_record(uuid,uuid,uuid,uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text) to service_role;
-- Only trusted server code may insert verified quotes or reserve dispatch after operator confirmation.
create or replace function pitacco_private.integration_99entrega_dispatch_reserve_scoped(p_store uuid,p_quote uuid,p_fee_cents bigint,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_dispatch_test_quote%rowtype; r pitacco_private.integration_dispatch_test_reservation%rowtype;
begin
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote for update;
 if not found or not exists(select 1 from pitacco_private.integration_webhook_account where id=q.account_id and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Cotação indisponível' using errcode='42501';end if;
 if (p_store is null and pitacco_private.integration_99entrega_quote_credential(q.id) is null) or (p_store is not null and public.pitacco_99entrega_store_bound_sandbox_credential(q.account_id,p_store,q.credential_revision) is null) then raise exception 'Credencial de teste não vinculada' using errcode='42501';end if;
 if q.expires_at<=now() or p_fee_cents is distinct from q.fee_cents or p_fingerprint is distinct from q.request_fingerprint then raise exception 'Cotação alterada ou vencida' using errcode='22023';end if;
 insert into pitacco_private.integration_dispatch_test_reservation(quote_id,test_order_id,account_id,external_reference,confirmed_fee_cents)
 values(q.id,q.test_order_id,q.account_id,q.external_reference,q.fee_cents)
 on conflict do nothing returning * into r;
 if not found then raise exception 'Solicitação já reservada; consulte o resultado anterior' using errcode='23505';end if;
 return jsonb_build_object('reservation',r.id,'state',r.state);
end $f$;
revoke all on function pitacco_private.integration_99entrega_dispatch_reserve_scoped(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_dispatch_reserve(p_quote uuid,p_fee_cents bigint,p_fingerprint text)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_dispatch_reserve_scoped(null,p_quote,p_fee_cents,p_fingerprint)
$f$;
create or replace function pitacco_private.integration_99entrega_dispatch_begin_scoped(p_store uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_dispatch_test_reservation%rowtype; q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=p_reservation for update;
 if not found or r.state<>'reserved' then raise exception 'Envio já iniciado ou indisponível' using errcode='42501';end if;
 if (p_store is not null and (r.actor_id is null or r.actor_session is null or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,r.actor_id,r.actor_session::text),false))) or (p_store is null and r.actor_id is not null and (r.actor_session is null or not pitacco_private.integration_vault_owner_allowed(r.actor_id,r.actor_session::text))) then raise exception 'Sessão indisponível' using errcode='42501';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=r.quote_id;
 if not found or q.account_id is distinct from r.account_id or q.test_order_id is distinct from r.test_order_id or q.external_reference is distinct from r.external_reference or q.fee_cents is distinct from r.confirmed_fee_cents or (p_store is null and pitacco_private.integration_99entrega_quote_credential(q.id) is null) or (p_store is not null and (q.quoted_at is null or q.external_reference is distinct from 'pitacco-test-'||q.test_order_id::text or exists(select 1 from public.orders o where o.id=q.test_order_id) or public.pitacco_99entrega_store_bound_sandbox_credential(q.account_id,p_store,q.credential_revision) is null)) then raise exception 'Credencial de teste alterada' using errcode='42501';end if;
 if q.expires_at<=now() or not exists(select 1 from pitacco_private.integration_webhook_account where id=r.account_id and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Cotação ou conta indisponível' using errcode='42501';end if;
 update pitacco_private.integration_dispatch_test_reservation set state='sending',updated_at=now() where id=r.id;
 return jsonb_build_object('reservation',r.id,'state','sending','accountId',r.account_id,'externalOrderId',r.external_reference,'estimateId',q.estimate_reference,'feeCents',r.confirmed_fee_cents,'fingerprint',q.request_fingerprint,'credentialRevision',q.credential_revision)||case when p_store is null then '{}'::jsonb else jsonb_build_object('storeId',p_store) end;
end $f$;
revoke all on function pitacco_private.integration_99entrega_dispatch_begin_scoped(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_dispatch_begin(p_reservation uuid)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_dispatch_begin_scoped(null,p_reservation)
$f$;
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
-- Owner's explicit reservation and send authorization for the existing
-- global pilot. Legacy quotes are historical only in this portal.
create or replace function public.pitacco_owner_99entrega_reserve(p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;j jsonb;
begin
 a:=public.pitacco_owner_99entrega_quote_authorize();
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_fee is null or p_fee<0 then raise exception 'Confirme o valor' using errcode='22023';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id) for update;
 if not found then raise exception 'Cenário indisponível' using errcode='42501';end if;
 j:=public.pitacco_99entrega_dispatch_reserve(q.id,p_fee,q.request_fingerprint);
 update pitacco_private.integration_dispatch_test_reservation set actor_id=auth.uid(),actor_session=(auth.jwt()->>'session_id')::uuid where id=(j->>'reservation')::uuid;
 return jsonb_build_object('scenario_id',q.id,'environment','sandbox','state','reserved','fee_cents',q.fee_cents,'provider_called',false);
end $f$;
create or replace function public.pitacco_owner_99entrega_send_authorize(p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;
begin
 a:=public.pitacco_owner_99entrega_quote_authorize();
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_fee is null or p_fee<0 then raise exception 'Confirme o valor' using errcode='22023';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and expires_at>clock_timestamp() and fee_cents=p_fee and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where quote_id=q.id and account_id=q.account_id and test_order_id=q.test_order_id and external_reference=q.external_reference and confirmed_fee_cents=p_fee and state='reserved' and actor_id=auth.uid() and actor_session::text=auth.jwt()->>'session_id';
 if not found then raise exception 'Reserva indisponível' using errcode='42501';end if;
 return jsonb_build_object('authorized',true,'scenario_id',q.id,'reservation_id',r.id,'accountId',q.account_id,'credentialRevision',q.credential_revision,'environment','sandbox','fee_cents',q.fee_cents);
end $f$;
revoke all on function public.pitacco_owner_99entrega_reserve(uuid,bigint,boolean),public.pitacco_owner_99entrega_send_authorize(uuid,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_reserve(uuid,bigint,boolean),public.pitacco_owner_99entrega_send_authorize(uuid,bigint,boolean) to authenticated;
-- Trusted worker reads only the original reserved synthetic payload binding.
create or replace function pitacco_private.integration_99entrega_portal_dispatch_context_scoped(p_store uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_dispatch_test_reservation%rowtype;q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=p_reservation and state='reserved' and actor_id is not null and actor_session is not null;
 if not found or (p_store is null and not pitacco_private.integration_vault_owner_allowed(r.actor_id,r.actor_session::text)) or (p_store is not null and not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,r.actor_id,r.actor_session::text),false)) then return null;end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=r.quote_id and account_id=r.account_id and test_order_id=r.test_order_id and external_reference=r.external_reference and fee_cents=r.confirmed_fee_cents and quoted_at is not null and expires_at>clock_timestamp() and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found or (p_store is null and pitacco_private.integration_99entrega_quote_credential(q.id) is null) or (p_store is not null and public.pitacco_99entrega_store_bound_sandbox_credential(q.account_id,p_store,q.credential_revision) is null) then return null;end if;
 return jsonb_build_object('scenario_id',q.id,'reservation_id',r.id,'accountId',q.account_id,'credentialRevision',q.credential_revision,'environment','sandbox','fee_cents',q.fee_cents,'externalOrderId',q.external_reference,'estimateId',q.estimate_reference,'fingerprint',q.request_fingerprint)||case when p_store is null then '{}'::jsonb else jsonb_build_object('storeId',p_store) end;
end $f$;
revoke all on function pitacco_private.integration_99entrega_portal_dispatch_context_scoped(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_portal_dispatch_context(p_reservation uuid)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_portal_dispatch_context_scoped(null,p_reservation)
$f$;
revoke all on function public.pitacco_99entrega_portal_dispatch_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_portal_dispatch_context(uuid) to service_role;
create or replace function public.pitacco_99entrega_store_dispatch_begin(p_store uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_dispatch_begin_scoped(p_store,p_reservation);
end $f$;
revoke all on function public.pitacco_99entrega_store_dispatch_begin(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_dispatch_begin(uuid,uuid) to service_role;
create or replace function public.pitacco_99entrega_store_portal_dispatch_context(p_store uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_portal_dispatch_context_scoped(p_store,p_reservation);
end $f$;
revoke all on function public.pitacco_99entrega_store_portal_dispatch_context(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_portal_dispatch_context(uuid,uuid) to service_role;
create or replace function public.pitacco_owner_99entrega_store_reserve(p_store uuid,p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;j jsonb;
begin
 a:=public.pitacco_owner_99entrega_store_quote_authorize(p_store);
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_fee is null or p_fee<0 then raise exception 'Confirme o valor' using errcode='22023';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id) for update;
 if not found then raise exception 'Cenário indisponível' using errcode='42501';end if;
 j:=pitacco_private.integration_99entrega_dispatch_reserve_scoped(p_store,q.id,p_fee,q.request_fingerprint);
 update pitacco_private.integration_dispatch_test_reservation set actor_id=auth.uid(),actor_session=(auth.jwt()->>'session_id')::uuid where id=(j->>'reservation')::uuid;
 return jsonb_build_object('scenario_id',q.id,'storeId',p_store,'environment','sandbox','state','reserved','fee_cents',q.fee_cents,'provider_called',false);
end $f$;
revoke all on function public.pitacco_owner_99entrega_store_reserve(uuid,uuid,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_store_reserve(uuid,uuid,bigint,boolean) to authenticated;
create or replace function public.pitacco_owner_99entrega_store_send_authorize(p_store uuid,p_quote uuid,p_fee bigint,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;
begin
 a:=public.pitacco_owner_99entrega_store_quote_authorize(p_store);
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_fee is null or p_fee<0 then raise exception 'Confirme o valor' using errcode='22023';end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and expires_at>clock_timestamp() and fee_cents=p_fee and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where quote_id=q.id and account_id=q.account_id and test_order_id=q.test_order_id and external_reference=q.external_reference and confirmed_fee_cents=p_fee and state='reserved' and actor_id=auth.uid() and actor_session::text=auth.jwt()->>'session_id';
 if not found then raise exception 'Reserva indisponível' using errcode='42501';end if;
 return jsonb_build_object('authorized',true,'scenario_id',q.id,'storeId',p_store,'reservation_id',r.id,'accountId',q.account_id,'credentialRevision',q.credential_revision,'environment','sandbox','fee_cents',q.fee_cents);
end $f$;
revoke all on function public.pitacco_owner_99entrega_store_send_authorize(uuid,uuid,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_store_send_authorize(uuid,uuid,bigint,boolean) to authenticated;
-- A single scoped resolver for the existing cancellation ledger.
create or replace function pitacco_private.integration_99entrega_cancel_credential(p_store uuid,p_quote uuid)
returns bigint language plpgsql set search_path='' as $f$
declare q pitacco_private.integration_dispatch_test_quote%rowtype;
begin
 if p_store is null then return pitacco_private.integration_99entrega_quote_credential(p_quote);end if;
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and quoted_at is not null and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found or public.pitacco_99entrega_store_bound_sandbox_credential(q.account_id,p_store,q.credential_revision) is null then return null;end if;
 return q.credential_revision;
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_credential(uuid,uuid) from public,anon,authenticated,service_role;
-- Sandbox-only 99Entrega cancellation: this legacy test account is not a
-- merchant account. Never map its synthetic order UUID to a real store order.
create table if not exists pitacco_private.integration_99entrega_test_cancel(
 reservation_id uuid primary key references pitacco_private.integration_dispatch_test_reservation(id) on delete restrict,
 id uuid not null unique default gen_random_uuid(),
 requested_at timestamptz not null default clock_timestamp(),
 state text not null default 'awaiting_review' check(state in ('awaiting_review','sending','cancellation_requested','cancellation_rejected','uncertain')),
 permit_id uuid,
 observed_reference text,
 sent_at timestamptz,
 finished_at timestamptz
);
alter table pitacco_private.integration_99entrega_test_cancel enable row level security;
revoke all on pitacco_private.integration_99entrega_test_cancel from public,anon,authenticated,service_role;

alter table pitacco_private.integration_99entrega_test_cancel
 add column if not exists actor_id uuid,
 add column if not exists actor_session uuid,
 add column if not exists fee_acknowledged boolean not null default false;
-- Explicit test-operator action; never called by a browser or automatically.
create or replace function pitacco_private.integration_99entrega_cancel_request_scoped(p_store uuid,p_reservation uuid,p_package_at_store boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.integration_dispatch_test_reservation%rowtype;c pitacco_private.integration_99entrega_test_cancel%rowtype;
begin
 if p_package_at_store is distinct from true then raise exception 'Confirme que o pacote permanece na loja' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(992026,2);
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=p_reservation and state='submitted' for update;
 if not found or pitacco_private.integration_99entrega_cancel_credential(p_store,r.quote_id) is null or not exists(select 1 from pitacco_private.integration_webhook_account a where a.id=r.account_id and a.provider='99entrega' and a.environment='sandbox' and a.enabled and a.verified_at is not null) or not exists(select 1 from pitacco_private.integration_99entrega_test_delivery d where d.account_id=r.account_id and d.external_reference=r.external_reference and d.provider_reference=r.provider_reference and d.environment_verified and d.status in ('finding','waiting')) then raise exception 'Entrega de teste indisponível' using errcode='42501';end if;
 insert into pitacco_private.integration_99entrega_test_cancel(reservation_id) values(r.id) on conflict(reservation_id) do nothing;
 select * into c from pitacco_private.integration_99entrega_test_cancel where reservation_id=r.id;
 return jsonb_build_object('intentId',c.id,'state',c.state,'allowNewDispatch',false);
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_request_scoped(uuid,uuid,boolean) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_cancel_request(p_reservation uuid,p_package_at_store boolean)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_cancel_request_scoped(null,p_reservation,p_package_at_store)
$f$;
create or replace function pitacco_private.integration_99entrega_cancel_context_scoped(p_store uuid,p_intent uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_99entrega_test_cancel%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;d pitacco_private.integration_99entrega_test_delivery%rowtype;
begin
 select * into c from pitacco_private.integration_99entrega_test_cancel where id=p_intent and state='awaiting_review' and permit_id is null and requested_at between clock_timestamp()-interval '2 minutes' and clock_timestamp();
 if not found or (p_store is not null and (c.actor_id is null or c.actor_session is null or not c.fee_acknowledged or not coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,c.actor_id,c.actor_session::text),false))) or (p_store is null and c.actor_id is not null and (c.actor_session is null or not c.fee_acknowledged or not pitacco_private.integration_vault_owner_allowed(c.actor_id,c.actor_session::text))) then return null;end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=c.reservation_id and state='submitted';
 if not found or pitacco_private.integration_99entrega_cancel_credential(p_store,r.quote_id) is null or not exists(select 1 from pitacco_private.integration_webhook_account a where a.id=r.account_id and a.provider='99entrega' and a.environment='sandbox' and a.enabled and a.verified_at is not null) then return null;end if;
 select * into d from pitacco_private.integration_99entrega_test_delivery where account_id=r.account_id and external_reference=r.external_reference and provider_reference=r.provider_reference and environment_verified and status in ('finding','waiting');
 if not found then return null;end if;
 return jsonb_build_object('intentId',c.id,'reservationId',r.id,'accountId',r.account_id,'externalOrderId',r.external_reference,'orderId',r.provider_reference,'revision',d.revision,'credentialRevision',pitacco_private.integration_99entrega_cancel_credential(p_store,r.quote_id),'environment','sandbox','environmentVerified',true)||case when p_store is null then '{}'::jsonb else jsonb_build_object('storeId',p_store) end;
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_context_scoped(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_cancel_context(p_intent uuid)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_cancel_context_scoped(null,p_intent)
$f$;
create or replace function pitacco_private.integration_99entrega_cancel_begin_scoped(p_store uuid,p_intent uuid,p_preflight jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;p uuid;c pitacco_private.integration_99entrega_test_cancel%rowtype;
begin
 perform pg_catalog.pg_advisory_xact_lock(992026,2);
 select * into c from pitacco_private.integration_99entrega_test_cancel where id=p_intent for update;
 j:=pitacco_private.integration_99entrega_cancel_context_scoped(p_store,p_intent);
 if j is null then raise exception 'Cancelamento indisponível' using errcode='42501';end if;
 -- A different current provider ID is allowed only after a direct lookup
 -- of the stable external ID; an unresolved replacement is not eligible.
 if p_preflight is null or p_preflight->>'externalOrderId' is distinct from j->>'externalOrderId' or p_preflight->>'accountId' is distinct from j->>'accountId' or p_preflight->>'revision' is distinct from j->>'revision' or p_preflight->>'orderId' is null or p_preflight->>'orderId' !~ '^[A-Za-z0-9_-]{1,160}$' or p_preflight->>'status' is null or p_preflight->>'status' not in ('finding','waiting') or not (p_preflight ? 'replacementId') or p_preflight->'replacementId' is distinct from 'null'::jsonb then raise exception 'Situação atual não confirmada' using errcode='55000';end if;
 p:=gen_random_uuid();
 update pitacco_private.integration_99entrega_test_cancel set state='sending',permit_id=p,observed_reference=p_preflight->>'orderId',sent_at=clock_timestamp() where id=c.id;
 return j||jsonb_build_object('permitId',p,'state','sending','observedOrderId',p_preflight->>'orderId');
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_begin_scoped(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_cancel_begin(p_intent uuid,p_preflight jsonb)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_cancel_begin_scoped(null,p_intent,p_preflight)
$f$;
create or replace function public.pitacco_99entrega_test_cancel_finish(p_intent uuid,p_permit uuid,p_state text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_99entrega_test_cancel%rowtype;
begin
 if p_permit is null or p_state is null or p_state not in ('cancellation_requested','cancellation_rejected','uncertain') then raise exception 'Resultado inválido' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(992026,2);
 select * into c from pitacco_private.integration_99entrega_test_cancel where id=p_intent and permit_id=p_permit for update;
 if not found then raise exception 'Autorização indisponível' using errcode='42501';end if;
 if c.state<>p_state then
  if c.state<>'sending' then raise exception 'Resultado já registrado' using errcode='55000';end if;
  update pitacco_private.integration_99entrega_test_cancel set state=p_state,finished_at=clock_timestamp() where id=c.id;
 end if;
 -- Never release the original reservation or mutate a real sale.
 return jsonb_build_object('committed',true,'state',p_state,'allowNewDispatch',false);
end $f$;
revoke all on function public.pitacco_99entrega_test_cancel_request(uuid,boolean),public.pitacco_99entrega_test_cancel_context(uuid),public.pitacco_99entrega_test_cancel_begin(uuid,jsonb),public.pitacco_99entrega_test_cancel_finish(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_test_cancel_request(uuid,boolean),public.pitacco_99entrega_test_cancel_context(uuid),public.pitacco_99entrega_test_cancel_begin(uuid,jsonb),public.pitacco_99entrega_test_cancel_finish(uuid,uuid,text) to service_role;
-- Reconciliation is independent of the cancel HTTP response. The trusted
-- test worker must query the stable external ID again, not trust the webhook.
alter table pitacco_private.integration_99entrega_test_cancel
 add column if not exists cancellation_observed_at timestamptz,
 add column if not exists cancellation_observed_reference text;
create or replace function pitacco_private.integration_99entrega_cancel_reconcile_context_scoped(p_store uuid,p_intent uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_99entrega_test_cancel%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;d pitacco_private.integration_99entrega_test_delivery%rowtype;
begin
 select * into c from pitacco_private.integration_99entrega_test_cancel where id=p_intent and state in ('cancellation_requested','uncertain','sending') and permit_id is not null and sent_at is not null and observed_reference is not null;
 if not found then return null;end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where id=c.reservation_id and state='submitted';
 if not found or pitacco_private.integration_99entrega_cancel_credential(p_store,r.quote_id) is null or not exists(select 1 from pitacco_private.integration_webhook_account a where a.id=r.account_id and a.provider='99entrega' and a.environment='sandbox' and a.enabled and a.verified_at is not null) then return null;end if;
 select * into d from pitacco_private.integration_99entrega_test_delivery where account_id=r.account_id and external_reference=r.external_reference and provider_reference=r.provider_reference and environment_verified;
 if not found or d.status in ('delivering','completed') then return null;end if;
 return jsonb_build_object('intentId',c.id,'reservationId',r.id,'accountId',r.account_id,'externalOrderId',r.external_reference,'observedOrderId',c.observed_reference,'revision',d.revision,'credentialRevision',pitacco_private.integration_99entrega_cancel_credential(p_store,r.quote_id),'environment','sandbox','environmentVerified',true)||case when p_store is null then '{}'::jsonb else jsonb_build_object('storeId',p_store) end;
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_reconcile_context_scoped(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_cancel_reconcile_context(p_intent uuid)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_cancel_reconcile_context_scoped(null,p_intent)
$f$;
create or replace function pitacco_private.integration_99entrega_cancel_reconcile_finish_scoped(p_store uuid,p_intent uuid,p_evidence jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;c pitacco_private.integration_99entrega_test_cancel%rowtype;
begin
 perform pg_catalog.pg_advisory_xact_lock(992026,2);
 j:=pitacco_private.integration_99entrega_cancel_reconcile_context_scoped(p_store,p_intent);
 if j is null then return jsonb_build_object('committed',false,'allowNewDispatch',false);end if;
 if p_evidence is null or p_evidence->>'accountId' is distinct from j->>'accountId' or p_evidence->>'externalOrderId' is distinct from j->>'externalOrderId' or p_evidence->>'orderId' is distinct from j->>'observedOrderId' or p_evidence->>'revision' is distinct from j->>'revision' or p_evidence->>'status' is distinct from 'canceled' or not (p_evidence ? 'replacementId') or p_evidence->'replacementId' is distinct from 'null'::jsonb then return jsonb_build_object('committed',false,'allowNewDispatch',false);end if;
 select * into c from pitacco_private.integration_99entrega_test_cancel where id=p_intent for update;
 update pitacco_private.integration_99entrega_test_cancel set cancellation_observed_at=clock_timestamp(),cancellation_observed_reference=p_evidence->>'orderId' where id=c.id;
 -- This synthetic ledger has no verified merchant order or accounting/custody
 -- closure. Observing cancellation is NOT authorization to dispatch again.
 return jsonb_build_object('committed',true,'state','cancellation_observed','allowNewDispatch',false);
end $f$;
revoke all on function pitacco_private.integration_99entrega_cancel_reconcile_finish_scoped(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_test_cancel_reconcile_finish(p_intent uuid,p_evidence jsonb)
returns jsonb language sql security definer set search_path='' as $f$
 select pitacco_private.integration_99entrega_cancel_reconcile_finish_scoped(null,p_intent,p_evidence)
$f$;
revoke all on function public.pitacco_99entrega_test_cancel_reconcile_context(uuid),public.pitacco_99entrega_test_cancel_reconcile_finish(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_test_cancel_reconcile_context(uuid),public.pitacco_99entrega_test_cancel_reconcile_finish(uuid,jsonb) to service_role;
-- Control Center shares the original cancellation and reconciliation ledger.
-- A quote's price expiry is irrelevant to cancelling an already sent delivery.
create or replace function public.pitacco_owner_99entrega_cancel_authorize(p_quote uuid,p_fee_ack boolean,p_package_at_store boolean,p_reconcile boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;c pitacco_private.integration_99entrega_test_cancel%rowtype;j jsonb;
begin
 a:=public.pitacco_owner_99entrega_quote_authorize();
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_reconcile is null or (not p_reconcile and (p_fee_ack is distinct from true or p_package_at_store is distinct from true)) then raise exception 'Confirme custódia e eventual taxa' using errcode='22023';end if;
 perform pg_advisory_xact_lock(992026,2);
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found then raise exception 'Cenário indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where quote_id=q.id and account_id=q.account_id and test_order_id=q.test_order_id and external_reference=q.external_reference and state='submitted' and actor_id is not null and actor_session is not null for update;
 if not found then raise exception 'Entrega indisponível' using errcode='42501';end if;
 if p_reconcile then
  select * into c from pitacco_private.integration_99entrega_test_cancel where reservation_id=r.id and permit_id is not null and state in ('sending','uncertain','cancellation_requested') and cancellation_observed_at is null;
  if not found then raise exception 'Conciliação indisponível' using errcode='42501';end if;
 else
  j:=public.pitacco_99entrega_test_cancel_request(r.id,true);
  select * into c from pitacco_private.integration_99entrega_test_cancel where id=(j->>'intentId')::uuid and reservation_id=r.id and state='awaiting_review' and permit_id is null and requested_at between clock_timestamp()-interval '2 minutes' and clock_timestamp() for update;
  if not found then raise exception 'Cancelamento já iniciado ou expirado' using errcode='55000';end if;
  if c.actor_id is null then
   update pitacco_private.integration_99entrega_test_cancel set actor_id=auth.uid(),actor_session=(auth.jwt()->>'session_id')::uuid,fee_acknowledged=true where id=c.id returning * into c;
  end if;
  if c.actor_id is distinct from auth.uid() or c.actor_session::text is distinct from auth.jwt()->>'session_id' or not c.fee_acknowledged then raise exception 'Sessão indisponível' using errcode='42501';end if;
 end if;
 return jsonb_build_object('authorized',true,'scenario_id',q.id,'intent_id',c.id,'accountId',q.account_id,'credentialRevision',q.credential_revision,'environment','sandbox','reconcile',p_reconcile);
end $f$;
revoke all on function public.pitacco_owner_99entrega_cancel_authorize(uuid,boolean,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_cancel_authorize(uuid,boolean,boolean,boolean) to authenticated;
create or replace function public.pitacco_99entrega_store_cancel_context(p_store uuid,p_intent uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_cancel_context_scoped(p_store,p_intent);
end $f$;
revoke all on function public.pitacco_99entrega_store_cancel_context(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_cancel_context(uuid,uuid) to service_role;
create or replace function public.pitacco_99entrega_store_cancel_begin(p_store uuid,p_intent uuid,p_preflight jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_cancel_begin_scoped(p_store,p_intent,p_preflight);
end $f$;
revoke all on function public.pitacco_99entrega_store_cancel_begin(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_cancel_begin(uuid,uuid,jsonb) to service_role;
create or replace function public.pitacco_99entrega_store_cancel_reconcile_context(p_store uuid,p_intent uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_cancel_reconcile_context_scoped(p_store,p_intent);
end $f$;
revoke all on function public.pitacco_99entrega_store_cancel_reconcile_context(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_cancel_reconcile_context(uuid,uuid) to service_role;
create or replace function public.pitacco_99entrega_store_cancel_reconcile_finish(p_store uuid,p_intent uuid,p_evidence jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if p_store is null then raise exception 'Loja obrigatória' using errcode='22023';end if;
 return pitacco_private.integration_99entrega_cancel_reconcile_finish_scoped(p_store,p_intent,p_evidence);
end $f$;
revoke all on function public.pitacco_99entrega_store_cancel_reconcile_finish(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_cancel_reconcile_finish(uuid,uuid,jsonb) to service_role;
create or replace function public.pitacco_owner_99entrega_store_cancel_authorize(p_store uuid,p_quote uuid,p_fee_ack boolean,p_package_at_store boolean,p_reconcile boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a jsonb;q pitacco_private.integration_dispatch_test_quote%rowtype;r pitacco_private.integration_dispatch_test_reservation%rowtype;c pitacco_private.integration_99entrega_test_cancel%rowtype;j jsonb;
begin
 a:=public.pitacco_owner_99entrega_store_quote_authorize(p_store);
 if a->>'authorized' is distinct from 'true' then raise exception 'Conta indisponível' using errcode='42501';end if;
 if p_reconcile is null or (not p_reconcile and (p_fee_ack is distinct from true or p_package_at_store is distinct from true)) then raise exception 'Confirme custódia e eventual taxa' using errcode='22023';end if;
 perform pg_advisory_xact_lock(992026,2);
 select * into q from pitacco_private.integration_dispatch_test_quote where id=p_quote and account_id=(a->>'accountId')::uuid and credential_revision=(a->>'credentialRevision')::bigint and quoted_at is not null and external_reference='pitacco-test-'||test_order_id::text and not exists(select 1 from public.orders o where o.id=test_order_id);
 if not found then raise exception 'Cenário indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.integration_dispatch_test_reservation where quote_id=q.id and account_id=q.account_id and test_order_id=q.test_order_id and external_reference=q.external_reference and state='submitted' and actor_id is not null and actor_session is not null for update;
 if not found then raise exception 'Entrega indisponível' using errcode='42501';end if;
 if p_reconcile then
  select * into c from pitacco_private.integration_99entrega_test_cancel where reservation_id=r.id and permit_id is not null and state in ('sending','uncertain','cancellation_requested') and cancellation_observed_at is null;
  if not found then raise exception 'Conciliação indisponível' using errcode='42501';end if;
 else
  j:=pitacco_private.integration_99entrega_cancel_request_scoped(p_store,r.id,true);
  select * into c from pitacco_private.integration_99entrega_test_cancel where id=(j->>'intentId')::uuid and reservation_id=r.id and state='awaiting_review' and permit_id is null and requested_at between clock_timestamp()-interval '2 minutes' and clock_timestamp() for update;
  if not found then raise exception 'Cancelamento já iniciado ou expirado' using errcode='55000';end if;
  if c.actor_id is null then
   update pitacco_private.integration_99entrega_test_cancel set actor_id=auth.uid(),actor_session=(auth.jwt()->>'session_id')::uuid,fee_acknowledged=true where id=c.id returning * into c;
  end if;
  if c.actor_id is distinct from auth.uid() or c.actor_session::text is distinct from auth.jwt()->>'session_id' or not c.fee_acknowledged then raise exception 'Sessão indisponível' using errcode='42501';end if;
 end if;
 return jsonb_build_object('authorized',true,'scenario_id',q.id,'storeId',p_store,'intent_id',c.id,'accountId',q.account_id,'credentialRevision',q.credential_revision,'environment','sandbox','reconcile',p_reconcile);
end $f$;
revoke all on function public.pitacco_owner_99entrega_store_cancel_authorize(uuid,uuid,boolean,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_99entrega_store_cancel_authorize(uuid,uuid,boolean,boolean,boolean) to authenticated;
commit;
