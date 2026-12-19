-- Candidate: bounded host-only queue for completed independent admissions.
-- Admission remains disabled. A lease survives a worker crash and prevents
-- a persistent financial format error from starving newer orders.
begin;
alter table pitacco_private.food99_operational_finance
 add column if not exists reconcile_attempts bigint not null default 0,
 add column if not exists next_reconcile_at timestamptz not null default clock_timestamp();
create index if not exists food99_operational_finance_due_idx
 on pitacco_private.food99_operational_finance(store_id,next_reconcile_at,created_at,order_id)
 where state='unreconciled';

create or replace function pitacco_private.food99_claim_finance_reconciliation()
returns jsonb language plpgsql security invoker set search_path='' as $claim$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype; o public.orders%rowtype;
begin
 -- Allow already admitted orders to be reconciled after the intake switch
 -- is disabled. The existing production pilot must still be enabled.
 if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.food99_operational_finance q
 join public.orders p on p.id=q.order_id and p.store_id=q.store_id and p.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.provider_order_id=q.provider_order_id and a.request_id=q.request_id and a.event_digest=q.event_digest
 where q.store_id=s and q.state='unreconciled' and q.next_reconcile_at<=clock_timestamp()
 and p.source='99food' and p.gross is null and p.fees is null
 and p.receipt->>'provider_finance_state'='unreconciled'
 and p.receipt->>'external_order_id'=q.provider_order_id
 and p.receipt->>'environment'='production'
 and p.status='accepted' and p.preparation_status='completed'
 and p.receipt->'provider_status'='600'::jsonb
 and p.receipt->'provider_operational_payment_verified'='true'::jsonb
 order by q.next_reconcile_at,q.created_at,q.order_id limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 select * into strict o from public.orders where id=f.order_id;
 -- 60/120/240/480 seconds, capped at eight minutes.
 update pitacco_private.food99_operational_finance
 set reconcile_attempts=reconcile_attempts+1,
 next_reconcile_at=clock_timestamp()+make_interval(secs=>60*power(2,least(reconcile_attempts,3))::integer)
 where order_id=f.order_id;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,
 'event_digest',f.event_digest,'state',f.state,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object(
 'source',o.source,'environment',o.receipt->'environment',
 'external_order_id',o.receipt->'external_order_id','provider_finance_state',o.receipt->'provider_finance_state',
 'logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status',
 'provider_operational_payment_verified',o.receipt->'provider_operational_payment_verified',
 'provider_pay_channel',o.receipt->'provider_pay_channel','payment_online',o.receipt->'payment_online',
 'payment_status',o.receipt->'payment_status','amount_to_collect',o.receipt->'amount_to_collect',
 'courier_collection',jsonb_build_object('received',o.receipt#>'{courier_collection,received}'))));
end $claim$;
revoke all on function pitacco_private.food99_claim_finance_reconciliation() from public,anon,authenticated,service_role;
commit;
