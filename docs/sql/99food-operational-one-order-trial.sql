-- One authentic order only; normal admissions are not modified.
-- The host supplies an authenticated operational receipt and a separately
-- verified payment patch. Both writes and automatic disarm are atomic.
begin;
alter table pitacco_private.food99_production_pilot add column if not exists operational_trial_until timestamptz;
create or replace function pitacco_private.food99_admit_operational_trial(
 p_store uuid,p_request uuid,p_digest text,p_event bigint,p_receipt jsonb,p_payment jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $trial$
declare
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 a jsonb; b jsonb; oid text;
begin
 if p_store is distinct from s or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace')
 or p_receipt->'provider_status' is distinct from '100'::jsonb
 or p_payment->>'store_id' is distinct from s::text
 or p_payment->>'request_id' is distinct from p_request::text
 or p_payment->>'event_digest' is distinct from p_digest
 or p_payment->>'provider_order_id' is distinct from p_receipt->>'external_order_id'
 or p_payment->'provider_status' is distinct from p_receipt->'provider_status'
 then raise exception 'TRIAL_SCOPE';end if;
 oid:=p_receipt->>'external_order_id';
 -- Serialize the one-order gate before acquiring the normal admission lock.
 perform pg_advisory_xact_lock(hashtextextended('99food-operational-trial:'||s::text,0));
 if not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled and operational_admission_enabled
 and operational_trial_until>clock_timestamp() for update)
 or exists(select 1 from pitacco_private.food99_operational_finance where store_id=s)
 then return jsonb_build_object('status','closed');end if;
 a:=pitacco_private.food99_production_admit_operational(s,p_request,p_digest,p_event,p_receipt);
 if a->>'status'='duplicate' then return a;end if;
 if a->>'status' is distinct from 'admitted' then raise exception 'TRIAL_ADMISSION';end if;
 b:=pitacco_private.food99_verify_operational_payment(p_payment);
 if b->>'status' is distinct from 'verified' then raise exception 'TRIAL_PAYMENT';end if;
 update pitacco_private.food99_production_pilot set operational_admission_enabled=false,operational_trial_until=null where store_id=s;
 if not exists(select 1 from public.orders o join pitacco_private.food99_operational_finance f on f.order_id=o.id
 where f.store_id=s and f.request_id=p_request and f.provider_order_id=oid and f.event_digest=p_digest
 and f.state='unreconciled' and f.operational_payment_patch is not null and o.gross is null and o.fees is null)
 then raise exception 'TRIAL_POSTCONDITION';end if;
 return a;
end $trial$;
revoke all on function pitacco_private.food99_admit_operational_trial(uuid,uuid,text,bigint,jsonb,jsonb) from public,anon,authenticated,service_role;
commit;
