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
commit;
