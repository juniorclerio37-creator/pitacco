-- Rollback-only synthetic production scope; no provider call or live order.
begin;
do $test$
declare s uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 actor uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); c uuid:=gen_random_uuid();
 q uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); j uuid;
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
 r jsonb:='{"source":"99food","environment":"production","is_test":false,"test":false,"provider_sandbox":false,"provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","external_order_id":"9000000000000000099","display_number":"99","logistics":"loja","provider_status":400,"payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":25,"subtotal":25,"discount":0,"total":25,"items":[{"name":"Fixture","quantity":1,"unit_price":25,"total":25,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(actor,actor::text||'@example.invalid'),(manager,manager::text||'@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude) values(s,'Synthetic production PIN','propria','manual',-22.75,-43.43);
 insert into public.store_members(store_id,user_id,role) values(s,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) and x->>'code'='free';
 assert pitacco_private.control_store_order_gate(s)->>'orders_blocked'='false';

 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values(c,actor,'Fixture courier','propria',s,true,true);
 insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(o,s,'99Food','99food','accepted','ready',25,q,r);
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(s,r->>'external_order_id',q,o,repeat('e',64));
 insert into pitacco_private.food99_production_pilot(store_id,enabled,cutover_at,actions_enabled,delivery_enabled)
 values(s,true,now()-interval '1 minute',true,true);
 insert into public.deliveries(id,store_id,order_id,customer_name,address,status,source,logistics_provider,requires_delivery_code,latitude,longitude,deliver_by)
 values(d,s,o,'Fixture','Fixture','pendente','99food','loja',true,-22.74,-43.42,now()+interval '1 hour');
 begin
  update public.deliveries set courier_id=c,status='atribuida' where id=d;
  raise exception 'TEST dispatch without production ready journal';
 exception when check_violation then null;end;
 insert into pitacco_private.food99_production_actions(store_id,order_id,action,actor_id,state,provider_errno,provider_status,acknowledged_at,committed_at)
 values(s,o,'ready',manager,'committed',0,400,now(),now());
 update public.deliveries set courier_id=c,status='atribuida' where id=d;
 update public.deliveries set status='aceita' where id=d;
 update public.deliveries set status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' where id=d;
 assert not has_function_privilege('authenticated','pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint)','EXECUTE');
 begin
  update public.deliveries set status='entregue',delivery_code_verified_at=clock_timestamp() where id=d;
  raise exception 'TEST fabricated PIN proof';
 exception when check_violation then null;end;
 -- Ready/400 is not a physical departure. The installed sandbox hotfix
 -- is supported only after the existing authenticated departure audit.
 assert not pitacco_private.food99_prod_ready_departed(d,actor);
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(s,o,actor,'courier_departed_single',jsonb_build_object('delivery',d,'courier',c));
 assert pitacco_private.food99_prod_ready_departed(d,actor);
 assert not pitacco_private.food99_prod_ready_departed(d,manager);
 -- Synthetic confirmed departure and reserved PIN; test evidence only.
 insert into pitacco_private.food99_production_own_journal(store_id,order_id,delivery_id,courier_id,actor_id,action,expected_status,state,provider_errno,provider_status,acknowledged_at,resolved_at)
 values(s,o,d,c,actor,'dispatch',200,'committed',0,400,now(),now());
 insert into pitacco_private.food99_production_own_journal(store_id,order_id,delivery_id,courier_id,actor_id,action,expected_status)
 values(s,o,d,c,actor,'verify_code',400) returning id into j;
 assert not pitacco_private.food99_prod_own_commit_code(j,d,actor,600,ts);
 assert pitacco_private.food99_prod_own_record(j,'acknowledged',0);
 assert not pitacco_private.food99_prod_own_commit_code(j,d,actor,600,ts),'unconfirmed collection';
 update public.orders set receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c,'amount',25,'method','CASH','received_at',now())) where id=o;
 assert not pitacco_private.food99_prod_own_commit_code(j,d,manager,600,ts);
 assert not pitacco_private.food99_prod_own_commit_code(j,d,actor,500,ts);
 assert not pitacco_private.food99_prod_own_commit_code(j,d,actor,600,ts-100);
 assert pitacco_private.food99_prod_own_commit_code(j,d,actor,600,ts);
 assert (select status='entregue' and delivery_code_verified_at is not null from public.deliveries where id=d);
 assert (select preparation_status='completed' and receipt->'provider_status'='600'::jsonb from public.orders where id=o);
 assert pitacco_private.food99_prod_own_commit_code(j,d,actor,600,ts);
 assert (select count(*)=1 from public.operation_audit where order_id=o and action='99food_production_code_verified');
end $test$;
rollback;
