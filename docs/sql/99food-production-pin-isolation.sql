-- A never-sent, officially reconciled merchant confirmation is not an
-- unresolved mutation. GPS telemetry is not custody or PIN proof.
begin;
set local lock_timeout='4s';
do $patch$
declare f text; old text; replacement text; sig text; alias text;
begin
 foreach sig in array array[
 'pitacco_private.food99_prod_own_eligible(uuid,uuid,text,integer)',
 'pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamptz)'
 ] loop
  f:=pg_get_functiondef(sig::regprocedure);
  alias:=case when sig like '%own_eligible%' then 'a' else 'x' end;
  old:=format('%s.order_id=o.id and %s.state<>''committed'')',alias,alias);
  replacement:=format('%1$s.order_id=o.id and %1$s.state<>''committed'' and not (%1$s.action=''confirm'' and %1$s.state=''review'' and %1$s.reserved_at is null and %1$s.acknowledged_at is null and %1$s.provider_status=200 and o.receipt->''provider_external_accept_reconciled''=''true''::jsonb))',alias);
  if strpos(f,replacement)=0 then
   if strpos(f,old)=0 then raise exception 'PIN_MERCHANT_GUARD_UNEXPECTED: %',sig;end if;
   execute replace(f,old,replacement);
  end if;
 end loop;
end $patch$;
-- Keep a single active reservation across tracking and custody/PIN.
-- An uncertain/acknowledged tracking POST does not certify custody and must
-- not block a later PIN. The same GPS sample is never resent.
create unique index if not exists food99_prod_own_active_reservation
 on pitacco_private.food99_production_own_journal(order_id)
 where state='reserved' or (action<>'track' and state in ('acknowledged','uncertain','review'));
drop index if exists pitacco_private.food99_prod_own_one_unresolved;

-- Only the serial logistics worker calls this while holding its host lock.
-- A crashed tracking sender cannot use a reservation after the 30s send gate.
create or replace function pitacco_private.food99_reap_stale_tracking()
returns integer language plpgsql security invoker set search_path='' as $reap$
declare n integer;
begin
 if session_user<>'postgres' or current_user<>'postgres' then return 0;end if;
 update pitacco_private.food99_production_own_journal
 set state='uncertain',resolved_at=clock_timestamp()
 where action='track' and state='reserved'
 and reserved_at<clock_timestamp()-interval '2 minutes';
 get diagnostics n=row_count;
 return n;
end $reap$;
revoke all on function pitacco_private.food99_reap_stale_tracking() from public,anon,authenticated,service_role;

-- Stale telemetry does not block merchant cancellation or preparation.
do $merchant$
declare f text; old text:=$old$j.order_id=new.order_id and j.state in ('reserved','acknowledged','uncertain','review')$old$;
 replacement text:=$new$j.order_id=new.order_id and j.state in ('reserved','acknowledged','uncertain','review')
 and (j.action<>'track' or j.state='reserved')$new$;
begin
 f:=pg_get_functiondef('pitacco_private.food99_prod_own_merchant_guard()'::regprocedure);
 if strpos(f,replacement)=0 then
  if strpos(f,old)=0 then raise exception 'TRACK_MERCHANT_GUARD_UNEXPECTED';end if;
  execute replace(f,old,replacement);
 end if;
end $merchant$;
-- The sender still checks current status and authorization before sending;
-- do not start a new tracking POST while a custody mutation is unresolved.
do $track$
declare f text; needle text:=$old$ and pitacco_private.food99_prod_own_eligible(p_delivery,p_actor,p_action,p_expected))$old$;
 repl text:=$new$ and pitacco_private.food99_prod_own_eligible(p_delivery,p_actor,p_action,p_expected)
 and (p_action<>'track' or not exists(select 1 from pitacco_private.food99_production_own_journal x
 where x.order_id=j.order_id and x.action<>'track' and x.state in ('reserved','acknowledged','uncertain','review'))))$new$;
begin
 f:=pg_get_functiondef('pitacco_private.food99_prod_own_can_send(uuid,uuid,uuid,text,integer)'::regprocedure);
 if strpos(f,repl)=0 then
  if strpos(f,needle)=0 then raise exception 'PIN_TRACK_SEND_GUARD_UNEXPECTED';end if;
  execute replace(f,needle,repl);
 end if;
end $track$;
commit;
