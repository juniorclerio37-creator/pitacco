-- Staged Uber Direct/Lalamove inbox. Separate from the legacy 99Entrega receiver.
-- No credential or account enrollment is performed by these read/record RPCs.
begin;
create table if not exists pitacco_private.integration_partner_webhook_account(
 id uuid primary key default gen_random_uuid(),
 provider text not null check(provider in ('uber-direct','lalamove')),
 credential_revision bigint not null check(credential_revision>0),
 account_reference text not null check(account_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 environment text not null default 'sandbox' check(environment='sandbox'),
 verified_at timestamptz,
 enabled boolean not null default false,
 check(not enabled or verified_at is not null),
 unique(provider,environment,account_reference)
);
alter table pitacco_private.integration_partner_webhook_account enable row level security;
revoke all on pitacco_private.integration_partner_webhook_account from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_partner_webhook_inbox(
 id uuid primary key default gen_random_uuid(),
 account_id uuid not null references pitacco_private.integration_partner_webhook_account(id) on delete restrict,
 credential_revision bigint not null,
 event_key text not null check(event_key ~ '^[A-Za-z0-9_-]{1,160}$'),
 order_reference text not null check(order_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 previous_reference text check(previous_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 batch_reference text check(batch_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 provider_status text,
 occurred_at timestamptz not null,
 received_at timestamptz not null default now(),
 state text not null default 'pending_reconciliation' check(state in ('pending_reconciliation','reconciled','attention')),
 unique(account_id,event_key)
);
alter table pitacco_private.integration_partner_webhook_inbox enable row level security;
revoke all on pitacco_private.integration_partner_webhook_inbox from public,anon,authenticated,service_role;
create index if not exists integration_partner_webhook_received on pitacco_private.integration_partner_webhook_inbox(account_id,received_at desc);
-- The trusted Edge Function must verify the signature before this call. Credential
-- rotation invalidates stale receiver configurations; it does not discard history.
create or replace function public.pitacco_partner_inbox_record(p_account uuid,p_provider text,p_revision bigint,p_event_key text,p_order text,p_previous text,p_batch text,p_status text,p_occurred timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.integration_partner_webhook_account%rowtype;e pitacco_private.integration_partner_webhook_inbox%rowtype;
begin
 select * into a from pitacco_private.integration_partner_webhook_account where id=p_account for share;
 if not found or a.provider is distinct from p_provider or a.credential_revision is distinct from p_revision or not a.enabled or a.verified_at is null or not exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=a.provider and v.environment='sandbox' and v.store_id is null and v.revision=a.credential_revision and v.revoked_at is null) then raise exception 'Conta ou revisão indisponível' using errcode='42501';end if;
 if p_occurred is null or not isfinite(p_occurred) or p_occurred<now()-interval '24 hours' or p_occurred>now()+interval '1 minute' then raise exception 'Evento fora da janela permitida' using errcode='22023';end if;
 if p_provider='uber-direct' then
  if p_event_key is null or p_event_key !~ '^evt_[A-Za-z0-9_-]{1,156}$' or p_order is null or p_order !~ '^del_[A-Za-z0-9_-]{1,156}$' or p_previous is not null or (p_batch is not null and p_batch !~ '^bat_[A-Za-z0-9_-]{1,156}$') or p_status is null or p_status not in ('pending','pickup','pickup_complete','dropoff','delivered','canceled','returned') then raise exception 'Evento inválido' using errcode='22023';end if;
 else
  if p_event_key is null or p_event_key !~ '^[0-9a-f]{64}$' or p_order is null or p_order !~ '^[0-9]{1,30}$' or (p_previous is not null and (p_previous !~ '^[0-9]{1,30}$' or p_previous=p_order)) or p_batch is not null or (p_status is not null and p_status not in ('ASSIGNING_DRIVER','ON_GOING','PICKED_UP','COMPLETED','CANCELED','REJECTED','EXPIRED')) then raise exception 'Evento inválido' using errcode='22023';end if;
 end if;
 insert into pitacco_private.integration_partner_webhook_inbox(account_id,credential_revision,event_key,order_reference,previous_reference,batch_reference,provider_status,occurred_at)
 values(a.id,p_revision,p_event_key,p_order,p_previous,p_batch,p_status,p_occurred) on conflict(account_id,event_key) do nothing returning * into e;
 if found then return jsonb_build_object('recorded',true,'duplicate',false,'state',e.state);end if;
 select * into e from pitacco_private.integration_partner_webhook_inbox where account_id=a.id and event_key=p_event_key;
 if not found or row(e.order_reference,e.previous_reference,e.batch_reference,e.provider_status,e.occurred_at) is distinct from row(p_order,p_previous,p_batch,p_status,p_occurred) then raise exception 'Identificador de evento divergente' using errcode='23505';end if;
 return jsonb_build_object('recorded',true,'duplicate',true,'state',e.state);
end $f$;
revoke all on function public.pitacco_partner_inbox_record(uuid,text,bigint,text,text,text,text,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_partner_inbox_record(uuid,text,bigint,text,text,text,text,text,timestamptz) to service_role;
create or replace function public.pitacco_partner_inbox_diagnostics(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('uber-direct','lalamove') then raise exception 'Fornecedor inválido' using errcode='22023';end if;
 return jsonb_build_object('verified_accounts',(select count(*) from pitacco_private.integration_partner_webhook_account a where a.provider=p_provider and a.enabled and a.verified_at is not null and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider=a.provider and v.environment='sandbox' and v.store_id is null and v.revision=a.credential_revision and v.revoked_at is null)),
 'received_24h',(select count(*) from pitacco_private.integration_partner_webhook_inbox i join pitacco_private.integration_partner_webhook_account a on a.id=i.account_id where a.provider=p_provider and i.received_at>=now()-interval '24 hours'),
 'pending',(select count(*) from pitacco_private.integration_partner_webhook_inbox i join pitacco_private.integration_partner_webhook_account a on a.id=i.account_id where a.provider=p_provider and i.state='pending_reconciliation'),
 'recent',coalesce((select jsonb_agg(jsonb_build_object('provider_status',x.provider_status,'state',x.state,'received_at',x.received_at) order by x.received_at desc) from (select i.provider_status,i.state,i.received_at from pitacco_private.integration_partner_webhook_inbox i join pitacco_private.integration_partner_webhook_account a on a.id=i.account_id where a.provider=p_provider order by i.received_at desc limit 20)x),'[]'::jsonb));
end $f$;
revoke all on function public.pitacco_partner_inbox_diagnostics(text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_partner_inbox_diagnostics(text) to authenticated;
-- Service-only runtime credential retrieval. Restrict to active sandbox account,
-- exact current vault revision and provider. Browser never reads ciphertext.
create or replace function public.pitacco_partner_webhook_runtime(p_account uuid,p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.integration_partner_webhook_account%rowtype;v pitacco_private.integration_credential_vault%rowtype;
begin
 select * into a from pitacco_private.integration_partner_webhook_account where id=p_account and provider=p_provider and enabled and verified_at is not null;
 if not found then raise exception 'Conta indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider=a.provider and environment='sandbox' and store_id is null and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Revisão indisponível' using errcode='42501';end if;
 return jsonb_build_object('id',a.id,'provider',a.provider,'environment',a.environment,'revision',a.credential_revision,'account_reference',a.account_reference,'envelope',jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext));
end $f$;
revoke all on function public.pitacco_partner_webhook_runtime(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_partner_webhook_runtime(uuid,text) to service_role;

commit;
