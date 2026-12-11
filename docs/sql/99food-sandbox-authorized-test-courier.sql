-- Reuse the existing explicit test-store grant. No new cross-store permission.
-- Scope all changes to the 99Food sandbox functions. No order or courier writes.
begin;
set local lock_timeout='3s';
do $patch$
declare p record; f text; fid regprocedure;
begin
 for p in select * from (values
 ('pitacco_private.food99_guard_dispatch()',
  'c.store_id=new.store_id and c.fleet_type=''propria''',
  '(c.store_id=new.store_id or public.pitacco_courier_test_access(c.id,new.store_id)) and c.fleet_type=''propria'''),
 ('public.pitacco_99food_driver_context(uuid)',
  'c.store_id=src.store_id and c.active',
  '(c.store_id=src.store_id or public.pitacco_courier_test_access(c.id,src.store_id)) and c.fleet_type=''propria'' and c.active'),
 ('pitacco_private.food99_reserve_delivery_code(uuid,uuid,uuid,text,uuid,uuid,integer)',
  'where id=d.courier_id and store_id=p_store and user_id=p_actor and active',
  'where id=d.courier_id and (store_id=p_store or public.pitacco_courier_test_access(id,p_store)) and fleet_type=''propria'' and user_id=p_actor and active'),
 ('pitacco_private.food99_commit_delivery_code(uuid,uuid,integer)',
  'c.store_id=d.store_id and c.user_id=j.actor_id and c.active',
  '(c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id)) and c.fleet_type=''propria'' and c.user_id=j.actor_id and c.active'),
 ('pitacco_private.food99_apply_cancellation_evidence(uuid,uuid,uuid,text,bigint,integer,integer,uuid)',
  'c.store_id=d.store_id and c.fleet_type=''propria''',
  '(c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id)) and c.fleet_type=''propria'''),
 ('pitacco_private.food99_reconcile_official_cancel(uuid,uuid,uuid,text,integer,integer,timestamptz)',
  'c.store_id=d.store_id and c.fleet_type=''propria''',
  '(c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id)) and c.fleet_type=''propria''')
 ) as x(signature,needle,replacement)
 loop
  fid:=to_regprocedure(p.signature);
  if fid is null then raise exception '99FOOD_MISSING_FUNCTION: %',p.signature;end if;
  f:=pg_get_functiondef(fid);
  if strpos(f,p.replacement)>0 then continue;end if;
  if strpos(f,p.needle)=0 or length(f)-length(replace(f,p.needle,''))<>length(p.needle)
  then raise exception '99FOOD_UNEXPECTED_FUNCTION: %',p.signature;end if;
  execute replace(f,p.needle,p.replacement);
 end loop;
end $patch$;
notify pgrst,'reload schema';
commit;
