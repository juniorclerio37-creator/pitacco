-- #405 integration proof: real order/delivery schema and courier authorization.
-- Run only inside the disposable backend regression database.
begin;
do $test$
declare s uuid; other_store uuid; manager uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); c uuid; o uuid; d uuid; ids uuid[]:='{}'; b uuid; i int;
begin
 insert into public.stores(name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values('CI ready count','propria','automatico',3,-22.7,-43.45) returning id into s;
 insert into public.stores(name) values('CI other store') returning id into other_store;
 insert into auth.users(id,email) values(manager,'manager-'||manager||'@example.invalid'),(actor,'courier-'||actor||'@example.invalid');
 insert into public.profiles(id,email,role) values(manager,'manager-'||manager||'@example.invalid','gestor'),(actor,'courier-'||actor||'@example.invalid','entregador') on conflict(id) do update set role=excluded.role;
 insert into public.store_members(store_id,user_id,role) values(s,manager,'gestor'),(other_store,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select fixture.store_id,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 cross join (values(s),(other_store)) fixture(store_id)
 where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(actor,'CI courier','propria',s,true,true) returning id into c;
 insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
 values(actor,s,false,now()-interval '1 minute');
 perform set_config('request.jwt.claim.sub',manager::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',manager,'role','authenticated','aal','aal2')::text,true);
 for i in 1..3 loop
  insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt)
  values(s,'Delivery próprio',20,'accepted','proprio','ready','{"logistics":"loja"}') returning id into o;
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,deliver_by,latitude,longitude)
  values(s,o,'CI fixture','Rua Exemplo 97','proprio','loja','pendente',now()+interval '1 hour',-22.71,-43.45) returning id into d;
  ids:=array_append(ids,d);
 end loop;
 b:=public.assign_delivery_batch(s,c,ids[1:2]);
 assert b is not null;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt)
 values(s,'Delivery próprio',20,'accepted','proprio','preparing','{"logistics":"loja"}') returning id into o;
 insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status)
 values(s,o,'CI preparando','Rua Exemplo','proprio','loja','pendente');
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt)
 values(s,'Delivery próprio',20,'accepted','proprio','ready','{"logistics":"retirada"}');
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt)
 values(other_store,'Delivery próprio',20,'accepted','proprio','ready','{"logistics":"loja"}') returning id into o;
 insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status)
 values(other_store,o,'CI outra loja','Rua Exemplo','proprio','loja','pendente');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','aal','aal2')::text,true);
 assert public.pitacco_courier_session_ready(),'real session authorization';
 assert public.pitacco_driver_ready_own_orders_count()=3,'two grouped and one waiting, no other tenant or preparing';
 update public.deliveries set status='aceita',collected_at=now() where id=ids[1];
 assert public.pitacco_driver_ready_own_orders_count()=2,'one collected, two remain';
 assert not has_function_privilege('anon','public.pitacco_driver_ready_own_orders_count()','EXECUTE'),'no anonymous count';
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claims','{}',true);
 begin perform public.pitacco_driver_ready_own_orders_count();raise exception 'Anonymous count succeeded';exception when insufficient_privilege then null;end;
end $test$;
rollback;
