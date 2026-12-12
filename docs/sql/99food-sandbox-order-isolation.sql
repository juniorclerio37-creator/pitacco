-- Scope a pending/review action to its own order. Preserve prior claim
-- predicates and durable journal restrictions; only the enabled sandbox pilot
-- can benefit. No journal or order is modified by this migration.
begin;
do $patch$
declare d text; anchor text:='where store_id=p_store and state=''queued''';
 isolation text:=$filter$ and (
 p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or (
 not exists(select 1 from pitacco_private.food99_preparation_requests prior
 where prior.store_id=p_store and prior.order_id=food99_preparation_requests.order_id
 and prior.id<>food99_preparation_requests.id and prior.state in ('claimed','review'))
 and not exists(select 1 from pitacco_private.food99_action_journal j
 where j.store_id=p_store and j.order_id=food99_preparation_requests.order_id
 and j.state not in ('committed','invalid_code','superseded_cancelled'))
 ))$filter$;
begin
 d:=pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure);
 if strpos(d,'retry_not_before')=0 then raise exception '99FOOD_RETRY_REQUIRED';end if;
 if strpos(d,isolation)=0 then
  if length(d)-length(replace(d,anchor,''))<>length(anchor)
  or strpos(d,'food99_preparation_requests.order_id')<>0 then
   raise exception '99FOOD_CLAIM_UNKNOWN_REVISION';
  end if;
  execute replace(d,anchor,anchor||isolation);
 end if;
end $patch$;
commit;
