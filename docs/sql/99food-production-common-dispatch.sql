-- Keep the common dispatcher authoritative. Missing GPS must not prevent an
-- available idle courier's first stop; grouping retains GPS and route checks.
begin;
set local lock_timeout='4s';
do $patch$
declare f text;
 old_guard text:=$old$if automatic and (not cr.available or not exists(select 1 from public.courier_positions where courier_id=c and observed_at>now()-interval '90 seconds')) then raise exception 'Entregador offline ou GPS desatualizado';end if;$old$;
 new_guard text:=$new$if automatic and (not cr.available or (exists(select 1 from public.deliveries x where x.courier_id=c and x.id<>d and x.status not in ('entregue','cancelada') and x.capacity_released_at is null) and not exists(select 1 from public.courier_positions where courier_id=c and observed_at between now()-interval '90 seconds' and now()+interval '5 seconds'))) then raise exception 'Entregador offline ou GPS desatualizado para agrupamento';end if;$new$;
 old_filter text:=$old$coalesce(bool_and(a.store_id=s and b.id is not null and b.departed_at is null and b.completed_at is null and a.status in ('atribuida','aceita')),true)$old$;
 new_filter text:=$new$coalesce(bool_and(a.store_id=s and b.id is not null and b.departed_at is null and b.completed_at is null and a.status in ('atribuida','aceita')) filter (where a.id is not null),true)$new$;
begin
 f:=pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure);
 if strpos(f,new_guard)=0 then
  if strpos(f,old_guard)=0 then raise exception 'COMMON_ROUTE_GPS_DEFINITION_UNEXPECTED';end if;
  execute replace(f,old_guard,new_guard);
 end if;
 f:=pg_get_functiondef('pitacco_private.group_auto_one(uuid)'::regprocedure);
 if f !~* 'left[[:space:]]+join[[:space:]]+public[.]courier_positions[[:space:]]+p' then
  if f !~* 'join[[:space:]]+public[.]courier_positions[[:space:]]+p' then raise exception 'COMMON_CANDIDATE_GPS_JOIN_UNEXPECTED';end if;
  f:=regexp_replace(f,'join[[:space:]]+public[.]courier_positions[[:space:]]+p','left join public.courier_positions p','i');
 end if;
 if strpos(f,new_filter)=0 then
  if strpos(f,old_filter)=0 then raise exception 'COMMON_CANDIDATE_LOAD_DEFINITION_UNEXPECTED';end if;
  f:=replace(f,old_filter,new_filter);
 end if;
 if strpos(f,'p.latitude is not null and p.longitude is not null')=0 then
  if strpos(f,'count(a.id)=0 or (')=0 then raise exception 'COMMON_CANDIDATE_GROUP_DEFINITION_UNEXPECTED';end if;
  f:=replace(f,'count(a.id)=0 or (','count(a.id)=0 or (p.latitude is not null and p.longitude is not null and ');
 end if;
 if strpos(f,'delivery_urgency')=0 or strpos(f,'manual_dispatch_hold')=0 then raise exception 'COMMON_CANDIDATE_SAFETY_RULES_MISSING';end if;
 execute f;
 -- A late first stop is already allowed by the common dispatcher. Preserve
 -- exact ready proof, identity, commercial gates, coordinates and capacity.
 f:=pg_get_functiondef('pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamptz)'::regprocedure);
 if strpos(f,'late_stop.id<>p_delivery')=0 then
  if strpos(f,'and p_due>now())')=0 then raise exception 'FOOD99_DEADLINE_GUARD_UNEXPECTED';end if;
  f:=replace(f,'and p_due>now())',$new$and (p_due>now() or (p_due is not null and not exists(select 1 from public.deliveries late_stop where late_stop.courier_id=p_courier and late_stop.id<>p_delivery and late_stop.status not in ('entregue','cancelada') and late_stop.capacity_released_at is null))))$new$);
  execute f;
 end if;
end $patch$;
commit;
