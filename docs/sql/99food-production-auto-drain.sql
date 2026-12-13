-- Drain ready eligible orders in a bounded round for the pilot store.
-- Every stop still goes through group_auto_one/dg_assign_route, including
-- capacity, GPS, deadline, geography, departure and manual hold checks.
begin;
set local lock_timeout='4s';
do $patch$
declare f text; needle text:=$old$r:=pitacco_private.group_auto_one(s);if r is not null then n:=n+1;end if;$old$;
 replacement text:=$new$if s='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid then
   for attempt in 1..10 loop
    r:=pitacco_private.group_auto_one(s);
    exit when r is null;
    n:=n+1;
   end loop;
  else
   r:=pitacco_private.group_auto_one(s);if r is not null then n:=n+1;end if;
  end if;$new$;
begin
 f:=pg_get_functiondef('pitacco_private.group_auto_tick()'::regprocedure);
 if strpos(f,replacement)=0 then
  if strpos(f,needle)=0 then raise exception 'COMMON_AUTO_TICK_UNEXPECTED';end if;
  execute replace(f,needle,replacement);
 end if;
end $patch$;
commit;
