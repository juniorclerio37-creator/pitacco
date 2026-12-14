-- Candidate persistent queue for the separate operational payment lane.
-- The pilot switch is never enabled by this file.
begin;
alter table pitacco_private.food99_operational_finance
 add column if not exists payment_attempts bigint not null default 0,
 add column if not exists next_payment_at timestamptz not null default clock_timestamp();
create index if not exists food99_operational_payment_due_idx
 on pitacco_private.food99_operational_finance(store_id,next_payment_at,created_at,order_id)
 where state='unreconciled' and operational_payment_patch is null;
create or replace function pitacco_private.food99_claim_operational_payment()
returns jsonb language plpgsql security invoker set search_path='' as $claim$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 f pitacco_private.food99_operational_finance%rowtype;
begin
 if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.food99_operational_finance q
 join public.orders p on p.id=q.order_id and p.store_id=q.store_id and p.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.request_id=q.request_id and a.provider_order_id=q.provider_order_id and a.event_digest=q.event_digest
 where q.store_id=s and q.state='unreconciled' and q.operational_payment_patch is null
 and q.next_payment_at<=clock_timestamp() and p.source='99food'
 and p.gross is null and p.fees is null and p.receipt->>'environment'='production'
 and p.receipt->>'external_order_id'=q.provider_order_id
 and p.receipt->>'provider_finance_state'='unreconciled'
 and p.receipt->>'logistics' in ('loja','marketplace')
 and ((p.status in ('pending','accepted') and p.preparation_status<>'completed'
 and p.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
 or (p.status='accepted' and p.preparation_status='completed' and p.receipt->>'logistics'='marketplace' and p.receipt->'provider_status'='600'::jsonb))
 order by q.next_payment_at,q.created_at,q.order_id limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 update pitacco_private.food99_operational_finance set payment_attempts=payment_attempts+1,
 next_payment_at=clock_timestamp()+make_interval(secs=>15*power(2,least(payment_attempts,4))::integer)
 where order_id=f.order_id;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,'event_digest',f.event_digest));
end $claim$;
revoke all on function pitacco_private.food99_claim_operational_payment() from public,anon,authenticated,service_role;
commit;
