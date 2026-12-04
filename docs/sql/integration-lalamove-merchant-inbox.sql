-- Merchant-scoped Lalamove webhook inbox. Staged receiver must not change order state.
begin;
create table if not exists pitacco_private.integration_lalamove_merchant_inbox(
 id uuid primary key default gen_random_uuid(),
 receiver_id uuid not null references pitacco_private.integration_lalamove_merchant_setup(receiver_id) on delete restrict,
 credential_revision bigint not null check(credential_revision>0),
 event_key text not null check(event_key ~ '^[0-9a-f]{64}$'),
 provider_order_id text not null check(provider_order_id ~ '^[0-9]{1,30}$'),
 previous_order_id text check(previous_order_id ~ '^[0-9]{1,30}$'),
 provider_status text check(provider_status in ('ASSIGNING_DRIVER','ON_GOING','PICKED_UP','COMPLETED','CANCELED','REJECTED','EXPIRED')),
 occurred_at timestamptz not null,received_at timestamptz not null default now(),
 state text not null default 'pending_reconciliation' check(state in ('pending_reconciliation','reconciled','attention')),
 unique(receiver_id,credential_revision,event_key)
);
alter table pitacco_private.integration_lalamove_merchant_inbox enable row level security;
revoke all on pitacco_private.integration_lalamove_merchant_inbox from public,anon,authenticated,service_role;
-- Receiver must be explicitly enabled by a trusted deployment after registration.
-- The default is disabled; saving credentials alone never enables a public receiver.
alter table pitacco_private.integration_lalamove_merchant_setup add column if not exists receiver_enabled boolean not null default false;
create or replace function public.pitacco_lalamove_merchant_receiver_context(p_receiver uuid,p_environment text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare s pitacco_private.integration_lalamove_merchant_setup%rowtype;v pitacco_private.integration_credential_vault%rowtype;
begin
 select * into s from pitacco_private.integration_lalamove_merchant_setup where receiver_id=p_receiver and environment=p_environment and receiver_enabled for share;
 if not found then return null;end if;
 select * into v from pitacco_private.integration_credential_vault a where a.store_id=s.store_id and a.provider='lalamove' and a.environment=s.environment and a.revision=s.credential_revision and a.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=a.store_id and n.provider=a.provider and n.environment=a.environment and n.revision>a.revision) for share;
 if not found then return null;end if;
 return jsonb_build_object('receiver_id',s.receiver_id,'store_id',s.store_id,'environment',s.environment,'revision',v.revision,'account_fingerprint',s.account_fingerprint,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_lalamove_merchant_receiver_context(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_merchant_receiver_context(uuid,text) to service_role;
create or replace function public.pitacco_lalamove_merchant_inbox_record(p_receiver uuid,p_environment text,p_revision bigint,p_event_key text,p_order text,p_previous text,p_status text,p_occurred timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c jsonb; inserted boolean;
begin
 -- Recheck current enabled receiver, tenant and revision after signature verification.
 perform pg_advisory_xact_lock(hashtextextended('lalamove-inbox:'||p_receiver::text,0));
 c:=public.pitacco_lalamove_merchant_receiver_context(p_receiver,p_environment);
 if c is null or (c->>'revision')::bigint is distinct from p_revision then raise exception 'Receptor indisponível' using errcode='42501';end if;
 if p_occurred is null or p_occurred<clock_timestamp()-interval '25 hours' or p_occurred>clock_timestamp()+interval '2 minutes' or (p_previous is not null and p_previous=p_order) then raise exception 'Evento inválido' using errcode='22023';end if;
 insert into pitacco_private.integration_lalamove_merchant_inbox(receiver_id,credential_revision,event_key,provider_order_id,previous_order_id,provider_status,occurred_at)
 values(p_receiver,p_revision,p_event_key,p_order,p_previous,p_status,p_occurred)
 on conflict(receiver_id,credential_revision,event_key) do nothing;
 inserted:=found;
 -- Signed events prove the receiver obtained an authentic message, not that
 -- the provider is homologated or the order is associated with this store.
 update pitacco_private.integration_lalamove_merchant_setup set webhook_verified=true where receiver_id=p_receiver and credential_revision=p_revision and receiver_enabled;
 return jsonb_build_object('recorded',true,'duplicate',not inserted);
end $f$;
revoke all on function public.pitacco_lalamove_merchant_inbox_record(uuid,text,bigint,text,text,text,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_lalamove_merchant_inbox_record(uuid,text,bigint,text,text,text,text,timestamptz) to service_role;
commit;
