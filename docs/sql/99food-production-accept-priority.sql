-- Admission and official status are authoritative, not an arbitrary local
-- 120-second cutoff. No automatic acceptance of pre-cutover or scheduled
-- orders. The executor still performs a fresh official status-100 GET before
-- reservation and rechecks permission before the single POST.
begin;
set local lock_timeout='4s';
alter table pitacco_private.food99_production_actions
 add column if not exists preflight_retry_at timestamptz;
do $patch$
declare f text; old text; sig text;
begin
 foreach sig in array array[
 'pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text)',
 'pitacco_private.food99_production_enqueue_auto()',
 'pitacco_private.food99_production_reserve(uuid)',
 'pitacco_private.food99_production_can_send(uuid,boolean)'
 ] loop
  f:=pg_get_functiondef(sig::regprocedure);
  old:=f;
  if sig like '%enqueue(uuid,%' then
   f:=replace(f,$a$ or o.created_at<clock_timestamp()-interval '120 seconds'$a$,'');
  elsif sig like '%enqueue_auto()' then
   f:=replace(f,$a$ and p.created_at>=clock_timestamp()-interval '120 seconds'$a$,'');
   f:=replace(f,$a$ and a.created_at>=clock_timestamp()-interval '120 seconds'$a$,'');
   f:=replace(f,'order by p.created_at,p.id limit 1','order by p.created_at desc,p.id limit 1');
   if strpos(f,'order by p.created_at desc,p.id limit 1')=0 then raise exception 'AUTO_QUEUE_PRIORITY_UNEXPECTED';end if;
  elsif sig like '%reserve(uuid)' then
   f:=replace(f,$a$ or q.created_at<clock_timestamp()-interval '120 seconds'$a$,'');
  else
   f:=replace(f,$a$ and q.created_at>=clock_timestamp()-interval '120 seconds' and o.created_at>=clock_timestamp()-interval '120 seconds'$a$,'');
   f:=replace(f,$a$ and a.created_at>=clock_timestamp()-interval '250 seconds'$a$,'');
  end if;
  if f ~ $a$interval '(120|250) seconds'$a$ then raise exception 'UNEXPECTED_ACCEPT_TIME_GATE: %',sig;end if;
  if strpos(f,'food99_production_auto_policy')=0 then raise exception 'AUTO_POLICY_MISSING: %',sig;end if;
  if f<>old then execute f;end if;
 end loop;
end $patch$;
-- A pre-reservation failure must not monopolize the action queue. This is
-- not a retry of a provider write; reserved/uncertain actions are untouched.
create or replace function pitacco_private.food99_defer_preflight(p_id uuid)
returns boolean language plpgsql security invoker set search_path='' as $defer$
begin
 update pitacco_private.food99_production_actions
 set preflight_retry_at=clock_timestamp()+interval '30 seconds'
 where id=p_id and state='queued' and reserved_at is null
 and acknowledged_at is null;
 return found;
end $defer$;
revoke all on function pitacco_private.food99_defer_preflight(uuid) from public,anon,authenticated,service_role;
commit;
