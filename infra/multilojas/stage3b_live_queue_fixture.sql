-- CLONE ONLY: synthetic fixture, no provider calls.
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR EXISTS(SELECT 1 FROM public.orders) OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
END $pre$;
SET LOCAL plpgsql.check_asserts=on;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;

-- Real route assignment and pre-collection queue return, across two brands.
do $multilojas_group_test$
<<multilojas_group_test>>
declare
 a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); courier uuid:=gen_random_uuid();
 c uuid; other_c uuid; o uuid; d uuid; q uuid; j uuid; i integer; ids uuid[]:='{}'; batch_id_value uuid; request uuid:=gen_random_uuid();
 ext text; r jsonb; brand uuid; actor_session uuid:=gen_random_uuid(); manager_session uuid:=gen_random_uuid();
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
begin
 insert into auth.users(id,email) values(actor,actor::text||'@example.invalid'),(manager,manager::text||'@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude) values(a,'Synthetic multilojas group','propria','manual',2,-22.75,-43.43);
 insert into public.profiles(id,email,role) values
 (manager,manager::text||'@example.invalid','gestor'),(actor,actor::text||'@example.invalid','entregador')
 on conflict(id) do update set role=excluded.role;
 insert into auth.sessions(id,user_id,created_at,updated_at) values(actor_session,actor,now(),now()),(manager_session,manager,now(),now());
 insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
 values(actor,a,false,now()-interval '1 minute');
 insert into public.store_members(store_id,user_id,role) values(a,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) and x->>'code'='free';
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values(courier,actor,'Fixture courier','propria',a,true,true);
 for i in 1..2 loop
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  values(a,'99food','production',(9000000000000000300+i)::text,i) returning id into c;
  brand:=pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000300','late-fixture-'||i,(9000000000000000300+i)::text,'Marca '||i);
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,actions_enabled,delivery_enabled,own_logistics_enabled,cutover_at)
  values(c,true,true,true,true,now()-interval '1 minute');
  ext:=(9000000000000000400+i)::text;q:=gen_random_uuid();o:=gen_random_uuid();d:=gen_random_uuid();
  r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
   'provider_app_id','9000000000000000300','provider_shop_id',(9000000000000000300+i)::text,'provider_app_shop_id','late-fixture-'||i,
   'external_order_id',ext,'display_number','99','logistics','loja','provider_status',400,'payment','CASH','payment_status','pending',
   'payment_on_delivery',true,'collect_on_delivery',true,'amount_to_collect',25,'subtotal',25,'discount',0,'total',25,
   'items','[{"name":"Fixture","quantity":1,"unit_price":25,"total":25,"modifiers":[]}]'::jsonb);
  insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,request_id,receipt)
  values(o,a,'99Food','99food','accepted','ready',25,q,r);
  insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
  values(a,ext,q,o,repeat((i+5)::text,64));
  assert pitacco_private.marketplace_99food_project_new_order_v2(o,a,'9000000000000000300','late-fixture-'||i,(9000000000000000300+i)::text,ext,q,repeat((i+5)::text,64));
  insert into public.deliveries(id,store_id,order_id,customer_name,address,status,source,logistics_provider,requires_delivery_code,latitude,longitude,deliver_by)
  values(d,a,o,'Fixture','Fixture','pendente','99food','loja',true,-22.74,-43.42,now()+interval '1 hour');
  insert into pitacco_private.food99_production_actions(store_id,order_id,action,actor_id,state,provider_errno,provider_status,acknowledged_at,committed_at)
  values(a,o,'ready',manager,'committed',0,400,now(),now());
  ids:=array_append(ids,d);
 end loop;
 perform set_config('request.jwt.claim.sub',manager::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',manager,'role','authenticated','aal','aal2','session_id',manager_session)::text,true);
 insert into public.courier_positions(courier_id,latitude,longitude,accuracy_m,observed_at)
 values(courier,-22.75,-43.43,10,now());
 batch_id_value:=public.assign_delivery_batch(a,courier,ids);
 assert batch_id_value is not null;
 assert (select count(*)=2 from public.deliveries where id=any(ids) and courier_id=multilojas_group_test.courier and batch_id=batch_id_value);
 assert (select count(distinct x.connection_id)=2 from public.deliveries d join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id where d.id=any(ids));
 assert (select sum(gross)=50 from public.orders where store_id=a);
 insert into pitacco_private.courier_queue_marketplace_gates(store_id,source,enabled) values(a,'99food',true);
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','aal','aal2','session_id',actor_session)::text,true);
 assert public.pitacco_courier_session_ready();
 assert exists(select 1 from public.pitacco_driver_queue_return_eligible() where delivery_id=ids[1]);
 assert public.pitacco_driver_return_to_queue(ids[1],courier,request);
 assert public.pitacco_driver_return_to_queue(ids[1],courier,request);
 assert (select status='pendente' and courier_id is null and batch_id is null from public.deliveries where id=ids[1]);
 assert (select courier_id=multilojas_group_test.courier and batch_id=batch_id_value from public.deliveries where id=ids[2]);
 assert (select sum(gross)=50 from public.orders where store_id=a);
 assert not exists(select 1 from pitacco_private.food99_production_own_journal where store_id=a);
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claims','{}',true);
end $multilojas_group_test$;

SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'QUEUE_RETURN_SCENARIOS_OK' AS result;
