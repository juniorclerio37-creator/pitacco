-- Candidate only: apply after journal-backed native eligibility.
-- Retain every pre-existing cancellation, actor, custody and refund check.
begin;
do $patch$
declare
 target regprocedure;
 d text;
 old constant text:='pitacco_private.food99_native_financial_basis(o.receipt) is not null';
 replacement constant text:='pitacco_private.food99_native_completion_eligible(o.id,o.store_id,o.request_id,o.receipt)';
begin
 foreach target in array array[
 'pitacco_private.food99_production_can_send(uuid,boolean)'::regprocedure,
 'pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure]
 loop
  select pg_get_functiondef(target) into strict d;
  if strpos(d,replacement)>0 then continue;end if;
  if (length(d)-length(replace(d,old,'')))/length(old)<>1
   or strpos(d,'o.receipt->>''logistics''=''marketplace'' and '||old)=0
   or strpos(d,'provider_status')=0
   or (target='pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure
    and (strpos(d,'99FOOD_PRODUCTION_RETURN_NOT_PRESERVED')=0
     or strpos(d,'provider_refund_review_required')=0
     or strpos(d,'delivery_code_verified_at')=0))
  then raise exception 'NATIVE_CANCEL_CONTRACT_CHANGED';end if;
  execute replace(d,old,replacement);
 end loop;
end $patch$;
-- Never make the older pre-completion accounting RPC available in this path.
drop function if exists pitacco_private.food99_promote_operational_finance(jsonb);
commit;
