-- Allow only a first automatic stop for an admitted production own order.
-- No fabricated deadline, no sandbox change, no grouping exception.
begin;
do $patch$
declare f text;
 old_guard text:=$old$if automatic is distinct from false or auth.uid() is null or not public.is_store_manager(s)$old$;
 new_guard text:=$new$if not coalesce((
    (automatic is false and auth.uid() is not null and public.is_store_manager(s))
    or (automatic is true and cr.fleet_type='propria' and cr.store_id=s
     and pitacco_private.group_geo_valid(rec.latitude,rec.longitude)
     and exists(select 1 from public.stores st where st.id=s and st.dispatch_mode in ('automatico','misto') and st.delivery_mode in ('propria','ambas'))
     and exists(select 1 from public.orders o
       join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
       where o.id=rec.order_id and o.store_id=s and o.source='99food'
        and o.receipt->>'environment'='production' and o.receipt->>'logistics'='loja'
        and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
        and a.provider_order_id=o.receipt->>'external_order_id'))
   ),false)$new$;
begin
 select pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,new_guard)>0 then return;end if;
 if strpos(f,old_guard)=0 or strpos(f,'food99_manual_dispatch_permits')=0
 or strpos(f,'x.id<>d and x.courier_id=c')=0
 or strpos(f,'not cr.available or nullif(btrim(rec.address)')=0
 or strpos(f,'rec.source=''99food'' and rec.logistics_provider=''loja''')=0
 or strpos(pg_get_functiondef('pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamptz)'::regprocedure),'food99_manual_dispatch_permits')=0
 then raise exception '99FOOD_IDLE_AUTO_UNEXPECTED_DEFINITION';end if;
 execute replace(f,old_guard,new_guard);
end $patch$;
commit;
