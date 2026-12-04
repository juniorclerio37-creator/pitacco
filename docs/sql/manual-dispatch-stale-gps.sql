-- Remove only the freshness requirement from the existing manual batch RPC.
-- No order updates, no automatic dispatch changes. Fail closed on unexpected definition.
begin;
do $patch$
declare f text;
 old text:=' or not exists(select 1 from public.courier_positions p where p.courier_id=courier and p.observed_at between now()-interval ''90 seconds'' and now()+interval ''5 seconds'')';
begin
 select pg_get_functiondef('public.assign_delivery_batch(uuid,uuid,uuid[])'::regprocedure) into f;
 if strpos(f,old)=0 then
  if strpos(f,'Entregador indisponível ou sem GPS recente')>0 then raise exception 'Unexpected manual batch GPS guard';end if;
  if strpos(f,'cr.available')=0 or strpos(f,'public.dg_assign_route(x,courier,true,false)')=0 then raise exception 'Unexpected manual batch definition';end if;
  return;
 end if;
 if strpos(f,'cr.available')=0 or strpos(f,'public.dg_assign_route(x,courier,true,false)')=0 then raise exception 'Unexpected manual batch definition';end if;
 execute replace(replace(f,old,''),'Entregador indisponível ou sem GPS recente','Entregador indisponível');
end $patch$;
commit;
