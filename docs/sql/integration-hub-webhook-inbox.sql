-- Staged 99Entrega inbox: verified account binding, durable idempotency and redacted diagnostics.
-- No public webhook receiver, delivery mutations or automatic acknowledgement.
begin;
create table if not exists pitacco_private.integration_webhook_account(
 id uuid primary key default gen_random_uuid(),
 provider text not null check(provider='99entrega'),
 environment text not null check(environment in ('sandbox','production')),
 store_id uuid references public.stores(id) on delete restrict,
 account_reference text not null check(account_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 signature_encoding text not null check(signature_encoding in ('base64','hex')),
 verified_at timestamptz,
 enabled boolean not null default false,
 check(not enabled or verified_at is not null),
 unique(provider,environment,account_reference)
);
alter table pitacco_private.integration_webhook_account enable row level security;
revoke all on pitacco_private.integration_webhook_account from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_webhook_inbox(
 id uuid primary key default gen_random_uuid(),
 account_id uuid not null references pitacco_private.integration_webhook_account(id) on delete restrict,
 event_id text not null check(event_id ~ '^[A-Za-z0-9_-]{1,160}$'),
 event_type text not null check(event_type in ('DriverAccepted','DriverArrived','DriverBeginCharge','DriverCanceled','BroadcastTimeout','OrderCompleted','OrderClosed')),
 provider_timestamp bigint not null,
 order_reference text not null check(order_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 replacement_reference text check(replacement_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 external_reference text check(external_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 received_at timestamptz not null default now(),
 state text not null default 'pending_reconciliation' check(state in ('pending_reconciliation','reconciled','attention')),
 unique(account_id,event_id)
);
alter table pitacco_private.integration_webhook_inbox enable row level security;
revoke all on pitacco_private.integration_webhook_inbox from public,anon,authenticated,service_role;
create index if not exists integration_webhook_inbox_received on pitacco_private.integration_webhook_inbox(account_id,received_at desc);
-- Trusted ingress may call only after raw-body signature validation using the
-- secret bound to this exact account. No arbitrary account lookup by event payload.
create or replace function public.pitacco_99entrega_inbox_record(p_account uuid,p_event_id text,p_event_type text,p_timestamp bigint,p_order text,p_replacement text,p_external text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.integration_webhook_account%rowtype; e pitacco_private.integration_webhook_inbox%rowtype;
begin
 select * into a from pitacco_private.integration_webhook_account where id=p_account for share;
 if not found or a.provider<>'99entrega' or not a.enabled or a.verified_at is null or a.environment<>'sandbox' then raise exception 'Conta de homologação indisponível' using errcode='42501';end if;
 if p_timestamp is null or p_timestamp>extract(epoch from now())+60 or p_timestamp<extract(epoch from now())-86400 then raise exception 'Evento fora da janela permitida' using errcode='22023';end if;
 if p_event_type is distinct from 'DriverCanceled' and p_replacement is not null then raise exception 'Substituição inválida' using errcode='22023';end if;
 insert into pitacco_private.integration_webhook_inbox(account_id,event_id,event_type,provider_timestamp,order_reference,replacement_reference,external_reference)
 values(a.id,p_event_id,p_event_type,p_timestamp,p_order,p_replacement,p_external)
 on conflict(account_id,event_id) do nothing returning * into e;
 if found then return jsonb_build_object('recorded',true,'duplicate',false,'state',e.state);end if;
 select * into e from pitacco_private.integration_webhook_inbox where account_id=a.id and event_id=p_event_id;
 if not found or row(e.event_type,e.provider_timestamp,e.order_reference,e.replacement_reference,e.external_reference) is distinct from row(p_event_type,p_timestamp,p_order,p_replacement,p_external) then
  raise exception 'Identificador de evento com conteúdo divergente' using errcode='23505';
 end if;
 return jsonb_build_object('recorded',true,'duplicate',true,'state',e.state);
end $f$;
revoke all on function public.pitacco_99entrega_inbox_record(uuid,text,text,bigint,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_inbox_record(uuid,text,text,bigint,text,text,text) to service_role;
-- Diagnostics do not reveal provider/order/customer identifiers or signature material.
create or replace function public.pitacco_99entrega_inbox_diagnostics()
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object(
  'verified_accounts',(select count(*) from pitacco_private.integration_webhook_account where provider='99entrega' and environment='sandbox' and enabled and verified_at is not null),
  'received_24h',(select count(*) from pitacco_private.integration_webhook_inbox i join pitacco_private.integration_webhook_account a on a.id=i.account_id where a.environment='sandbox' and i.received_at>=now()-interval '24 hours'),
  'pending',(select count(*) from pitacco_private.integration_webhook_inbox i join pitacco_private.integration_webhook_account a on a.id=i.account_id where a.environment='sandbox' and i.state='pending_reconciliation'),
  'recent',coalesce((select jsonb_agg(jsonb_build_object('type',e.event_type,'state',e.state,'received_at',e.received_at) order by e.received_at desc) from (select i.event_type,i.state,i.received_at from pitacco_private.integration_webhook_inbox i join pitacco_private.integration_webhook_account a on a.id=i.account_id where a.environment='sandbox' order by i.received_at desc limit 20)e),'[]'::jsonb));
end $f$;
revoke all on function public.pitacco_99entrega_inbox_diagnostics() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_inbox_diagnostics() to authenticated;
commit;
