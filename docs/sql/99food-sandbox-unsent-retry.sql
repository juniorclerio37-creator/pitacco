-- Retry only a claimed, provably unsent action. Sandbox pilot only.
begin;
alter table pitacco_private.food99_preparation_requests
 add column if not exists retry_not_before timestamptz;
create or replace function pitacco_private.food99_retry_unsent_preparation(p_id uuid)
returns boolean language plpgsql security invoker set search_path='' as $retry$
declare r pitacco_private.food99_preparation_requests%rowtype;
begin
 select * into r from pitacco_private.food99_preparation_requests where id=p_id
 and store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid and state='claimed' for update;
 if not found or r.action not in ('confirm','ready','cancel')
 or not exists(select 1 from pitacco_private.food99_preparation_pilots p where p.store_id=r.store_id and p.enabled)
 or not exists(select 1 from public.orders o where o.id=r.order_id and o.store_id=r.store_id and o.source='99food'
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb
 and o.receipt->'test'='true'::jsonb and o.receipt->>'environment'='sandbox')
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=r.order_id and j.store_id=r.store_id and j.action=r.action)
 then return false;end if;
 -- Existing 120-second automatic policy remains intact. Do not strand an
 -- expired auto request in a queue it can no longer be claimed from.
 if r.actor_id is null and (not pitacco_private.food99_auto_policy(r.store_id)
 or r.created_at<clock_timestamp()-interval '105 seconds') then return false;end if;
 update pitacco_private.food99_preparation_requests set state='queued',claimed_at=null,
 resolved_at=null,retry_not_before=clock_timestamp()+interval '15 seconds' where id=p_id and state='claimed';
 return found;
end $retry$;
revoke all on function pitacco_private.food99_retry_unsent_preparation(uuid) from public,anon,authenticated,service_role;
do $patch$
declare d text; anchor text:='where store_id=p_store and state=''queued''';
begin
 d:=pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure);
 if strpos(d,'retry_not_before')=0 then
  if strpos(d,anchor)=0 or length(d)-length(replace(d,anchor,''))<>length(anchor) then
   raise exception '99FOOD_CLAIM_ANCHOR_MISSING';
  end if;
  execute replace(d,anchor,anchor||' and (retry_not_before is null or retry_not_before<=clock_timestamp())');
 end if;
end $patch$;
commit;
