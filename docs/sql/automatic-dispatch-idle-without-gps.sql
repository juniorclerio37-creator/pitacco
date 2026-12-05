-- Surgical update: no data changes. Idle online own couriers may receive an
-- automatic first stop without GPS; automatic grouping still requires fresh GPS.
begin;
do $patch$
declare f text;
 old_guard text:=$old$if automatic and (not cr.available or not exists(select 1 from public.courier_positions where courier_id=c and observed_at>now()-interval '90 seconds')) then raise exception 'Entregador offline ou GPS desatualizado';end if;$old$;
 new_guard text:=$new$if automatic and (not cr.available or (exists(select 1 from public.deliveries x where x.courier_id=c and x.id<>d and x.status not in ('entregue','cancelada') and x.capacity_released_at is null) and not exists(select 1 from public.courier_positions where courier_id=c and observed_at between now()-interval '90 seconds' and now()+interval '5 seconds'))) then raise exception 'Entregador offline ou GPS desatualizado para agrupamento';end if;$new$;
 old_join text:=$old$join public.courier_positions p on p.courier_id=c.id and p.observed_at between now()-interval '90 seconds' and now()+interval '5 seconds'$old$;
 old_group text:=$old$and (count(a.id)=0 or ($old$;
 new_group text:=$new$and (count(a.id)=0 or (p.latitude is not null and p.longitude is not null and $new$;
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,new_guard)=0 then
  if strpos(f,old_guard)=0 then raise exception 'Unexpected automatic assignment definition; no changes applied';end if;
  execute replace(f,old_guard,new_guard);
 end if;
 select pg_get_functiondef('pitacco_private.group_auto_one(uuid)'::regprocedure) into f;
 if strpos(f,new_group)=0 then
  if strpos(f,old_join)=0 or strpos(f,old_group)=0 then raise exception 'Unexpected automatic grouping definition; no changes applied';end if;
  if strpos(f,'left '||old_join)>0 then raise exception 'Unexpected GPS join';end if;
  execute replace(replace(f,old_join,'left '||old_join),old_group,new_group);
 end if;
end $patch$;
commit;
