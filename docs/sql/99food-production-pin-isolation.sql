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
-- Preserve exclusive unresolved custody/PIN actions. A tracking record
-- remains in its actual state; do not fabricate a GPS acknowledgement.
-- Independent tracking reservation also prevents two concurrent GPS sends.
do $indexes$
declare predicate text;
begin
 select pg_get_expr(i.indpred,i.indrelid) into predicate
 from pg_index i where i.indexrelid=to_regclass('pitacco_private.food99_prod_own_one_unresolved');
 if predicate is null or strpos(predicate,'reserved')=0 or strpos(predicate,'acknowledged')=0
 or strpos(predicate,'uncertain')=0 or strpos(predicate,'review')=0
 then raise exception 'PIN_JOURNAL_INDEX_UNEXPECTED';end if;
end $indexes$;
create unique index if not exists food99_prod_own_one_custody_unresolved
 on pitacco_private.food99_production_own_journal(order_id)
 where action<>'track' and state in ('reserved','acknowledged','uncertain','review');
create unique index if not exists food99_prod_own_one_track_reserved
 on pitacco_private.food99_production_own_journal(order_id)
 where action='track' and state='reserved';
drop index if exists pitacco_private.food99_prod_own_one_unresolved;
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
