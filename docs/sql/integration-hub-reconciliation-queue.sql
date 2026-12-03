-- Staged sandbox reconciliation queue. Never modifies public.orders or dispatches a courier.
begin;
create table if not exists pitacco_private.integration_99entrega_test_delivery(
 id uuid primary key default gen_random_uuid(),
 account_id uuid not null references pitacco_private.integration_webhook_account(id) on delete restrict,
 external_reference text not null check(external_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 provider_reference text not null check(provider_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 environment_verified boolean not null default false,
 status text not null check(status in ('finding','waiting','delivering','completed','canceled','closed')),
 revision bigint not null default 1,
 updated_at timestamptz not null default now(),
 unique(account_id,external_reference),unique(account_id,provider_reference)
);
alter table pitacco_private.integration_99entrega_test_delivery enable row level security;
revoke all on pitacco_private.integration_99entrega_test_delivery from public,anon,authenticated,service_role;
alter table pitacco_private.integration_webhook_inbox add column if not exists attempt_count integer not null default 0 check(attempt_count between 0 and 5);
alter table pitacco_private.integration_webhook_inbox add column if not exists retry_at timestamptz not null default now();
alter table pitacco_private.integration_webhook_inbox add column if not exists lease_id uuid;
alter table pitacco_private.integration_webhook_inbox add column if not exists lease_until timestamptz;
alter table pitacco_private.integration_webhook_inbox add column if not exists claimed_revision bigint;
alter table pitacco_private.integration_webhook_inbox add column if not exists diagnostic text check(diagnostic in ('unbound_event','binding_mismatch','replacement_requires_confirmation','terminal_conflict','status_regression','provider_unavailable','authentication_rejected','invalid_response','retry_exhausted','revision_changed','unverified_context'));
create index if not exists integration_inbox_retry on pitacco_private.integration_webhook_inbox(retry_at,received_at) where state='pending_reconciliation';
-- One worker claim per transaction. Advisory lock serializes the short claim/finish
-- transactions; HTTP happens outside SQL. Expired leases can be recovered.
create or replace function public.pitacco_99entrega_reconciliation_claim(p_account uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare e pitacco_private.integration_webhook_inbox%rowtype; d pitacco_private.integration_99entrega_test_delivery%rowtype; ticket uuid;
begin
 perform pg_advisory_xact_lock(992026,2);
 if not exists(select 1 from pitacco_private.integration_webhook_account where id=p_account and provider='99entrega' and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Conta indisponível' using errcode='42501';end if;
 update pitacco_private.integration_webhook_inbox set state='attention',diagnostic='retry_exhausted',lease_id=null,lease_until=null
 where account_id=p_account and state='pending_reconciliation' and attempt_count>=5 and (lease_until is null or lease_until<=now());
 select * into e from pitacco_private.integration_webhook_inbox
 where account_id=p_account and state='pending_reconciliation' and retry_at<=now() and attempt_count<5 and (lease_until is null or lease_until<=now())
 order by received_at,id limit 1 for update skip locked;
 if not found then return null;end if;
 select * into d from pitacco_private.integration_99entrega_test_delivery
 where account_id=p_account and provider_reference=e.order_reference and environment_verified;
 if not found or (e.external_reference is not null and e.external_reference<>d.external_reference) then
  update pitacco_private.integration_webhook_inbox set state='attention',diagnostic='unbound_event',lease_id=null,lease_until=null where id=e.id;
  return jsonb_build_object('skipped',true,'reason','unbound_event');
 end if;
 -- Do not let two workers reconcile the same delivery simultaneously.
 if exists(select 1 from pitacco_private.integration_webhook_inbox i where i.account_id=p_account and i.order_reference=e.order_reference and i.id<>e.id and i.lease_until>now() and i.state='pending_reconciliation') then return null;end if;
 ticket:=gen_random_uuid();
 update pitacco_private.integration_webhook_inbox set lease_id=ticket,lease_until=now()+interval '90 seconds',claimed_revision=d.revision,attempt_count=attempt_count+1 where id=e.id;
 return jsonb_build_object('lease',ticket,'event',jsonb_build_object('accountId',p_account,'orderId',e.order_reference,'externalOrderId',e.external_reference,'event',e.event_type),
 'binding',jsonb_build_object('accountId',p_account,'environment','sandbox','environmentVerified',true,'externalOrderId',d.external_reference,'orderId',d.provider_reference,'status',d.status));
end $f$;
create or replace function public.pitacco_99entrega_reconciliation_finish(p_lease uuid,p_result text,p_status text default null,p_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare e pitacco_private.integration_webhook_inbox%rowtype; d pitacco_private.integration_99entrega_test_delivery%rowtype; final_state text; reason text;
begin
 perform pg_advisory_xact_lock(992026,2);
 select * into e from pitacco_private.integration_webhook_inbox where lease_id=p_lease and state='pending_reconciliation' and lease_until>now() for update;
 if not found or not exists(select 1 from pitacco_private.integration_webhook_account where id=e.account_id and environment='sandbox' and enabled and verified_at is not null) then raise exception 'Autorização expirada' using errcode='42501';end if;
 select * into d from pitacco_private.integration_99entrega_test_delivery where account_id=e.account_id and provider_reference=e.order_reference and environment_verified for update;
 if not found then final_state:='attention';reason:='unbound_event';
 elsif d.revision is distinct from e.claimed_revision then final_state:='attention';reason:='revision_changed';
 elsif p_result='reconciled' then
  if p_status is null or p_status not in ('finding','waiting','delivering','completed','canceled','closed') or p_reason is not null then raise exception 'Resultado inválido' using errcode='22023';end if;
  if d.status in ('completed','canceled','closed') and d.status<>p_status then final_state:='attention';reason:='terminal_conflict';
  elsif array_position(array['finding','waiting','delivering','completed'],p_status)<array_position(array['finding','waiting','delivering','completed'],d.status) then final_state:='attention';reason:='status_regression';
  else
   update pitacco_private.integration_99entrega_test_delivery set status=p_status,revision=revision+1,updated_at=now() where id=d.id;
   final_state:='reconciled';
  end if;
 elsif p_result='retry' and p_reason='provider_unavailable' then
  final_state:=case when e.attempt_count>=5 then 'attention' else 'pending_reconciliation' end;
  reason:=case when e.attempt_count>=5 then 'retry_exhausted' else p_reason end;
 elsif p_result='attention' and p_reason in ('unbound_event','binding_mismatch','replacement_requires_confirmation','terminal_conflict','status_regression','authentication_rejected','invalid_response','unverified_context') then final_state:='attention';reason:=p_reason;
 else raise exception 'Resultado inválido' using errcode='22023';
 end if;
 update pitacco_private.integration_webhook_inbox set state=final_state,diagnostic=reason,lease_id=null,lease_until=null,claimed_revision=null,
 retry_at=case when final_state='pending_reconciliation' then now()+make_interval(secs=>least(900,30*(2^attempt_count)::integer)) else retry_at end where id=e.id;
 return jsonb_build_object('state',final_state,'reason',reason);
end $f$;
revoke all on function public.pitacco_99entrega_reconciliation_claim(uuid),public.pitacco_99entrega_reconciliation_finish(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_reconciliation_claim(uuid),public.pitacco_99entrega_reconciliation_finish(uuid,text,text,text) to service_role;
commit;
